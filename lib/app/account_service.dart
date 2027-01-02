import 'dart:convert';
import 'dart:typed_data';

import '../core/env.dart';
import '../core/ids.dart';
import '../core/log.dart';
import '../data/local/app_database.dart';
import '../data/local/device_key_store.dart';
import '../data/remote/supabase_backend.dart';
import '../domain/lock_service.dart';
import '../domain/message_service.dart';
import '../domain/ports.dart';
import '../domain/models.dart';
import '../domain/wipe_service.dart';
import 'backup_service.dart';

/// A sign-in code was requested too often, or too many wrong codes were typed.
class OtpLimitException implements Exception {
  OtpLimitException.wait(Duration wait)
      : message = 'Please wait ${_format(wait)} before requesting another code.';

  const OtpLimitException.tooManyWrongCodes()
      : message = 'Too many wrong codes. Request a new code.';

  final String message;

  static String _format(Duration d) {
    final s = d.inSeconds + (d.inMilliseconds % 1000 > 0 ? 1 : 0);
    if (s < 60) return '$s s';
    final m = (s / 60).ceil();
    return m == 1 ? '1 minute' : '$m minutes';
  }

  @override
  String toString() => message;
}

/// Registration, new-device sign-in (with backup restore), password reset,
/// profile (username, display name, picture), and key upkeep.
class AccountService {
  AccountService({
    required this.backend,
    required this.crypto,
    required this.lock,
    required this.wipe,
    required this.db,
    required this.keyStore,
    required this.messages,
    required this.backup,
  });

  final SupabaseBackend backend;
  final E2eCrypto crypto;
  final LockService lock;
  final WipeService wipe;
  final AppDatabase db;
  final DeviceKeyStore keyStore;
  final MessageService messages;
  final BackupService backup;

  /// Backup copies fetched after the e-mail code, for [restoreOnThisDevice].
  List<String>? _remoteBackup;

  static const _selfId = selfIdKey;
  static const _selfUsername = 'self.username';
  static const _selfEmail = 'self.email';
  static const _setupComplete = 'setup.complete';

  static const int _oneTimeKeyTarget = 50;
  static const _fallbackRotatedKey = 'olm.fallback.rotatedAt';
  static const Duration _fallbackLifetime = Duration(days: 7);
  static const int _oneTimeKeyLowWater = 20;

  static final RegExp usernamePattern = RegExp(r'^[a-z0-9_]{3,24}$');
  static final RegExp phonePattern = RegExp(r'^\+[1-9][0-9]{6,14}$');
  static final RegExp emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  static String normalizeEmail(String email) => email.trim().toLowerCase();
  static String normalizeUsername(String username) => username.trim().toLowerCase();
  static String normalizePhone(String phone) => phone.replaceAll(RegExp(r'[\s()-]'), '');

  Future<bool> isSetUp() async => await db.read(_setupComplete) == '1' && await lock.isConfigured();

  Future<String?> username() => db.read(_selfUsername);
  Future<String?> userId() => db.read(_selfId);

  /// Makes sure the personal "Saved Messages (You)" chat exists (after
  /// registration, restore and every unlock; cheap when it already exists).
  Future<void> ensureSavedMessages() async {
    final id = await userId();
    final name = await username();
    if (id == null || name == null) return;
    await messages.ensureSavedMessages(selfId: id, username: name);
  }

  /// E-mail with the local part masked, for the reset screen.
  Future<String?> maskedEmail() async {
    final email = await db.read(_selfEmail);
    if (email == null) return null;
    final at = email.indexOf('@');
    if (at <= 1) return email;
    return '${email[0]}${'*' * (at - 1)}${email.substring(at)}';
  }

  // ---------------------------------------------------------------------------
  // Onboarding
  // ---------------------------------------------------------------------------

  // ---------------------------------------------------------------------------
  // Sign-in code limits on this phone. The server (Supabase Auth rate limits,
  // see docs/GO_LIVE.md) enforces its own; these stop the app itself from
  // sending e-mails in a loop and make code guessing pointless.
  // ---------------------------------------------------------------------------

  static const _otpSendsKey = 'otp.sends';
  static const _otpFailsKey = 'otp.fails';
  static const Duration otpResendWait = Duration(seconds: 60);
  static const int _otpSendsPerHour = 5;
  static const int _otpWrongCodesAllowed = 5;

  Future<List<int>> _recentOtpSends(int now) async {
    final raw = await db.read(_otpSendsKey);
    if (raw == null) return [];
    try {
      return [
        for (final v in jsonDecode(raw) as List<dynamic>)
          if (v is int && now - v < const Duration(hours: 1).inMilliseconds && v <= now) v,
      ];
    } on FormatException {
      return [];
    }
  }

  /// How long until another code may be requested (zero when allowed now).
  Future<Duration> otpWaitRemaining() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final sends = await _recentOtpSends(now);
    if (sends.isEmpty) return Duration.zero;
    final last = sends.reduce((a, b) => a > b ? a : b);
    var waitMs = otpResendWait.inMilliseconds - (now - last);
    if (sends.length >= _otpSendsPerHour) {
      final oldest = sends.reduce((a, b) => a < b ? a : b);
      final hourWait = const Duration(hours: 1).inMilliseconds - (now - oldest);
      if (hourWait > waitMs) waitMs = hourWait;
    }
    return Duration(milliseconds: waitMs < 0 ? 0 : waitMs);
  }

  Future<void> _sendCodeLimited(String email, {required bool createUser}) async {
    final wait = await otpWaitRemaining();
    if (wait > Duration.zero) throw OtpLimitException.wait(wait);
    final now = DateTime.now().millisecondsSinceEpoch;
    final sends = await _recentOtpSends(now);
    await backend.sendEmailCode(email, createUser: createUser);
    await db.write(_otpSendsKey, jsonEncode([...sends, now]));
    await db.write(_otpFailsKey, '0');
  }

  Future<void> _verifyCodeLimited(String email, String code) async {
    final fails = int.tryParse(await db.read(_otpFailsKey) ?? '0') ?? 0;
    if (fails >= _otpWrongCodesAllowed) throw const OtpLimitException.tooManyWrongCodes();
    try {
      await backend.verifyEmailCode(email, code.trim());
    } on Object {
      await db.write(_otpFailsKey, '${fails + 1}');
      rethrow;
    }
    await db.write(_otpFailsKey, '0');
  }

  Future<void> sendSignInCode(String email) => _sendCodeLimited(normalizeEmail(email), createUser: true);

  /// Version of TERMS.md the user accepted at sign-up (raise it when the
  /// terms change materially).
  static const String termsVersion = '2027-01-02';
  static const _termsAcceptedKey = 'terms.accepted';

  /// Remembers on this phone which terms version was accepted, and when.
  Future<void> acceptTerms() =>
      db.write(_termsAcceptedKey, '$termsVersion@${DateTime.now().toUtc().toIso8601String()}');

  /// True for the Google Play review account ([Env.reviewEmail]), which
  /// signs in with a password because reviewers cannot receive e-mail codes.
  static bool isReviewEmail(String email) {
    final review = normalizeEmail(Env.reviewEmail);
    return review.isNotEmpty && emailPattern.hasMatch(review) && normalizeEmail(email) == review;
  }

  /// Whether this phone's account is the review account.
  Future<bool> isReviewAccount() async {
    final email = await db.read(_selfEmail);
    return email != null && isReviewEmail(email);
  }

  /// Signs in the review account with its password (set in the Supabase
  /// dashboard) and returns its profile, like [verifySignInCode]. Refuses
  /// every other address, so normal accounts can only use e-mail codes.
  Future<MyProfile?> signInWithReviewPassword(String email, String password) async {
    final normalized = normalizeEmail(email);
    if (!isReviewEmail(normalized)) throw StateError('password sign-in is only for the review account');
    await backend.signInWithPassword(normalized, password);
    return _afterSignIn(normalized);
  }

  /// Verifies the code and returns the existing profile (new device) or null
  /// (a username still has to be chosen).
  Future<MyProfile?> verifySignInCode(String email, String code) async {
    final normalized = normalizeEmail(email);
    await _verifyCodeLimited(normalized, code);
    return _afterSignIn(normalized);
  }

  Future<MyProfile?> _afterSignIn(String normalized) async {
    await db.write(_selfEmail, normalized);
    final profile = await backend.myProfile();
    _remoteBackup = null;
    if (profile != null) {
      try {
        _remoteBackup = await backup.fetchRemote();
      } on Object catch (e) {
        logDebug('backup: fetch failed (${e.runtimeType})');
      }
    }
    return profile;
  }

  /// Whether the account has a backup this phone can restore.
  bool get hasRemoteBackup => _remoteBackup != null;

  /// New or reinstalled phone: opens the backup with the existing app
  /// password and restores passwords, profile and contacts (chats empty).
  /// Returns which password was typed, or null when it is wrong.
  ///
  /// Typing the secondary password behaves like unlocking with it: the
  /// contacts look the same, and wipe commands go to every chat with an
  /// auto-delete timer.
  Future<UnlockMode?> restoreOnThisDevice({required MyProfile profile, required String password}) async {
    final copies = _remoteBackup;
    if (copies == null) throw StateError('no backup');
    final restored = await backup.open(copies, password, userId: profile.userId);
    if (restored == null) return null;
    await lock.importVerifiers(main: restored.mainVerifier, secondary: restored.secondaryVerifier);
    final result = await lock.verify(password);
    if (result == UnlockResult.invalid) return null;
    await backup.importKeys(restored);
    await _becomeCurrentDevice();
    await _finishSetup(profile.username);
    await ensureSavedMessages();
    await backup.restoreContent(restored, backend);
    // Backups from before format 2 hold the same content in both copies;
    // typing the secondary password then still erases its chats.
    final mode = result == UnlockResult.duress ? UnlockMode.duress : UnlockMode.normal;
    if (mode == UnlockMode.duress) await wipe.duressWipe();
    final at = restored.createdAtMs;
    if (at != null) {
      // Shown in the notes chat, so a backup older than expected is noticed
      // (the server could serve an old one; audit M9).
      await messages.addNotice(
        profile.userId,
        'Your passwords, profile and contacts were restored from a backup made on ${_formatDate(at)}. '
        'If you changed something after that date, set it again.',
      );
    }
    _remoteBackup = null;
    return mode;
  }

  static String _formatDate(int epochMs) {
    final d = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<bool> usernameAvailable(String username) =>
      backend.usernameAvailable(normalizeUsername(username));

  /// First registration: identity keys, directory entry, passwords.
  Future<void> register({
    required String username,
    required String phone,
    required String mainPassword,
    String? secondaryPassword,
    String? displayName,
  }) async {
    final name = cleanDisplayName(displayName);
    if (name != null) await db.write(selfDisplayNameKey, name);
    await _registerAccount(
      username: username,
      phone: phone,
      mainPassword: mainPassword,
      secondaryPassword: secondaryPassword,
    );
    if (name != null) await messages.bumpProfileVersion();
  }

  Future<void> _registerAccount({
    required String username,
    required String phone,
    required String mainPassword,
    String? secondaryPassword,
  }) async {
    final name = normalizeUsername(username);
    final number = normalizePhone(phone);
    if (!usernamePattern.hasMatch(name)) throw ArgumentError('invalid username');
    if (!phonePattern.hasMatch(number)) throw ArgumentError('invalid phone number');
    await lock.configure(main: mainPassword, secondary: secondaryPassword);
    final keys = await crypto.createIdentity(oneTimeKeys: _oneTimeKeyTarget);
    await backend.createAccount(username: name, phone: number, keys: keys);
    await crypto.markPublished();
    await _finishSetup(name);
  }

  /// Existing account, new (or reinstalled) phone: fresh identity keys. Chat
  /// history never moves between phones. The previous phone is signed out and
  /// the server refuses its relay calls from now on (one phone per account).
  Future<void> continueOnThisDevice({
    required MyProfile profile,
    required String mainPassword,
    String? secondaryPassword,
  }) async {
    await lock.configure(main: mainPassword, secondary: secondaryPassword);
    await _becomeCurrentDevice();
    await _finishSetup(profile.username);
  }

  Future<void> _becomeCurrentDevice() async {
    final keys = await crypto.createIdentity(oneTimeKeys: _oneTimeKeyTarget);
    await backend.replaceDeviceKeys(keys);
    await crypto.markPublished();
    await db.remove(deviceReplacedKey);
    try {
      await backend.signOutOtherSessions();
    } on Object {
      // The other phone is cut off by the key check anyway.
      logDebug('account: could not revoke other sessions');
    }
  }

  // ---------------------------------------------------------------------------
  // One phone per account
  // ---------------------------------------------------------------------------

  /// Set when the server reported that another phone took over the account.
  static const deviceReplacedKey = 'device.replaced';

  Stream<bool> watchDeviceReplaced() => db.watchValue(deviceReplacedKey).map((v) => v == '1');

  Future<bool> isDeviceReplaced() async => await db.read(deviceReplacedKey) == '1';

  Future<void> markDeviceReplaced() => db.write(deviceReplacedKey, '1');

  /// The account moved to another phone and the owner wants it back here:
  /// verify the e-mail code, then register fresh keys for this phone. Local
  /// chats stay; new sessions are set up as messages are sent.
  Future<void> takeOverAccount(String code) async {
    await reconnect(code);
    await _becomeCurrentDevice();
  }

  Future<void> _finishSetup(String username) async {
    final id = backend.userId;
    if (id == null) throw StateError('not signed in');
    await db.write(_selfId, id);
    await db.write(_selfUsername, username);
    await db.write(_setupComplete, '1');
  }

  // ---------------------------------------------------------------------------
  // Forgot password
  // ---------------------------------------------------------------------------

  /// Step 1, before anything else: delete every timer-enabled chat on this
  /// phone so a reset can never be used to get around the secondary password.
  Future<void> beginPasswordReset() => wipe.wipeBeforePasswordReset();

  /// Step 2: e-mail code to the account's address.
  Future<void> sendResetCode() async {
    final email = await db.read(_selfEmail);
    if (email == null) throw StateError('no e-mail on record');
    await _sendCodeLimited(email, createUser: false);
  }

  /// Signs this phone in again after the server session was lost, without
  /// touching local data. Uses the account's own e-mail address only.
  Future<void> reconnect(String code) async {
    final email = await db.read(_selfEmail);
    if (email == null) throw StateError('no e-mail on record');
    await _verifyCodeLimited(email, code);
    await _checkSameAccount();
  }

  /// [reconnect] for the review account, with its password instead of a code.
  Future<void> reconnectWithReviewPassword(String password) async {
    final email = await db.read(_selfEmail);
    if (email == null || !isReviewEmail(email)) throw StateError('not the review account');
    await backend.signInWithPassword(email, password);
    await _checkSameAccount();
  }

  /// [takeOverAccount] for the review account.
  Future<void> takeOverWithReviewPassword(String password) async {
    await reconnectWithReviewPassword(password);
    await _becomeCurrentDevice();
  }

  Future<void> _checkSameAccount() async {
    if (backend.userId != await db.read(_selfId)) {
      await backend.signOutLocally();
      throw StateError('the code belongs to a different account');
    }
  }

  /// Step 3: verify the code and set new passwords.
  Future<void> completePasswordReset({
    required String code,
    required String mainPassword,
    String? secondaryPassword,
  }) async {
    final email = await db.read(_selfEmail);
    if (email == null) throw StateError('no e-mail on record');
    LockService.validate(mainPassword);
    await _verifyCodeLimited(email, code);
    if (backend.userId != await db.read(_selfId)) {
      await backend.signOutLocally();
      throw StateError('the code belongs to a different account');
    }
    // Again here, not only on the first screen: no path to new passwords
    // skips the erase of the protected chats.
    await wipe.wipeBeforePasswordReset();
    await lock.configure(main: mainPassword, secondary: secondaryPassword);
  }

  // ---------------------------------------------------------------------------
  // Profile
  // ---------------------------------------------------------------------------

  Future<String?> displayName() async => cleanDisplayName(await db.read(selfDisplayNameKey));

  /// The name people you chat with see instead of your username (empty =
  /// show the username). Sent end-to-end encrypted with your profile; the
  /// server never sees it.
  Future<void> setDisplayName(String? value) async {
    final name = cleanDisplayName(value);
    if (name == await displayName()) return;
    if (name == null) {
      await db.remove(selfDisplayNameKey);
    } else {
      await db.write(selfDisplayNameKey, name);
    }
    await messages.bumpProfileVersion();
  }

  /// Changes the public username (at most once every 24 hours). People you
  /// chat with see the new name on their next sync.
  Future<void> changeUsername(String username) async {
    final name = normalizeUsername(username);
    if (!usernamePattern.hasMatch(name)) throw ArgumentError('invalid username');
    if (name == await this.username()) return;
    await backend.changeUsername(name);
    await db.write(_selfUsername, name);
    await ensureSavedMessages();
    await messages.bumpProfileVersion();
  }

  /// Sets the profile picture (a small JPEG from ImageProcessor). It is sent,
  /// end-to-end encrypted, only to accepted chats; the server never stores it.
  Future<void> setAvatar(Uint8List jpeg) async {
    await db.setAvatar(selfAvatarId, jpeg, DateTime.now().millisecondsSinceEpoch);
    await messages.bumpProfileVersion();
  }

  Future<void> removeAvatar() async {
    await db.removeAvatar(selfAvatarId);
    await messages.bumpProfileVersion();
  }

  // ---------------------------------------------------------------------------
  // Upkeep
  // ---------------------------------------------------------------------------

  /// Registers a random token so the background task can ask the server
  /// whether new messages wait (notifications without Firebase). Done once
  /// per phone and account.
  Future<void> ensureInboxToken() async {
    final uid = backend.userId;
    if (uid == null) return;
    final deviceKey = await crypto.identityKey();
    final existing = await keyStore.inboxCredentials();
    if (existing != null && existing.userId == uid && existing.deviceKey == deviceKey) return;
    final token = base64Url.encode(secureRandomBytes(32)).replaceAll('=', '');
    await backend.setInboxToken(token);
    await keyStore.saveInboxCredentials(InboxCredentials(userId: uid, token: token, deviceKey: deviceKey));
  }

  /// Keeps enough signed one-time keys on the server for new contacts.
  /// Throws [DeviceReplacedException] when another phone owns the account.
  Future<void> maintainKeys() async {
    try {
      final profile = await backend.myProfile();
      if (profile == null) return;
      if (profile.identityKey != await crypto.identityKey()) throw const DeviceReplacedException();
      // The fallback key is reusable by design; a new one every week limits
      // how long any single one can be used (audit H5). vodozemac keeps the
      // previous one for messages still on their way.
      final now = DateTime.now().millisecondsSinceEpoch;
      final rotatedAt = int.tryParse(await db.read(_fallbackRotatedKey) ?? '');
      if (rotatedAt == null) await db.write(_fallbackRotatedKey, '$now');
      final rotate = rotatedAt != null && now - rotatedAt > _fallbackLifetime.inMilliseconds;
      if (!rotate && profile.oneTimeKeyCount >= _oneTimeKeyLowWater) return;
      final missing = profile.oneTimeKeyCount >= _oneTimeKeyLowWater ? 0 : _oneTimeKeyTarget - profile.oneTimeKeyCount;
      final upload = await crypto.generateKeys(count: missing, rotateFallback: rotate);
      await backend.uploadKeys(upload.oneTimeKeys, fallbackKey: upload.fallbackKey);
      await crypto.markPublished();
      if (rotate) await db.write(_fallbackRotatedKey, '$now');
    } on DeviceReplacedException {
      rethrow;
    } on Object catch (e) {
      logDebug('keys: upkeep skipped (${e.runtimeType})');
    }
  }
}
