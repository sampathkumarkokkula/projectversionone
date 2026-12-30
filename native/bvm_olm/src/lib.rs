//! BVM's own bindings to vodozemac (Apache-2.0), written for this app.
//!
//! The whole interface is one C function: [`bvm_olm_call`] takes a JSON
//! request and returns a JSON response, which the caller frees with
//! [`bvm_olm_free`]. Every call is stateless: accounts and sessions travel
//! as vodozemac's own encrypted pickles (AES-256-CBC + HMAC-SHA-256 with the
//! caller's 32-byte pickle key), are opened, used, and pickled again. So no
//! native object ever outlives a call and nothing has to be freed by hand.
//!
//! Only vodozemac's high-level Olm API is used, with the libolm-compatible
//! session configuration (version 1), exactly as before.
//!
//! Response: `{"ok": {...}}` or `{"err": "message"}`.

use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};

use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use serde_json::{json, Map, Value};
use vodozemac::olm::{
    Account, AccountPickle, OlmMessage, PreKeyMessage, Session, SessionConfig, SessionPickle,
};
use vodozemac::{Curve25519PublicKey, Ed25519PublicKey, Ed25519Signature};
use zeroize::Zeroize;

type Res = Result<Value, String>;

fn field<'a>(req: &'a Value, name: &str) -> Result<&'a str, String> {
    req.get(name).and_then(Value::as_str).ok_or_else(|| format!("missing field `{name}`"))
}

fn pickle_key(req: &Value) -> Result<[u8; 32], String> {
    let mut bytes = STANDARD.decode(field(req, "key")?).map_err(|_| "invalid pickle key".to_string())?;
    let key: Result<[u8; 32], _> = bytes.as_slice().try_into();
    bytes.zeroize();
    key.map_err(|_| "pickle key must be 32 bytes".to_string())
}

fn load_account(req: &Value, key: &[u8; 32]) -> Result<Account, String> {
    let pickle = AccountPickle::from_encrypted(field(req, "account")?, key).map_err(|e| format!("account: {e}"))?;
    Ok(Account::from_pickle(pickle))
}

fn load_session(req: &Value, key: &[u8; 32]) -> Result<Session, String> {
    let pickle = SessionPickle::from_encrypted(field(req, "session")?, key).map_err(|e| format!("session: {e}"))?;
    Ok(Session::from_pickle(pickle))
}

fn curve(req: &Value, name: &str) -> Result<Curve25519PublicKey, String> {
    Curve25519PublicKey::from_base64(field(req, name)?).map_err(|e| format!("{name}: {e}"))
}

fn key_map<K: ToString>(keys: impl IntoIterator<Item = (K, Curve25519PublicKey)>) -> Value {
    let mut map = Map::new();
    for (id, key) in keys {
        map.insert(id.to_string(), Value::String(key.to_base64()));
    }
    Value::Object(map)
}

fn dispatch(req: &Value) -> Res {
    let op = field(req, "op")?;
    match op {
        "account_new" => {
            let key = pickle_key(req)?;
            Ok(json!({ "account": Account::new().pickle().encrypt(&key) }))
        }
        "account_info" => {
            let key = pickle_key(req)?;
            let account = load_account(req, &key)?;
            Ok(json!({
                "curve25519": account.curve25519_key().to_base64(),
                "ed25519": account.ed25519_key().to_base64(),
                "one_time_keys": key_map(account.one_time_keys().into_iter().map(|(id, k)| (id.to_base64(), k))),
                "fallback_key": key_map(account.fallback_key().into_iter().map(|(id, k)| (id.to_base64(), k))),
                "max_one_time_keys": account.max_number_of_one_time_keys(),
            }))
        }
        "account_generate_one_time_keys" => {
            let key = pickle_key(req)?;
            let mut account = load_account(req, &key)?;
            let count = req.get("count").and_then(Value::as_u64).ok_or("missing field `count`")?;
            let count = usize::try_from(count).unwrap_or(0).min(account.max_number_of_one_time_keys());
            account.generate_one_time_keys(count);
            Ok(json!({ "account": account.pickle().encrypt(&key) }))
        }
        "account_generate_fallback_key" => {
            let key = pickle_key(req)?;
            let mut account = load_account(req, &key)?;
            account.generate_fallback_key();
            Ok(json!({ "account": account.pickle().encrypt(&key) }))
        }
        "account_mark_published" => {
            let key = pickle_key(req)?;
            let mut account = load_account(req, &key)?;
            account.mark_keys_as_published();
            Ok(json!({ "account": account.pickle().encrypt(&key) }))
        }
        "account_sign" => {
            let key = pickle_key(req)?;
            let account = load_account(req, &key)?;
            Ok(json!({ "signature": account.sign(field(req, "message")?).to_base64() }))
        }
        "ed25519_verify" => {
            let public = Ed25519PublicKey::from_base64(field(req, "public_key")?).map_err(|e| format!("public_key: {e}"))?;
            let signature = Ed25519Signature::from_base64(field(req, "signature")?).map_err(|e| format!("signature: {e}"))?;
            public
                .verify(field(req, "message")?.as_bytes(), &signature)
                .map_err(|e| format!("bad signature: {e}"))?;
            Ok(json!({}))
        }
        "session_outbound" => {
            let key = pickle_key(req)?;
            let account = load_account(req, &key)?;
            let session = account
                .create_outbound_session(SessionConfig::version_1(), curve(req, "identity_key")?, curve(req, "one_time_key")?)
                .map_err(|e| format!("outbound session: {e}"))?;
            let id = session.session_id();
            Ok(json!({ "session": session.pickle().encrypt(&key), "session_id": id }))
        }
        "session_inbound" => {
            let key = pickle_key(req)?;
            let mut account = load_account(req, &key)?;
            let message = PreKeyMessage::from_base64(field(req, "message")?).map_err(|e| format!("pre-key message: {e}"))?;
            let result = account
                .create_inbound_session(SessionConfig::version_1(), curve(req, "identity_key")?, &message)
                .map_err(|e| format!("inbound session: {e}"))?;
            let plaintext = String::from_utf8(result.plaintext).map_err(|_| "plaintext is not UTF-8".to_string())?;
            let id = result.session.session_id();
            Ok(json!({
                "account": account.pickle().encrypt(&key),
                "session": result.session.pickle().encrypt(&key),
                "session_id": id,
                "plaintext": plaintext,
            }))
        }
        "session_encrypt" => {
            let key = pickle_key(req)?;
            let mut session = load_session(req, &key)?;
            let message = session.encrypt(field(req, "plaintext")?).map_err(|e| format!("encrypt: {e}"))?;
            let (kind, body) = match &message {
                OlmMessage::PreKey(m) => (0, m.to_base64()),
                OlmMessage::Normal(m) => (1, m.to_base64()),
            };
            Ok(json!({ "session": session.pickle().encrypt(&key), "type": kind, "body": body }))
        }
        "session_decrypt" => {
            let key = pickle_key(req)?;
            let mut session = load_session(req, &key)?;
            let body = field(req, "body")?;
            let message = match req.get("type").and_then(Value::as_u64) {
                Some(0) => OlmMessage::PreKey(PreKeyMessage::from_base64(body).map_err(|e| format!("message: {e}"))?),
                Some(1) => OlmMessage::Normal(
                    vodozemac::olm::Message::from_base64(body).map_err(|e| format!("message: {e}"))?,
                ),
                _ => return Err("invalid message type".into()),
            };
            let plaintext = session.decrypt(&message).map_err(|e| format!("decrypt: {e}"))?;
            let plaintext = String::from_utf8(plaintext).map_err(|_| "plaintext is not UTF-8".to_string())?;
            Ok(json!({ "session": session.pickle().encrypt(&key), "plaintext": plaintext }))
        }
        "session_id" => {
            let key = pickle_key(req)?;
            Ok(json!({ "session_id": load_session(req, &key)?.session_id() }))
        }
        "version" => Ok(json!({ "bvm_olm": env!("CARGO_PKG_VERSION"), "vodozemac": "0.10.0" })),
        other => Err(format!("unknown op `{other}`")),
    }
}

/// Handles one request (JSON, UTF-8, NUL-terminated). Never unwinds into the
/// caller and never returns null. Free the result with [`bvm_olm_free`].
///
/// # Safety
/// `request` must be null or point to a valid NUL-terminated string.
#[no_mangle]
pub unsafe extern "C" fn bvm_olm_call(request: *const c_char) -> *mut c_char {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Res {
        if request.is_null() {
            return Err("null request".into());
        }
        let text = CStr::from_ptr(request).to_str().map_err(|_| "request is not UTF-8".to_string())?;
        let value: Value = serde_json::from_str(text).map_err(|_| "request is not JSON".to_string())?;
        dispatch(&value)
    }));
    let response = match outcome {
        Ok(Ok(ok)) => json!({ "ok": ok }),
        Ok(Err(err)) => json!({ "err": err }),
        Err(_) => json!({ "err": "internal error" }),
    };
    let text = response.to_string();
    // JSON output never contains interior NUL bytes (they are escaped).
    CString::new(text).unwrap_or_default().into_raw()
}

/// Frees (and first overwrites) a string returned by [`bvm_olm_call`].
///
/// # Safety
/// `response` must come from [`bvm_olm_call`] and be freed only once.
#[no_mangle]
pub unsafe extern "C" fn bvm_olm_free(response: *mut c_char) {
    if response.is_null() {
        return;
    }
    let mut bytes = CString::from_raw(response).into_bytes();
    bytes.zeroize();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(req: Value) -> Value {
        let c = CString::new(req.to_string()).unwrap();
        unsafe {
            let out = bvm_olm_call(c.as_ptr());
            let text = CStr::from_ptr(out).to_str().unwrap().to_owned();
            bvm_olm_free(out);
            serde_json::from_str(&text).unwrap()
        }
    }

    fn ok(req: Value) -> Value {
        let v = call(req);
        v.get("ok").cloned().unwrap_or_else(|| panic!("error: {v}"))
    }

    #[test]
    fn handshake_ratchet_and_errors() {
        let key = STANDARD.encode([7u8; 32]);
        let alice = ok(json!({"op": "account_new", "key": key}))["account"].as_str().unwrap().to_owned();
        let mut bob = ok(json!({"op": "account_new", "key": key}))["account"].as_str().unwrap().to_owned();
        bob = ok(json!({"op": "account_generate_one_time_keys", "key": key, "account": bob, "count": 1}))["account"]
            .as_str().unwrap().to_owned();
        let a = ok(json!({"op": "account_info", "key": key, "account": alice}));
        let b = ok(json!({"op": "account_info", "key": key, "account": bob}));
        let otk = b["one_time_keys"].as_object().unwrap().values().next().unwrap().as_str().unwrap().to_owned();

        let sig = ok(json!({"op": "account_sign", "key": key, "account": bob, "message": otk}))["signature"].clone();
        ok(json!({"op": "ed25519_verify", "public_key": b["ed25519"], "message": otk, "signature": sig}));
        assert!(call(json!({"op": "ed25519_verify", "public_key": a["ed25519"], "message": otk, "signature": sig}))
            .get("err").is_some());

        let out = ok(json!({"op": "session_outbound", "key": key, "account": alice,
                            "identity_key": b["curve25519"], "one_time_key": otk}));
        let enc = ok(json!({"op": "session_encrypt", "key": key, "session": out["session"], "plaintext": "hello"}));
        assert_eq!(enc["type"], 0);
        let inb = ok(json!({"op": "session_inbound", "key": key, "account": bob,
                            "identity_key": a["curve25519"], "message": enc["body"]}));
        assert_eq!(inb["plaintext"], "hello");
        assert_eq!(inb["session_id"], out["session_id"]);

        let reply = ok(json!({"op": "session_encrypt", "key": key, "session": inb["session"], "plaintext": "hi"}));
        assert_eq!(reply["type"], 1);
        let got = ok(json!({"op": "session_decrypt", "key": key, "session": enc["session"],
                            "type": 1, "body": reply["body"]}));
        assert_eq!(got["plaintext"], "hi");

        // Wrong pickle key, unknown op, garbage request: errors, no panics.
        let wrong = STANDARD.encode([8u8; 32]);
        assert!(call(json!({"op": "account_info", "key": wrong, "account": alice})).get("err").is_some());
        assert!(call(json!({"op": "nope"})).get("err").is_some());
        assert!(call(json!({"op": "session_decrypt", "key": key, "session": got["session"], "type": 1, "body": "!!"}))
            .get("err").is_some());
    }
}
