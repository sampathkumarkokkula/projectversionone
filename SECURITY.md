# BVM security model

This document describes what BVM protects, how, and where the protection ends.
It reflects the code in this repository (milestone M1, Android).

## 1. End-to-end encryption

### Library choice

The brief asked to evaluate `libsignal_protocol_dart` and Famedly's
`dart-vodozemac` and to pick the actively maintained one. State in October 2026:

| | libsignal_protocol_dart 0.8.2 | vodozemac 0.9.0 / flutter_vodozemac 0.9.0 |
|---|---|---|
| Protocol | Signal: X3DH + Double Ratchet | Olm: triple-DH handshake + Double Ratchet |
| Implementation | Pure-Dart port of the (retired) libsignal-protocol-java | Dart bindings (flutter_rust_bridge) to vodozemac, Matrix's Rust implementation |
| Audit | No public audit of the Dart port | vodozemac audited by Least Authority (2022) |
| Activity | Last release June 2026, last commit June 2026 | Last release 19 Oct 2026; vodozemac core commits in the last week |
| License | GPL-3.0 | Bindings AGPL-3.0, vodozemac core Apache-2.0 |
| Android build | Pure Dart | Compiles the Rust crate (Rust toolchain required; `scripts/setup-toolchain.ps1` installs it) |

**Chosen: vodozemac.** It is the more actively maintained of the two, its core
is independently audited, and its primitives are memory-safe Rust from the
dalek and RustCrypto projects instead of pure-Dart curve arithmetic. BVM uses
only its high-level API (Account, Session, Ed25519 signatures, encrypted
pickles); no cryptographic primitive is implemented in this repository.

Also noted: `libsignal_dart` (a community wrapper around Signal's official Rust
`libsignal`, AGPL-3.0) is active but very new, with a single maintainer.

> **License (resolved).** The AGPL-3.0 Dart bindings (`vodozemac`,
> `flutter_vodozemac`) were replaced by BVM's own bindings in
> `native/bvm_olm`, written from scratch against the Apache-2.0 vodozemac
> core 0.10.0. The last version with the AGPL bindings is the git tag
> `agpl-vodozemac-1.0` (and a separate copy in the `projectversiononebvm`
> repository).
>
> * **Interface:** one C function takes a JSON request and returns a JSON
>   response. Accounts and sessions cross the boundary only as vodozemac's
>   own encrypted pickles, so no native object outlives a call.
> * **Safety at the boundary:** panics are caught there, and the request and
>   response buffers (which carry the pickle key) are overwritten before
>   they are freed.
> * **Same cryptography as before:** the same vodozemac version, high-level
>   API and session configuration v1. A one-time test opened pickles and
>   messages of the old bindings with the new ones and the other way round,
>   so updated phones keep their keys and talk to phones that have not
>   updated.
> * **Licences:** all 79 Rust dependencies are MIT, Apache-2.0, BSD,
>   Unlicense or Unicode licensed; `package:ffi` is BSD-3-Clause.

### How Olm maps to the brief's "X3DH + Double Ratchet"

* Each phone has an Olm account: a Curve25519 identity key and an Ed25519
  signing key.
* At registration it uploads 50 one-time keys and one fallback key, each
  signed with the Ed25519 key (`bvm-key-v1:<key>`). The fallback key plays the
  role of Signal's signed prekey: it is used only when the one-time keys run
  out. The app tops the one-time keys up when fewer than 20 remain.
* To start a chat, the sender claims one key through `claim_one_time_key`
  (atomically deleted on the server), verifies its signature against the
  peer's Ed25519 key and creates an outbound Olm session (triple
  Diffie-Hellman). From then on the Double Ratchet provides forward secrecy
  and post-compromise security, as in Signal.
* The recipient creates the inbound session from the first (pre-key) message;
  vodozemac removes the used one-time key and checks the identity key.
* Olm session config v1 (the audited, libolm-compatible default) is used.

### Authentication of keys

Identity keys come from the server, so a malicious server could substitute
them. BVM pins each peer's keys on first contact (trust on first use), shows
"Your security code with X changed" when they change, and shows a 60-digit
**safety number** (Chat info) derived from both Ed25519 keys. Comparing it in
person or on a call detects a key substitution.

### Message format

Inside the encryption: a JSON payload (`text`, `receipt`, `delete`, `wipe`,
`timer`, `hello`) padded with spaces to a multiple of 256 bytes. Outside: the
Olm message type and ciphertext in `relay.ciphertext`.

### What the server can see (metadata)

The relay is end-to-end encrypted but not anonymous. The server sees: sender
and recipient user ids, the envelope type column (`message`, `receipt`,
`delete`, `timer_change`), padded ciphertext size, timestamps, IP addresses
(Supabase logs), and when push wake-ups are sent. A duress wipe travels as type
`delete`, the same type as a routine relayed timer deletion. There is no sealed
sender and no post-quantum key agreement (Signal has both).

Since v2 the server also sees: a photo as several `message` envelopes of up
to 64 KB sent together (so it can guess "this was a photo" and its rough
size); profile-picture updates as `receipt` envelopes; who blocked and who
reported whom; and, roughly every 15 minutes, an unauthenticated inbox check
per phone (user id + random token, answered with a count).

### Photos and profile pictures

The phone re-encodes every picture with `package:image` before it is
encrypted: camera rotation is applied, then all EXIF/ICC/text metadata is
dropped (GPS location, camera model, timestamps), and the image is shrunk
(photos: at most 1600 px, about 300 KB; profile pictures: 256 px square, about
24 KB). A photo is split into 30 KB parts; every part is an ordinary Olm
message (authenticated encryption), and a SHA-256 of the whole JPEG inside
the encrypted parts is checked after joining them, so parts cannot be mixed
between photos. No extra cryptography is used for attachments. Photo parts
expire on the server after 7 days at most. Profile pictures go only to
accepted, unblocked chats; usernames are always taken from the directory, never
from a peer's message, so a peer cannot pose as someone else.

### Saved Messages

The notes chat is a local chat row whose id is the user's own id and whose
pinned "identity key" is the marker `bvm:saved-messages` (never a valid
Curve25519 key). `Outbound.enqueue` refuses to encrypt or queue anything for
it and `SessionEstablisher.ensure` never sets up a session, so its messages
exist only in the SQLCipher database. It is left out of the account backup
and the directory refresh. The server still refuses self-sessions
(`claim_one_time_key` rejects the caller's own id).

## 2. Data at rest on the phone

* **Database:** SQLite with SQLCipher (community edition bundled by
  `package:sqlite3` build hooks, `source: sqlcipher`), opened with a random
  256-bit raw key. The key is generated on first launch and kept in
  `flutter_secure_storage` (AES-GCM, key wrapped by the Android Keystore). The
  app refuses to run if SQLCipher is not linked. `secure_delete` overwrites
  deleted rows; wipes also checkpoint and truncate the WAL file.
* **Olm state:** the pickled account and sessions are additionally encrypted
  with a second random 256-bit key (the "pickle key") from secure storage.
* **Supabase session:** stored in secure storage, not in SharedPreferences.
* **Backups:** `allowBackup="false"`, full-backup exclusions and
  data-extraction rules exclude every domain from cloud backup and from
  device-to-device transfer.
* A unit test (`test/encrypted_database_test.dart`) checks that the database
  file contains no plaintext and does not open with a wrong key.

## 3. The app lock (main and secondary password)

* The server authenticates the device session with an e-mail one-time code.
  The two passwords are a local lock and never leave the phone; only the
  encrypted account backup (section 3, "Account backup") is derived from them.
* Both passwords are stored as Argon2id verifiers (PHC strings, 16-byte random
  salt, 19 MiB, 2 passes, 1 lane = the OWASP recommendation) via the pure-Dart
  `hashlib` package, checked against RFC 9106 vectors upstream. The parameters
  live in each PHC string and can be raised later.
* **Two slots always exist.** Without a secondary password, the second slot
  holds the verifier of a random 256-bit password nobody knows, so the stored
  data looks the same whether or not one is set.
* **Every unlock attempt computes both hashes** (in two isolates), so main,
  secondary and wrong passwords cost the same time. The comparison is
  constant-time. A unit test asserts both verifiers run for every attempt.
* After 5 wrong attempts, waiting times start at 30 s and double.
* The password is asked on every cold start. Returning within 60 s of leaving
  the app does not lock; after 60 s the app locks (also while in the
  background, via a timer). There is no biometric unlock.

### Secondary (duress) password

Unlocking with it is indistinguishable on screen from a normal unlock. Before
the chat list is shown, in one database transaction, BVM:

1. deletes the full conversation (all messages and photos) of **the chat the
   user selected** under Settings > Chats erased by secondary password. The
   free version allows one chat (`WipeService.freeEraseLimit`); selecting
   another replaces it, and the decoy selection follows the same rule. Chats
   selected before the limit existed, or restored from a backup, stay
   selected until changed. The personal Saved Messages chat cannot be
   selected in the free version (`WipeService.setSelected` refuses it and the
   screen does not list it), so a secondary-password unlock never touches it;
2. drops that chat's unsent messages and pending deletes, and records a wipe
   time so messages sent before it that arrive later are discarded;
3. queues an end-to-end-encrypted wipe command for each such peer in the local
   outbox.

The chat entries stay, empty. The outbox is sent as soon as the relay is reachable;
the server holds the command until the peer's app collects it (up to 30 days).
The peer's app deletes the same conversation silently. No banner, toast,
notification or delay is shown on either phone. Wipe commands do not trigger a
push notification.

Settings never reveal whether a secondary password exists. Inside a session
that was unlocked with the secondary password, the settings act on what the
person holding the phone believes are "the" passwords:

* "Change password" changes the password that unlocked the session (the main
  one keeps working).
* "Secondary password" sets a **third** verifier slot (`lock.tertiary`) that
  also unlocks in duress mode. A duress session can never write, test or
  reveal the main password (audit H1, v1.0 hardening). Both kinds of session
  run the same checks, give the same error messages and compute the same
  number of Argon2id hashes (all three slots every time).
* "Chats erased by secondary password" shows and edits a separate decoy
  selection (always present, initially empty) that has no effect, so the
  real selection is never visible in such a session.
* The unlock waits only for a small transaction that hides the selected
  chat (`chats.cleared_at`), drops its unsent envelopes and queues the wipe
  commands; the rows are deleted right after. The unlock time therefore does
  not depend on the size of the protected chat (audit M8).

The real selection is stored in the local encrypted database and only in the
**main** copy of the encrypted account backup (see below).

### Forgot password

Before anything else, "Forgot password" permanently deletes every selected
chat on this phone (local only, no relay), so a reset cannot be
used to get around the secondary password. Then the account e-mail receives a
one-time code, and new passwords are set.

### Account backup (v3)

So that a new or reinstalled phone keeps the passwords and the contact list,
the phone uploads an encrypted backup to `private.account_backups` (RPCs
`put_account_backup`, which requires the current device key, and
`get_account_backup`, own row only).

* **Content:** both Argon2id lock verifiers, both backup slot keys, the
  display name, the own profile picture and the contact list (user id,
  username, display name, timer, block flag). **Never messages, session keys
  or Olm identity keys.** The JSON is padded to a multiple of 8 KB.
* **Encryption:** AES-256-GCM (`package:cryptography`), key = Argon2id(password,
  16-byte random salt, 32 MiB, 3 passes, 1 lane). Two copies are stored, one
  under the main password and one under the secondary password; without a
  secondary password, that copy uses a random 256-bit key nobody knows. The
  copies have the same size and are stored in random order, so the server
  cannot tell which is which or whether a secondary password exists.
* **Restore:** after the e-mail code, the new phone asks for the existing app
  password and tries it on both copies. The main password restores normally.
  The secondary password restores the same content and then runs the duress
  wipe (section "Secondary password"), so the peers' copies of timer chats are
  deleted as on a normal duress unlock. The phone creates new Olm keys, and
  each restored contact gets a fresh session plus a content-free hello, so
  their next message is encrypted for the new phone.
* The backup is re-uploaded when its content changes (checked on each sync,
  compared by hash). Installs from before v3 get their backup key on the next
  unlock; until the secondary password is used or set again, the secondary
  copy uses a random key.
* **Trade-off:** whoever holds the database (the operator, or an attacker who
  breaches it) can try to guess the app password offline against the backup,
  at the Argon2id cost per guess. A strong password matters more than before
  (minimum 10 characters since v1.0).
  "Start fresh" ignores the backup and replaces it with the new one.
* **Format 2 (v1.0 hardening, audits H2, M2, M7, M9):** the two copies no
  longer hold the same content. The main copy holds the main and secondary
  verifiers and keys and the real erase selection. The secondary copy is
  written as if the secondary password were the main one: the secondary and
  tertiary verifiers and keys and the decoy selection, nothing about the main
  password. Opening either copy gives the same structure, so a coercer with
  the secondary password cannot tell which copy they opened, cannot see the
  protected chat and gets no main-password verifier to attack. Restoring
  either copy makes the typed password the main one on the new phone (so a
  restore with the secondary password no longer erases the peers' copies;
  backups in the old format still do). Each copy is bound to the account id
  (AES-GCM associated data), carries a counter and its creation time, and the
  restore leaves "restored from a backup made on <date>" in Saved Messages,
  so an older backup served by the server is noticed. Contacts' pinned
  signing keys are in the backup; a contact whose directory key differs at
  restore gets a key-change notice and sending pauses until confirmed.

## 4. Auto-delete timers

* Options: Off, 1 day, 1 week (1 hour and 5 hours were removed in v2; values
  from older apps are still honoured). Free version: at most 2 chats
  with a timer at a time (enabling a third shows the upsell). A timer set by
  the peer is always honoured, even beyond the local limit: refusing it would
  keep their messages longer than they asked.
* The timer value at sending time travels with each message. The countdown
  starts when the message is sent (receivers use the earlier of the sender's
  timestamp and their own clock). Messages sent before a timer was enabled
  never expire.
* Enforcement: expired messages are hidden immediately; a sweep deletes them
  every 5 seconds while the app runs and every 15 minutes via WorkManager
  while it is closed. The sender also relays an encrypted delete command for
  its expired messages, which corrects a peer whose clock is behind.
* On the server, an undelivered timed message expires with its timer.

## 5. Other hardening

* `FLAG_SECURE` blocks screenshots, screen recording and casting in release
  builds (debuggable `flutter run` builds skip it for store screenshots); recents
  thumbnails are blank (`setRecentsScreenshotEnabled(false)` on Android 13+),
  plus an in-app cover while the app is inactive.
* All text fields ask the keyboard for incognito mode
  (`IME_FLAG_NO_PERSONALIZED_LEARNING`), no suggestions, no autocorrect, no
  autofill. No `PROCESS_TEXT` integrations in text-selection menus.
* No presence, no last seen, no contact upload. Discovery is by exact username
  only; the directory cannot be listed (RLS + RPCs).
* Push: data-only FCM message `{"t":"wake"}`; the phone shows "BVM - New
  message", hidden on the lock screen. FCM auto-init, analytics and the
  advertising id are disabled.
* Release builds: Dart obfuscation, R8 shrinking, `android.util.Log` calls
  stripped, `debugPrint`/`print` silenced, TLS only.
* Server: Row Level Security on every table, SECURITY DEFINER RPCs with an
  empty `search_path`, nothing executable by `anon` except the token-protected
  `inbox_pending` check, phone numbers encrypted
  with pgcrypto using a key held in Supabase Vault, relay rows clamped to a
  30-day TTL and purged by pg_cron.

## 6. Known limits

* **A second camera can photograph the screen.** FLAG_SECURE only stops
  software capture.
* **A rooted or compromised phone weakens every on-device protection**:
  malware with root can read memory, the Keystore-protected keys, keystrokes
  and the screen. Argon2id verifiers can then be attacked offline; the
  parameters are a trade-off with unlock time in pure Dart.
* **Remote deletion relies on the peer running the real app.** A modified
  client, a backup of the peer's phone, or the peer's own screenshots (on
  other devices) can keep messages. Wipe commands are delivered only when the
  peer's app next connects (within 30 days).
* The server sees metadata (section 1). Supabase and Google (FCM) are trusted
  not to log beyond their standard logs.
* The keyboard incognito flag is a request; a third-party keyboard can ignore it.
* Dart strings (typed passwords, decrypted text in memory) cannot be wiped
  reliably from memory.
* One phone per account. Signing in on a new phone creates new keys; history
  never moves and contacts see a security-code change ("X signed in again or
  moved to a new phone"). The account backup restores passwords and contacts,
  not messages.
* Display names are chosen freely and are not unique. The UI always shows the
  username next to a display name; the safety number is the real check.
* Rate limits use a sliding window since v7 (no double bursts at window
  edges) and also cover fetching, acknowledging, key uploads, push and inbox
  tokens, blocking, device takeover (10 per day) and account creation. Each
  target hands out at most 100 one-time keys per hour; after that only the
  fallback key. Rate limits (v4 migration) are per account: 200 username lookups, 200
  one-time-key claims (20 per target), 3000 relay envelopes and 60 backup
  uploads per hour, 20 spam reports per day; over a limit the call fails with
  SQLSTATE BVM05. Someone with many accounts gets proportionally more, bounded
  by the Auth sign-up and OTP limits. Draining a user's one-time keys remains
  possible slowly; the fallback key keeps sessions possible.
* Storage caps (v7): every envelope type has a size limit (messages and
  receipts 64 KB, deletes 16 KB, timer changes 4 KB) and counts in the inbox
  quota; each sender has a byte budget (25 MB per hour, 100 MB per day); when
  all waiting data together exceeds 250 MB the server refuses new messages
  (wipe and delete commands still pass); inboxes of phones that never fetched
  are purged after a day. All values are in `private.settings`.
* Inbox quota (v5 migration): at most 10 MB of undelivered data per
  recipient and 3 MB per sender. Over it, senders keep messages in their own
  outbox and retry. Four or more accounts could fill someone's inbox and delay
  other senders until the recipient opens the app (which empties it) or the
  data expires; blocking the senders removes their queued data at once.
* Spam reports (v7): five reports from accounts older than 3 days only
  *restrict* an account (not findable, cannot start new chats; existing chats
  keep working). Suspension and the e-mail ban are operator decisions
  (`private.suspend_user`, `private.unsuspend_user`, review list
  `private.restricted_accounts`). A freed username is held for 30 days.
* Image decoding (Flutter/Skia for display, package:image for re-encoding)
  processes pictures from other people; a decoder bug could be exploitable.
  Only JPEGs are accepted from peers, their real frame size is read from the
  header and refused above 4096 px / 16 MP (profile pictures 1024 px), and the
  viewers decode at most 2048 px.
* The "device key" check on the server uses the phone's public identity key.
  It stops a replaced phone from fetching or sending, but it is not a secret:
  a stolen login session can act as the account. Taking over the account on a
  new phone signs all other sessions out.
* Key changes (TOFU): the server could still hand out its own keys for a
  contact. Since v1.0 the app decrypts with the pinned key first, never
  re-keys automatically after a decryption failure, shows a notice for every
  change and sends nothing to that contact until the user taps OK. Comparing
  the safety number is the real check.
* Replays: a pre-key message that recreates an Olm session already seen is
  refused (the fallback key can be reused by design), and the fallback key is
  rotated weekly.
* A coercer who sets a "secondary password" in a duress session gets a
  password that unlocks in duress mode on this phone, but it does not open
  any backup copy (there are two copies, not three). Trying it on a new phone
  would fail.
* Local data is encrypted with a key in the Android Keystore, not with the app
  password, so the background timer sweep can run while BVM is locked. A
  forensic tool that can read the Keystore of a phone unlocked since boot can
  read the database.
* Copy text puts message text on the system clipboard, where other apps and
  keyboards may read it.
* If the Keystore entry is lost, the database cannot be decrypted and the app
  starts over.

## 7. Reporting a vulnerability

Send details to bvm.apps.official@gmail.com. Please do not open public issues
for security problems.
