import 'package:drift/drift.dart';

import '../../domain/models.dart';
import '../../domain/ports.dart';

part 'app_database.g.dart';

/// One row per 1-to-1 conversation. The peer's user id is the chat id.
class Chats extends Table {
  TextColumn get peerId => text()();
  TextColumn get peerUsername => text()();

  /// Pinned (trust-on-first-use) identity keys of the peer.
  TextColumn get peerIdentityKey => text()();
  TextColumn get peerSigningKey => text()();

  /// Auto-delete timer in seconds; null = off.
  IntColumn get timerSeconds => integer().nullable()();
  IntColumn get timerChangedAt => integer().withDefault(const Constant(0))();

  /// Messages sent at or before this time are dropped if they arrive late
  /// (set by a wipe).
  IntColumn get wipedBefore => integer().nullable()();

  IntColumn get createdAt => integer()();
  IntColumn get lastActivityAt => integer()();

  // ---- schema v2 ----

  /// Blocked by this user (also enforced on the server).
  BoolColumn get blocked => boolean().withDefault(const Constant(false))();

  /// False for a chat someone else started ("message request") until this
  /// user accepts or replies. No receipts and no profile picture go to a
  /// request.
  BoolColumn get accepted => boolean().withDefault(const Constant(true))();

  /// Own profile version last sent to this peer.
  IntColumn get profileSentVersion => integer().withDefault(const Constant(0))();

  /// The peer announced a profile change; re-read their username.
  BoolColumn get refreshProfile => boolean().withDefault(const Constant(false))();

  /// Last time the peer's username was checked against the directory.
  IntColumn get directoryCheckedAt => integer().withDefault(const Constant(0))();

  // ---- schema v3 ----

  /// Name the peer chose to show (from their encrypted profile); null = use
  /// the username.
  TextColumn get peerDisplayName => text().nullable()();

  // ---- schema v4 ----

  /// Chosen by the user (Settings > Chats erased by the secondary password):
  /// unlocking with the secondary password deletes this conversation here and
  /// on the peer's phone.
  BoolColumn get eraseWithSecondary => boolean().withDefault(const Constant(false))();

  // ---- schema v5 ----

  /// Messages that arrived at or before this local time are hidden at once
  /// and then deleted in the background (secondary-password wipe), so the
  /// unlock takes the same time however large the chat is.
  IntColumn get clearedAt => integer().nullable()();

  /// Set when the peer's keys changed. Nothing is sent to them until the
  /// user has seen the change and tapped "OK" (a server swapping keys cannot
  /// silently receive the next messages).
  IntColumn get keyChangedAt => integer().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {peerId};
}

class Messages extends Table {
  TextColumn get id => text()();
  TextColumn get chatId => text().references(Chats, #peerId, onDelete: KeyAction.cascade)();
  BoolColumn get fromMe => boolean()();

  /// [MessageKind] name.
  TextColumn get kind => text()();
  TextColumn get body => text()();

  /// Sender's clock.
  IntColumn get sentAt => integer()();

  /// This device's clock when the row was created (display order).
  IntColumn get localAt => integer()();

  /// When the auto-delete sweep removes the message; null = never.
  IntColumn get expiresAt => integer().nullable()();

  /// [MessageStatus] name.
  TextColumn get status => text()();

  /// Id of the message this one replies to (schema v2).
  TextColumn get replyTo => text().nullable()();

  // ---- schema v6 ----

  /// Sender's clock at the last edit; null = never edited.
  IntColumn get editedAt => integer().nullable()();

  /// A photo the recipient can open once.
  BoolColumn get viewOnce => boolean().withDefault(const Constant(false))();

  /// When a view-once photo was opened (its picture is gone from then on).
  IntColumn get openedAt => integer().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Content of a photo, voice or file message. Deleted together with its
/// message.
@DataClassName('MediaItem')
class Media extends Table {
  TextColumn get messageId => text().references(Messages, #id, onDelete: KeyAction.cascade)();
  BlobColumn get bytes => blob()();
  IntColumn get width => integer()();
  IntColumn get height => integer()();

  // ---- schema v6 ----

  /// File name and MIME type (files), voice length (voice), byte count.
  TextColumn get name => text().nullable()();
  TextColumn get mime => text().nullable()();
  IntColumn get durationMs => integer().nullable()();
  IntColumn get size => integer().withDefault(const Constant(0))();

  @override
  Set<Column<Object>> get primaryKey => {messageId};
}

/// Parts of an incoming photo, voice message or file until all of them have
/// arrived.
class MediaParts extends Table {
  TextColumn get messageId => text()();
  IntColumn get part => integer()();
  TextColumn get chatId => text()();
  IntColumn get total => integer()();
  BlobColumn get data => blob()();
  IntColumn get sentAt => integer()();
  IntColumn get ttlSeconds => integer().nullable()();
  IntColumn get width => integer()();
  IntColumn get height => integer()();
  TextColumn get sha256 => text()();
  TextColumn get replyTo => text().nullable()();
  IntColumn get createdAt => integer()();

  // ---- schema v6 ----

  /// MediaType name.
  TextColumn get mediaType => text().withDefault(const Constant('image'))();
  TextColumn get name => text().nullable()();
  TextColumn get mime => text().nullable()();
  IntColumn get durationMs => integer().nullable()();
  BoolColumn get viewOnce => boolean().withDefault(const Constant(false))();

  @override
  Set<Column<Object>> get primaryKey => {messageId, part};
}

/// Emoji reactions: at most one per person and message (schema v6).
class Reactions extends Table {
  TextColumn get messageId => text().references(Messages, #id, onDelete: KeyAction.cascade)();
  BoolColumn get fromMe => boolean()();
  TextColumn get emoji => text()();
  IntColumn get at => integer()();

  @override
  Set<Column<Object>> get primaryKey => {messageId, fromMe};
}

/// Everything about a media message except its bytes (for list rendering).
class MediaInfo {
  const MediaInfo({
    required this.width,
    required this.height,
    required this.size,
    this.name,
    this.mime,
    this.durationMs,
  });

  final int width;
  final int height;
  final int size;
  final String? name;
  final String? mime;
  final int? durationMs;
}

/// Profile pictures: own one under [selfAvatarId], peers' ones under their id.
class Avatars extends Table {
  TextColumn get ownerId => text()();
  BlobColumn get bytes => blob()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => {ownerId};
}

const String selfAvatarId = 'self';

/// KeyValues key of this user's own display name.
const String selfDisplayNameKey = 'self.displayName';

/// Display names: 1-40 characters. Control and invisible format characters
/// (direction overrides, zero-width marks, ...) are removed, stacks of
/// combining marks are cut to two, and names that imitate the notes chat or
/// the app itself are refused (audit L4).
String? cleanDisplayName(String? value) {
  if (value == null) return null;
  final cleaned = value
      .replaceAll(RegExp(r'[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\u115F\u1160\u3164\uFFA0]', unicode: true), ' ')
      .replaceAllMapped(RegExp(r'(\p{M}{2})\p{M}+', unicode: true), (m) => m.group(1)!)
      .trim();
  final collapsed = cleaned.replaceAll(RegExp(r'\s+', unicode: true), ' ');
  if (collapsed.isEmpty) return null;
  final runes = collapsed.runes.toList();
  final short = runes.length > 40 ? String.fromCharCodes(runes.take(40)).trim() : collapsed;
  final plain = short.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
  if (plain.contains('savedmessages') || plain == 'you' || short.contains('(You)') || plain.startsWith('bvm')) {
    return null;
  }
  return short.isEmpty ? null : short;
}

/// KeyValues key of this user's own user id.
const String selfIdKey = 'self.id';

/// Stored as the "identity key" of the Saved Messages chat. Real identity
/// keys are base64 Curve25519 keys, so this can never collide with one.
const String savedMessagesMarker = 'bvm:saved-messages';

/// Title of the personal notes chat.
const String savedMessagesTitle = 'Saved Messages (You)';

extension ChatNames on Chat {
  /// The personal notes chat (id = own user id). Its messages never leave
  /// this phone: nothing is encrypted for, sent to or received from it.
  bool get isSavedMessages => peerIdentityKey == savedMessagesMarker;

  /// What the app shows for this contact: their display name, else username.
  /// A message request shows the username only: a self-chosen name from a
  /// stranger could imitate a friend.
  String get name {
    if (isSavedMessages) return savedMessagesTitle;
    if (!accepted) return peerUsername;
    return peerDisplayName ?? peerUsername;
  }

  /// The peer's keys changed and the user has not confirmed it yet.
  bool get keyChangePending => keyChangedAt != null;

  /// Whose picture the chat shows (own picture for Saved Messages).
  String get avatarOwnerId => isSavedMessages ? selfAvatarId : peerId;
}

/// Pickled (encrypted with the Olm pickle key) Olm sessions.
class OlmSessions extends Table {
  TextColumn get sessionId => text()();
  TextColumn get peerId => text()();
  TextColumn get pickle => text()();
  IntColumn get lastUsedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => {sessionId};
}

/// Encrypted envelopes waiting to be handed to the relay (offline queue).
@DataClassName('OutboxEntry')
class Outbox extends Table {
  /// Also the relay row id, which makes retries idempotent.
  TextColumn get id => text()();
  TextColumn get recipientId => text()();
  TextColumn get type => text()();
  TextColumn get envelope => text()();
  IntColumn get expiresAt => integer().nullable()();
  TextColumn get messageId => text().nullable()();
  BoolColumn get push => boolean()();
  IntColumn get createdAt => integer()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Ids of expired messages this device sent, waiting to be relayed as a
/// delete command to the peer (the background sweep cannot encrypt).
class PendingDeletes extends Table {
  TextColumn get messageId => text()();
  TextColumn get chatId => text()();

  @override
  Set<Column<Object>> get primaryKey => {messageId};
}

/// Relay ids already handled, so a lost acknowledgement never replays.
class ProcessedEnvelopes extends Table {
  TextColumn get id => text()();
  IntColumn get processedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Settings, password verifiers, the pickled Olm account, own profile.
class KeyValues extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

/// A chat with its newest message, for the chat list.
class ChatSummary {
  const ChatSummary(this.chat, this.lastMessage);

  final Chat chat;
  final Message? lastMessage;
}

/// A search hit: the message and the chat it belongs to.
class SearchHit {
  const SearchHit(this.message, this.chat);

  final Message message;
  final Chat chat;
}

@DriftDatabase(
  tables: [
    Chats,
    Messages,
    Media,
    MediaParts,
    Avatars,
    OlmSessions,
    Outbox,
    PendingDeletes,
    ProcessedEnvelopes,
    KeyValues,
    Reactions,
  ],
)
class AppDatabase extends _$AppDatabase implements LocalSettings {
  AppDatabase(super.executor);

  @override
  int get schemaVersion => 6;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) => m.createAll(),
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await m.addColumn(chats, chats.blocked);
            await m.addColumn(chats, chats.accepted);
            await m.addColumn(chats, chats.profileSentVersion);
            await m.addColumn(chats, chats.refreshProfile);
            await m.addColumn(chats, chats.directoryCheckedAt);
            await m.addColumn(messages, messages.replyTo);
            await m.createTable(media);
            await m.createTable(mediaParts);
            await m.createTable(avatars);
          }
          if (from < 3) {
            await m.addColumn(chats, chats.peerDisplayName);
          }
          if (from < 4) {
            await m.addColumn(chats, chats.eraseWithSecondary);
            // Before v4 the secondary password erased every timer chat; keep
            // exactly those selected so an update removes no protection.
            await customStatement('UPDATE chats SET erase_with_secondary = 1 WHERE timer_seconds IS NOT NULL');
          }
          if (from < 5) {
            await m.addColumn(chats, chats.clearedAt);
            await m.addColumn(chats, chats.keyChangedAt);
          }
          if (from < 6) {
            await m.addColumn(messages, messages.editedAt);
            await m.addColumn(messages, messages.viewOnce);
            await m.addColumn(messages, messages.openedAt);
            await m.addColumn(media, media.name);
            await m.addColumn(media, media.mime);
            await m.addColumn(media, media.durationMs);
            await m.addColumn(media, media.size);
            await m.addColumn(mediaParts, mediaParts.mediaType);
            await m.addColumn(mediaParts, mediaParts.name);
            await m.addColumn(mediaParts, mediaParts.mime);
            await m.addColumn(mediaParts, mediaParts.durationMs);
            await m.addColumn(mediaParts, mediaParts.viewOnce);
            await m.createTable(reactions);
          }
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  // ---------------------------------------------------------------------------
  // Key/value settings
  // ---------------------------------------------------------------------------

  @override
  Future<String?> read(String key) async {
    final row = await (select(keyValues)..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  @override
  Future<void> write(String key, String value) =>
      into(keyValues).insertOnConflictUpdate(KeyValuesCompanion.insert(key: key, value: value));

  @override
  Future<void> remove(String key) => (delete(keyValues)..where((t) => t.key.equals(key))).go();

  Future<List<KeyValue>> valuesWithPrefix(String prefix) =>
      (select(keyValues)..where((t) => t.key.like('$prefix%'))).get();

  // ---------------------------------------------------------------------------
  // Chats
  // ---------------------------------------------------------------------------

  Future<Chat?> chatById(String peerId) =>
      (select(chats)..where((t) => t.peerId.equals(peerId))).getSingleOrNull();

  Stream<Chat?> watchChat(String peerId) =>
      (select(chats)..where((t) => t.peerId.equals(peerId))).watchSingleOrNull();

  /// Chats the user selected to be erased by the secondary password.
  Future<List<Chat>> chatsErasedWithSecondary() =>
      (select(chats)..where((t) => t.eraseWithSecondary.equals(true))).get();

  Future<void> setEraseWithSecondary(String peerId, bool erase) =>
      (update(chats)..where((t) => t.peerId.equals(peerId))).write(ChatsCompanion(eraseWithSecondary: Value(erase)));

  Future<int> countTimerChats({String? excluding}) async {
    final query = selectOnly(chats)..addColumns([chats.peerId.count()]);
    query.where(chats.timerSeconds.isNotNull());
    if (excluding != null) query.where(chats.peerId.equals(excluding).not());
    final row = await query.getSingle();
    return row.read(chats.peerId.count()) ?? 0;
  }

  Future<void> touchChat(String peerId, int at) =>
      (update(chats)..where((t) => t.peerId.equals(peerId))).write(ChatsCompanion(lastActivityAt: Value(at)));

  /// Chats ordered by recent activity, each with its newest message. The join
  /// makes the stream re-emit when either table changes.
  Stream<List<ChatSummary>> watchChatSummaries() {
    final inner = alias(messages, 'newest');
    final newestId = subqueryExpression<String>(
      selectOnly(inner)
        ..addColumns([inner.id])
        ..where(inner.chatId.equalsExp(chats.peerId) &
            (chats.clearedAt.isNull() | inner.localAt.isBiggerThan(chats.clearedAt)))
        ..orderBy([OrderingTerm.desc(inner.localAt)])
        ..limit(1),
    );
    final query = select(chats).join([leftOuterJoin(messages, messages.id.equalsExp(newestId))])
      // Saved Messages stays on top, then by recent activity.
      ..orderBy([
        OrderingTerm.desc(chats.peerIdentityKey.equals(savedMessagesMarker)),
        OrderingTerm.desc(chats.lastActivityAt),
      ]);
    return query.watch().map(
          (rows) => [
            for (final row in rows) ChatSummary(row.readTable(chats), row.readTableOrNull(messages)),
          ],
        );
  }

  // ---------------------------------------------------------------------------
  // Messages
  // ---------------------------------------------------------------------------

  /// Newest first. Messages past their expiry are hidden even before the
  /// sweep physically deletes them.
  Stream<List<Message>> watchMessages(String chatId, {required int Function() now}) {
    final query = select(messages).join([innerJoin(chats, chats.peerId.equalsExp(messages.chatId))])
      ..where(messages.chatId.equals(chatId) &
          (chats.clearedAt.isNull() | messages.localAt.isBiggerThan(chats.clearedAt)))
      ..orderBy([OrderingTerm.desc(messages.localAt), OrderingTerm.desc(messages.sentAt)]);
    return query.watch().map((rows) {
      final t = now();
      return [
        for (final row in rows)
          if (row.readTable(messages) case final m when m.expiresAt == null || m.expiresAt! > t) m,
      ];
    });
  }

  /// Deletes what a secondary-password wipe hid (see [Chats.clearedAt]).
  /// Returns the number of messages deleted.
  Future<int> purgeClearedMessages() => transaction(() async {
        var deleted = 0;
        for (final chat in await (select(chats)..where((c) => c.clearedAt.isNotNull())).get()) {
          final cutoff = chat.clearedAt!;
          deleted += await (delete(messages)
                ..where((m) => m.chatId.equals(chat.peerId) & m.localAt.isSmallerOrEqualValue(cutoff)))
              .go();
          await (delete(mediaParts)
                ..where((p) => p.chatId.equals(chat.peerId) & p.createdAt.isSmallerOrEqualValue(cutoff)))
              .go();
        }
        return deleted;
      });

  Future<void> deleteMessagesByIds(Iterable<String> ids) async {
    final list = ids.toList();
    for (var i = 0; i < list.length; i += 500) {
      final chunk = list.sublist(i, i + 500 > list.length ? list.length : i + 500);
      await (delete(messages)..where((m) => m.id.isIn(chunk))).go();
    }
  }

  Future<void> deleteAllMessagesOf(String chatId) =>
      (delete(messages)..where((m) => m.chatId.equals(chatId))).go();

  /// Emits the value of a key/value setting whenever it changes.
  Stream<String?> watchValue(String key) =>
      (select(keyValues)..where((t) => t.key.equals(key))).watchSingleOrNull().map((row) => row?.value);

  Future<void> setStatus(String messageId, MessageStatus status) =>
      (update(messages)..where((m) => m.id.equals(messageId))).write(MessagesCompanion(status: Value(status.name)));

  Future<Message?> messageById(String id) =>
      (select(messages)..where((m) => m.id.equals(id))).getSingleOrNull();

  /// Text messages (and file names) containing [query] (case-insensitive for
  /// ASCII), newest first, optionally within one chat. Expired messages are
  /// excluded.
  Future<List<SearchHit>> searchMessages(String query, {String? chatId, required int now, int limit = 100}) {
    final escaped = query.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');
    final q = select(messages).join([innerJoin(chats, chats.peerId.equalsExp(messages.chatId))])
      ..where(messages.kind.isIn([MessageKind.text.name, MessageKind.file.name]) &
          messages.body.like('%$escaped%', escapeChar: r'\') &
          (messages.expiresAt.isNull() | messages.expiresAt.isBiggerThanValue(now)) &
          (chats.clearedAt.isNull() | messages.localAt.isBiggerThan(chats.clearedAt)))
      ..orderBy([OrderingTerm.desc(messages.localAt)])
      ..limit(limit);
    if (chatId != null) q.where(messages.chatId.equals(chatId));
    return q.get().then((rows) => [
          for (final row in rows) SearchHit(row.readTable(messages), row.readTable(chats)),
        ]);
  }

  // ---------------------------------------------------------------------------
  // Photos and profile pictures
  // ---------------------------------------------------------------------------

  Future<MediaItem?> mediaOf(String messageId) =>
      (select(media)..where((m) => m.messageId.equals(messageId))).getSingleOrNull();

  /// Size, name and length of a media message without loading its bytes.
  Future<MediaInfo?> mediaInfoOf(String messageId) async {
    final query = selectOnly(media)
      ..addColumns([media.width, media.height, media.size, media.name, media.mime, media.durationMs])
      ..where(media.messageId.equals(messageId));
    final row = await query.getSingleOrNull();
    if (row == null) return null;
    return MediaInfo(
      width: row.read(media.width) ?? 0,
      height: row.read(media.height) ?? 0,
      size: row.read(media.size) ?? 0,
      name: row.read(media.name),
      mime: row.read(media.mime),
      durationMs: row.read(media.durationMs),
    );
  }

  // ---------------------------------------------------------------------------
  // Reactions
  // ---------------------------------------------------------------------------

  /// Reactions in one chat, by message id.
  Stream<Map<String, List<Reaction>>> watchReactions(String chatId) {
    final query = select(reactions).join([innerJoin(messages, messages.id.equalsExp(reactions.messageId))])
      ..where(messages.chatId.equals(chatId))
      ..orderBy([OrderingTerm.asc(reactions.at)]);
    return query.watch().map((rows) {
      final out = <String, List<Reaction>>{};
      for (final row in rows) {
        final r = row.readTable(reactions);
        out.putIfAbsent(r.messageId, () => []).add(r);
      }
      return out;
    });
  }

  Future<void> setReaction(String messageId, {required bool fromMe, required String? emoji, required int at}) {
    if (emoji == null) {
      return (delete(reactions)..where((r) => r.messageId.equals(messageId) & r.fromMe.equals(fromMe))).go();
    }
    return into(reactions).insertOnConflictUpdate(
      ReactionsCompanion.insert(messageId: messageId, fromMe: fromMe, emoji: emoji, at: at),
    );
  }

  Future<Reaction?> reactionOf(String messageId, {required bool fromMe}) =>
      (select(reactions)..where((r) => r.messageId.equals(messageId) & r.fromMe.equals(fromMe))).getSingleOrNull();

  Stream<Uint8List?> watchAvatar(String ownerId) => (select(avatars)..where((a) => a.ownerId.equals(ownerId)))
      .watchSingleOrNull()
      .map((row) => row?.bytes);

  Future<Uint8List?> avatarOf(String ownerId) async =>
      (await (select(avatars)..where((a) => a.ownerId.equals(ownerId))).getSingleOrNull())?.bytes;

  Future<void> setAvatar(String ownerId, Uint8List bytes, int at) => into(avatars).insertOnConflictUpdate(
        AvatarsCompanion.insert(ownerId: ownerId, bytes: bytes, updatedAt: at),
      );

  Future<void> removeAvatar(String ownerId) => (delete(avatars)..where((a) => a.ownerId.equals(ownerId))).go();

  Future<void> deletePartsOfChat(String chatId) =>
      (delete(mediaParts)..where((p) => p.chatId.equals(chatId))).go();

  // ---------------------------------------------------------------------------
  // Outbox
  // ---------------------------------------------------------------------------

  Future<List<OutboxEntry>> outboxInOrder({int limit = 200}) => (select(outbox)
        ..orderBy([
          (o) => OrderingTerm.asc(o.createdAt),
          (_) => OrderingTerm.asc(const CustomExpression<int>('rowid')),
        ])
        ..limit(limit))
      .get();

  Future<bool> hasOutboxFor(String messageId) async =>
      (await (select(outbox)
                ..where((o) => o.messageId.equals(messageId))
                ..limit(1))
              .get())
          .isNotEmpty;

  Future<void> removeOutbox(String id) => (delete(outbox)..where((o) => o.id.equals(id))).go();

  /// Drops queued envelopes of the given relay types for one peer.
  Future<void> dropOutboxFor(String peerId, List<String> types) =>
      (delete(outbox)..where((o) => o.recipientId.equals(peerId) & o.type.isIn(types))).go();

  // ---------------------------------------------------------------------------
  // Processed envelope ids
  // ---------------------------------------------------------------------------

  Future<bool> wasProcessed(String relayId) async =>
      (await (select(processedEnvelopes)..where((p) => p.id.equals(relayId))).getSingleOrNull()) != null;

  Future<void> markProcessed(String relayId, int at) => into(processedEnvelopes).insert(
        ProcessedEnvelopesCompanion.insert(id: relayId, processedAt: at),
        mode: InsertMode.insertOrIgnore,
      );

  Future<void> pruneProcessed(int olderThan) =>
      (delete(processedEnvelopes)..where((p) => p.processedAt.isSmallerThanValue(olderThan))).go();
}
