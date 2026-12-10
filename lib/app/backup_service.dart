import 'dart:convert';
import 'dart:typed_data';

import '../core/log.dart';
import '../data/crypto/account_backup.dart';
import '../data/local/app_database.dart';
import '../data/remote/supabase_backend.dart';
import '../domain/lock_service.dart';
import '../domain/message_service.dart';
import '../domain/models.dart';
import '../domain/ports.dart';

/// What a backup restores on a new phone. Never contains messages.
class RestoredAccount {
  const RestoredAccount({
    required this.mainVerifier,
    required this.secondaryVerifier,
    required this.mainKey,
    required this.secondaryKey,
    required this.displayName,
    required this.avatar,
    required this.chats,
    this.createdAtMs,
    this.counter = 0,
  });

  final String mainVerifier;
  final String secondaryVerifier;
  final SlotKey mainKey;
  final SlotKey secondaryKey;
  final String? displayName;
  final Uint8List? avatar;
  final List<BackupChat> chats;

  /// When the backup was written (format 2 and later), shown after a restore
  /// so an old backup served in place of the current one is noticed.
  final int? createdAtMs;
  final int counter;
}

/// Password-protected account backup, so signing in on a new or reinstalled
/// phone keeps the app passwords, profile and contact list (chats come back
/// empty: history never leaves the phones).
///
/// Two copies are stored. Each is encrypted with a key derived from one
/// password and holds only what that password's holder may know (audit H2):
///
/// * the **main copy** (main password): main and secondary password, the real
///   selection of chats the secondary password erases;
/// * the **secondary copy** (secondary password, or a random key when there
///   is none): written exactly as if the secondary password were the main
///   one, with the duress session's own "secondary" password and its decoy
///   selection. It contains nothing about the main password.
///
/// Both copies have the same structure and size, so neither the server nor
/// anyone holding one password can tell which copy they opened. Restoring
/// either one gives a phone on which the typed password is the main one.
class BackupService implements SlotKeyListener {
  BackupService({required this.db, required this.backend, required this.messages});

  final AppDatabase db;
  final SupabaseBackend backend;
  final MessageService messages;

  /// Set right after construction (the lock service needs this as listener).
  late final LockService lock;

  static const _keyMain = 'backup.key.main';
  static const _keySecondary = 'backup.key.secondary';
  static const _keyTertiary = 'backup.key.tertiary';
  static const _lastHash = 'backup.hash';
  static const _counter = 'backup.counter';
  static const _decoySelection = 'wipe.decoy';

  String _slotKeyName(PasswordSlot slot) => switch (slot) {
        PasswordSlot.main => _keyMain,
        PasswordSlot.secondary => _keySecondary,
        PasswordSlot.tertiary => _keyTertiary,
      };

  Future<SlotKey?> _slotKey(PasswordSlot slot) async {
    final raw = await db.read(_slotKeyName(slot));
    if (raw == null) return null;
    try {
      return SlotKey.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  Future<SlotKey> _slotKeyOrRandom(PasswordSlot slot) async {
    final existing = await _slotKey(slot);
    if (existing != null) return existing;
    final random = SlotKey.random();
    await _storeSlotKey(slot, random);
    return random;
  }

  Future<void> _storeSlotKey(PasswordSlot slot, SlotKey key) =>
      db.write(_slotKeyName(slot), jsonEncode(key.toJson()));

  @override
  Future<void> slotChanged(PasswordSlot slot, String? password) async {
    await _storeSlotKey(slot, password == null ? SlotKey.random() : await BackupCipher.newSlotKey(password));
  }

  /// Fills in the backup key of the slot that was just unlocked when it is
  /// missing (passwords set before backups existed). Runs after unlocking.
  Future<void> onUnlocked(String password, UnlockMode mode) async {
    try {
      if (mode == UnlockMode.normal) {
        if (await _slotKey(PasswordSlot.main) == null) await slotChanged(PasswordSlot.main, password);
      } else if (await _slotKey(PasswordSlot.secondary) == null) {
        // A duress session cannot tell its slot apart cheaply; the secondary
        // slot is the common case. Wrong guesses only cost a re-upload.
        await slotChanged(PasswordSlot.secondary, password);
      }
      await _slotKeyOrRandom(PasswordSlot.secondary);
      await _slotKeyOrRandom(PasswordSlot.tertiary);
    } on Object catch (e) {
      logDebug('backup: slot key update failed (${e.runtimeType})');
    }
  }

  Future<Set<String>> _decoyIds() async {
    final raw = await db.read(_decoySelection);
    if (raw == null) return {};
    try {
      return {for (final v in jsonDecode(raw) as List<dynamic>) if (v is String) v};
    } on FormatException {
      return {};
    }
  }

  /// The content of one copy, without the time stamp and counter (so an
  /// unchanged account is not uploaded again).
  Future<Map<String, Object?>?> _view({required bool main}) async {
    final verifiers = await lock.exportVerifiers();
    final keyMain = await _slotKey(PasswordSlot.main);
    if (verifiers == null || keyMain == null) return null;
    final keySecondary = await _slotKeyOrRandom(PasswordSlot.secondary);
    final keyTertiary = await _slotKeyOrRandom(PasswordSlot.tertiary);
    final avatar = await db.avatarOf(selfAvatarId);
    final chats = await messages.backupChats();
    final decoy = main ? const <String>{} : await _decoyIds();
    return {
      'v': 2,
      'lock': main
          ? {'m': verifiers.main, 's': verifiers.secondary}
          : {'m': verifiers.secondary, 's': verifiers.tertiary},
      'keys': main
          ? {'m': keyMain.toJson(), 's': keySecondary.toJson()}
          : {'m': keySecondary.toJson(), 's': keyTertiary.toJson()},
      'profile': {
        'dn': cleanDisplayName(await db.read(selfDisplayNameKey)),
        'a': avatar == null ? null : base64Encode(avatar),
      },
      'chats': [
        for (final c in chats)
          (main ? c : c.copyWith(eraseWithSecondary: decoy.contains(c.peerId))).toJson(),
      ],
    };
  }

  /// Encrypts and uploads the backup when its content changed since the last
  /// upload. Cheap when nothing changed.
  Future<void> uploadIfChanged() async {
    final userId = backend.userId;
    if (await db.read('setup.complete') != '1' || userId == null) return;
    final mainView = await _view(main: true);
    final secondaryView = await _view(main: false);
    if (mainView == null || secondaryView == null) return;
    final hash = BackupCipher.hash(jsonEncode([mainView, secondaryView]));
    if (await db.read(_lastHash) == hash) return;
    final counter = (int.tryParse(await db.read(_counter) ?? '') ?? 0) + 1;
    final stamp = {'at': DateTime.now().millisecondsSinceEpoch, 'n': counter};
    final copyMain = await BackupCipher.encrypt(
      jsonEncode({...mainView, ...stamp}),
      (await _slotKey(PasswordSlot.main))!,
      userId: userId,
    );
    final copySecondary = await BackupCipher.encrypt(
      jsonEncode({...secondaryView, ...stamp}),
      await _slotKeyOrRandom(PasswordSlot.secondary),
      userId: userId,
    );
    final copies = BackupCipher.shuffle(copyMain, copySecondary);
    await backend.putAccountBackup(copies[0], copies[1]);
    await db.write(_lastHash, hash);
    await db.write(_counter, '$counter');
  }

  Future<List<String>?> fetchRemote() => backend.getAccountBackup();

  /// Opens [copies] with [password]; null when the password opens neither.
  Future<RestoredAccount?> open(List<String> copies, String password, {required String userId}) async {
    final opened = await BackupCipher.open(copies, password, userId: userId);
    if (opened == null) return null;
    final j = jsonDecode(opened.content);
    if (j is! Map<String, dynamic> || (j['v'] != 1 && j['v'] != 2)) return null;
    final lockJson = j['lock'] as Map<String, dynamic>;
    final keys = j['keys'] as Map<String, dynamic>;
    final main = SlotKey.fromJson(keys['m']);
    final secondary = SlotKey.fromJson(keys['s']);
    if (main == null || secondary == null) return null;
    final profile = (j['profile'] as Map<String, dynamic>?) ?? const {};
    Uint8List? avatar;
    final a = profile['a'];
    if (a is String) {
      try {
        avatar = base64Decode(a);
      } on FormatException {
        avatar = null;
      }
    }
    final dn = profile['dn'];
    final at = j['at'];
    final n = j['n'];
    return RestoredAccount(
      mainVerifier: lockJson['m'] as String,
      secondaryVerifier: lockJson['s'] as String,
      mainKey: main,
      secondaryKey: secondary,
      displayName: dn is String ? dn : null,
      avatar: avatar,
      createdAtMs: at is int ? at : null,
      counter: n is int ? n : 0,
      chats: [
        for (final c in (j['chats'] as List<dynamic>? ?? const []))
          ?BackupChat.fromJson(c),
      ],
    );
  }

  Future<void> importKeys(RestoredAccount restored) async {
    await _storeSlotKey(PasswordSlot.main, restored.mainKey);
    await _storeSlotKey(PasswordSlot.secondary, restored.secondaryKey);
    await _storeSlotKey(PasswordSlot.tertiary, SlotKey.random());
    await db.write(_counter, '${restored.counter}');
  }

  /// Contacts and own profile from the backup. Peers are looked up in the
  /// directory (they may have changed username or phone); deleted accounts
  /// are skipped. Each restored contact gets a fresh session and a
  /// content-free hello on the next sync, so their next message reaches this
  /// phone instead of being encrypted for the old one.
  Future<void> restoreContent(RestoredAccount restored, DirectoryApi directory) async {
    final name = cleanDisplayName(restored.displayName);
    if (name != null) await db.write(selfDisplayNameKey, name);
    final avatar = restored.avatar;
    if (avatar != null && avatar.length <= MessageService.maxAvatarBytes) {
      await db.setAvatar(selfAvatarId, avatar, DateTime.now().millisecondsSinceEpoch);
    }
    final self = await messages.selfId();
    for (final saved in restored.chats) {
      if (saved.peerId == self) continue;
      try {
        final peer = await directory.getUser(saved.peerId);
        if (peer == null) continue;
        await messages.restoreChat(saved, peer);
        if (!saved.blocked) await messages.requestSessionRepair(saved.peerId);
      } on Object catch (e) {
        logDebug('backup: contact not restored (${e.runtimeType})');
      }
    }
    await messages.bumpProfileVersion();
  }
}
