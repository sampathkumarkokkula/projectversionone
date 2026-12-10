import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../core/clock.dart';
import '../core/log.dart';
import '../data/local/app_database.dart';
import 'models.dart';
import 'outbound.dart';
import 'payload.dart';
import 'ports.dart';

/// Deletes the conversations the user selected (Settings > Chats erased by
/// the secondary password).
///
/// * [duressWipe] runs right after an unlock with the secondary password:
///   local deletion plus an authenticated (end-to-end-encrypted) wipe command
///   to each affected peer, queued in the outbox and relayed when online. The
///   server holds it until the peer's app collects it. If no Olm session with
///   a peer exists yet (for example right after this phone got new keys), the
///   command is remembered and the sync engine sends it as soon as it has set
///   up a session.
/// * [wipeBeforePasswordReset] runs before any "forgot password" reset so a
///   reset cannot be used to get around the secondary password.
///
/// The chat entries stay, only the conversations go.
///
/// The selection screen never shows the real selection inside a session that
/// was unlocked with the secondary password: there it shows (and edits) a
/// separate decoy selection that has no effect, so the person holding the
/// phone cannot see which chats were protected.
class WipeService {
  WipeService({required this.db, required this.outbound, required this.clock});

  final AppDatabase db;
  final Outbound outbound;
  final Clock clock;

  static const _pendingPrefix = 'wipe.pending.';
  static const _decoyKey = 'wipe.decoy';

  /// How many chats the free version lets the secondary password erase. A
  /// paid tier can raise this later. Chats selected before the limit existed
  /// (or restored from a backup) stay selected until changed.
  static const int freeEraseLimit = 1;

  /// Ids of the chats shown as selected in a session unlocked with [mode].
  Future<Set<String>> selectedChats(UnlockMode mode) async {
    if (mode == UnlockMode.duress) {
      final raw = await db.read(_decoyKey);
      if (raw == null) return {};
      try {
        return {for (final v in jsonDecode(raw) as List<dynamic>) if (v is String) v};
      } on FormatException {
        return {};
      }
    }
    return {for (final c in await db.chatsErasedWithSecondary()) c.peerId};
  }

  /// Selects or clears [peerId]. Selecting beyond [freeEraseLimit] replaces
  /// the earlier selection; returns the ids that were cleared to make room.
  /// The decoy selection follows the same rule, so both look alike.
  Future<Set<String>> setSelected(String peerId, {required bool selected, required UnlockMode mode}) async {
    // Saved Messages cannot be erased by the secondary password in the free
    // version (planned for a paid plan).
    if (selected && ((await db.chatById(peerId))?.isSavedMessages ?? false)) {
      throw ArgumentError('Saved Messages cannot be selected');
    }
    final current = await selectedChats(mode);
    final replaced = <String>{};
    if (selected && !current.contains(peerId)) {
      final others = current.toList();
      while (others.length >= freeEraseLimit) {
        replaced.add(others.removeAt(0));
      }
    }
    if (mode == UnlockMode.duress) {
      current.removeAll(replaced);
      selected ? current.add(peerId) : current.remove(peerId);
      await db.write(_decoyKey, jsonEncode(current.toList()));
      return replaced;
    }
    await db.transaction(() async {
      for (final id in replaced) {
        await db.setEraseWithSecondary(id, false);
      }
      await db.setEraseWithSecondary(peerId, selected);
    });
    return replaced;
  }

  /// Full wipe (hide, relay, delete, checkpoint), used where timing does not
  /// matter (restore with an old backup format, tests).
  Future<int> duressWipe() async {
    final count = await duressHide();
    await purgeHidden();
    return count;
  }

  /// The part of a secondary-password unlock that must finish before the
  /// chat list shows: one small transaction, whatever the size of the chat
  /// (audit M8). The selected chats look empty at once (messages up to now
  /// are hidden, see [Chats.clearedAt]), their unsent envelopes are dropped
  /// and wipe commands are queued for the peers. [purgeHidden] then deletes
  /// the hidden rows in the background.
  Future<int> duressHide() => _hideSelectedChats(relayToPeers: true);

  Future<int> wipeBeforePasswordReset() async {
    final count = await _hideSelectedChats(relayToPeers: false);
    await purgeHidden();
    return count;
  }

  /// Deletes what [duressHide] hid and leaves no pages behind in the
  /// write-ahead log. Cheap when there is nothing to do; also run at start-up
  /// in case the app was closed half-way.
  Future<int> purgeHidden() async {
    final deleted = await db.purgeClearedMessages();
    if (deleted > 0 || await db.read(walCheckpointKey) != null) await checkpoint();
    return deleted;
  }

  /// KeyValues flag: deletions happened that should not linger in the WAL.
  static const walCheckpointKey = 'wal.checkpoint';

  Future<void> checkpoint() async {
    try {
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
      await db.remove(walCheckpointKey);
    } on Object {
      logDebug('wipe: checkpoint skipped');
    }
  }

  /// Every install has a decoy selection entry, so its presence says nothing
  /// about whether a secondary-password session ever ran (audit L12).
  Future<void> ensureDecoySelection() async {
    if (await db.read(_decoyKey) == null) await db.write(_decoyKey, '[]');
  }

  Future<int> _hideSelectedChats({required bool relayToPeers}) => db.transaction(() async {
        final now = clock.nowMs();
        final chats = await db.chatsErasedWithSecondary();
        for (final chat in chats) {
          await (db.delete(db.pendingDeletes)..where((p) => p.chatId.equals(chat.peerId))).go();
          // Unsent messages of this chat must not leave the device any more.
          await db.dropOutboxFor(chat.peerId, const ['message', 'delete']);
          final previous = chat.wipedBefore ?? 0;
          await (db.update(db.chats)..where((c) => c.peerId.equals(chat.peerId))).write(
                ChatsCompanion(wipedBefore: Value(max(now, previous)), clearedAt: Value(now)),
              );
          if (relayToPeers) {
            try {
              await outbound.enqueue(chat.peerId, WipePayload(before: now));
            } on NoSessionException {
              await db.write('$_pendingPrefix${chat.peerId}', '$now');
            }
          }
        }
        if (chats.isNotEmpty) await db.write(walCheckpointKey, '1');
        return chats.length;
      });

  /// Wipe commands waiting for a session: peer id -> wipe time.
  Future<Map<String, int>> pendingWipes() async {
    final rows = await db.valuesWithPrefix(_pendingPrefix);
    return {
      for (final r in rows) r.key.substring(_pendingPrefix.length): int.tryParse(r.value) ?? clock.nowMs(),
    };
  }

  Future<void> forgetPendingWipe(String peerId) => db.remove('$_pendingPrefix$peerId');

  /// Queues every remembered wipe command whose session now exists.
  Future<void> queuePendingWipes() async {
    for (final entry in (await pendingWipes()).entries) {
      try {
        await db.transaction(() async {
          await outbound.enqueue(entry.key, WipePayload(before: entry.value));
          await db.remove('$_pendingPrefix${entry.key}');
        });
      } on NoSessionException {
        // Still no session; the sync engine keeps trying.
      }
    }
  }
}
