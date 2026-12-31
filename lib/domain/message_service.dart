import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:hashlib/hashlib.dart' show sha256;

import '../core/clock.dart';
import '../core/ids.dart';
import '../data/local/app_database.dart';
import '../data/media/jpeg_info.dart';
import 'models.dart';
import 'outbound.dart';
import 'payload.dart';
import 'ports.dart';
import 'timer_policy.dart';
import 'typing_tracker.dart';

/// Result of handling one incoming envelope.
class IncomingOutcome {
  const IncomingOutcome._(this.chatId, this.deliveredMessageId);

  const IncomingOutcome.skipped() : this._(null, null);

  const IncomingOutcome.delivered(String chatId, String messageId) : this._(chatId, messageId);

  final String? chatId;

  /// Set for a newly stored chat message (a delivery receipt is due).
  final String? deliveredMessageId;
}

/// Sending into a blocked chat.
class ChatBlockedException implements Exception {
  const ChatBlockedException();
}

/// Sending into a chat whose keys changed before the user confirmed it.
class KeyChangeUnconfirmedException implements Exception {
  const KeyChangeUnconfirmedException();
}

/// The message is older than [MessageService.editWindow].
class EditWindowClosedException implements Exception {
  const EditWindowClosedException();
}

/// True for a short emoji (sequence) usable as a reaction.
bool isReactionEmoji(String value) {
  if (value.isEmpty || value.length > 32 || value.trim() != value) return false;
  if (RegExp(r'[\x00-\x7F]').hasMatch(value)) return false;
  return RegExp(r'^(?:\p{Extended_Pictographic}|\p{Emoji_Component}|\u200D|\uFE0F)+$', unicode: true)
          .hasMatch(value) &&
      RegExp(r'\p{Extended_Pictographic}', unicode: true).hasMatch(value);
}

/// A file name that is safe to show and to save under: no folders, no
/// control or direction-changing characters, at most 120 characters (the
/// extension is kept). Never empty.
String cleanFileName(String? value) {
  var name = (value ?? '').split(RegExp(r'[/\\]')).last;
  name = name
      .replaceAll(RegExp(r'[\p{Cc}\p{Cf}\p{Zl}\p{Zp}<>:"|?*]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+', unicode: true), ' ')
      .trim();
  while (name.startsWith('.')) {
    name = name.substring(1).trimLeft();
  }
  if (name.isEmpty) return 'file';
  final runes = name.runes.toList();
  if (runes.length <= 120) return name;
  final dot = name.lastIndexOf('.');
  final ext = dot > 0 && name.length - dot <= 10 ? name.substring(dot) : '';
  final stem = String.fromCharCodes(runes.take(120 - ext.runes.length)).trim();
  return '$stem$ext';
}

/// A plausible MIME type, lower case, or null.
String? cleanMime(String? value) {
  final v = value?.trim().toLowerCase();
  if (v == null || v.length > 100) return null;
  return RegExp(r'^[a-z0-9][a-z0-9!#$&^_.+-]*/[a-z0-9][a-z0-9!#$&^_.+-]*$').hasMatch(v) ? v : null;
}

/// Shown when a contact's encryption keys change. Usually they reinstalled
/// BVM or moved to a new phone; it can also mean someone is trying to read
/// along, so nothing is sent until the user confirms.
String securityCodeNotice(String name) =>
    '$name\'s security code changed. This happens when they reinstall BVM or move to a new '
    'phone. If you did not expect it, compare the safety number in Chat info with them in '
    'person or on a call before you continue. Nothing is sent until you tap OK.';

/// One contact from the account backup.
class BackupChat {
  const BackupChat({
    required this.peerId,
    required this.username,
    this.displayName,
    this.timerSeconds,
    this.timerChangedAt = 0,
    this.blocked = false,
    this.eraseWithSecondary = false,
    this.signingKey,
  });

  final String peerId;
  final String username;
  final String? displayName;
  final int? timerSeconds;
  final int timerChangedAt;
  final bool blocked;
  final bool eraseWithSecondary;

  /// The peer's pinned Ed25519 key, compared with the directory on restore.
  final String? signingKey;

  BackupChat copyWith({bool? eraseWithSecondary}) => BackupChat(
        peerId: peerId,
        username: username,
        displayName: displayName,
        timerSeconds: timerSeconds,
        timerChangedAt: timerChangedAt,
        blocked: blocked,
        eraseWithSecondary: eraseWithSecondary ?? this.eraseWithSecondary,
        signingKey: signingKey,
      );

  Map<String, Object?> toJson() => {
        'id': peerId,
        'u': username,
        'n': displayName,
        't': timerSeconds,
        'tc': timerChangedAt,
        'b': blocked,
        'p': eraseWithSecondary,
        'k': signingKey,
      };

  static BackupChat? fromJson(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final id = value['id'];
    final u = value['u'];
    if (id is! String || u is! String) return null;
    final t = value['t'];
    final tc = value['tc'];
    final n = value['n'];
    final k = value['k'];
    return BackupChat(
      signingKey: k is String ? k : null,
      peerId: id,
      username: u,
      displayName: n is String ? n : null,
      timerSeconds: t is int ? t : null,
      timerChangedAt: tc is int ? tc : 0,
      blocked: value['b'] == true,
      // Backups from before the selection: timer chats were the protected ones.
      eraseWithSecondary: value.containsKey('p') ? value['p'] == true : t is int,
    );
  }
}

/// 1-to-1 chat logic on top of the encrypted local database: text, photo,
/// voice, file and location messages, replies, edits, reactions, view-once
/// photos, typing signals, receipts, deletions, auto-delete timers, wipes,
/// message requests, blocking and profile sharing.
class MessageService {
  MessageService({
    required this.db,
    required this.crypto,
    required this.outbound,
    required this.clock,
    required this.ids,
    TypingTracker? typing,
  }) : typing = typing ?? TypingTracker();

  final AppDatabase db;
  final E2eCrypto crypto;
  final Outbound outbound;
  final Clock clock;
  final IdGenerator ids;

  /// Who is typing (memory only).
  final TypingTracker typing;

  static const int maxBodyLength = 4000;

  /// Largest photo accepted for sending (the picker output is ~100-300 KB).
  static int get maxImageBytes => MediaType.image.maxBytes;

  /// Longest voice message.
  static const Duration maxVoiceDuration = Duration(minutes: 5);

  /// Own text messages can be changed this long after sending (notes in
  /// Saved Messages at any time).
  static const Duration editWindow = Duration(minutes: 15);

  /// A view-once photo that was never opened is deleted after this long.
  static const Duration viewOnceKeptFor = Duration(days: 14);

  /// KeyValues key: '0' = do not send (and do not show) typing signals.
  static const String typingSettingKey = 'privacy.typing';

  /// Largest profile picture accepted from a peer.
  static const int maxAvatarBytes = 48 * 1024;

  /// Media parts never stay on the server longer than this, even without a
  /// timer (text envelopes: 30 days).
  static const Duration imageServerTtl = Duration(days: 7);

  /// A typing signal that is not delivered by then is useless.
  static const Duration _typingTtl = Duration(seconds: 20);

  /// Typing signals sent since the peer's phone last sent anything. Each one
  /// advances the encryption ratchet; signals to a phone that stays offline
  /// expire unread, so their number is kept far below the ratchet's limit
  /// on skipped messages.
  static const int _maxTypingUnheard = 30;
  static String _typingUnheardKey(String peerId) => 'typing.unheard.$peerId';

  static const Duration _directoryCheckInterval = Duration(hours: 24);

  /// Clock difference between two phones tolerated when applying a wipe.
  static const Duration _wipeClockMargin = Duration(minutes: 5);

  /// Same key as WipeService.walCheckpointKey: deletions to flush from the WAL.
  static const String walCheckpointFlag = 'wal.checkpoint';
  static const int _idsPerEnvelope = 200;
  static const Duration _repairInterval = Duration(minutes: 10);
  static const String _profileVersionKey = 'profile.version';

  // ---------------------------------------------------------------------------
  // Chats
  // ---------------------------------------------------------------------------

  /// Creates the local chat entry for [peer] (pinning their identity keys).
  /// Chats this user starts are accepted; an existing message request is
  /// accepted by starting a chat with that person.
  Future<Chat> ensureChat(PeerKeys peer) => db.transaction(() async {
        if (peer.userId == await selfId()) throw StateError('a directory answer named this account');
        final existing = await db.chatById(peer.userId);
        if (existing != null) {
          if (!existing.accepted) await acceptChat(peer.userId);
          return (await db.chatById(peer.userId))!;
        }
        final now = clock.nowMs();
        await db.into(db.chats).insert(
              ChatsCompanion.insert(
                peerId: peer.userId,
                peerUsername: peer.username,
                peerIdentityKey: peer.identityKey,
                peerSigningKey: peer.signingKey,
                createdAt: now,
                lastActivityAt: now,
                directoryCheckedAt: Value(now),
              ),
            );
        return (await db.chatById(peer.userId))!;
      });

  String? _selfIdCache;

  /// This account's user id (null before registration).
  Future<String?> selfId() async => _selfIdCache ??= await db.read(selfIdKey);

  /// Creates the personal notes chat ("Saved Messages (You)", id = own user
  /// id) if it is missing, and keeps its username current. Its messages stay
  /// on this phone: no session, no relay, no backup of the content. A row
  /// with the own id that is not marked as notes (it could only come from a
  /// tampered directory answer) is turned back into the notes chat.
  Future<void> ensureSavedMessages({required String selfId, required String username}) =>
      db.transaction(() async {
        final existing = await db.chatById(selfId);
        if (existing != null) {
          if (!existing.isSavedMessages || existing.peerUsername != username) {
            await _updateChat(
              selfId,
              ChatsCompanion(
                peerUsername: Value(username),
                peerIdentityKey: const Value(savedMessagesMarker),
                peerSigningKey: const Value(savedMessagesMarker),
                peerDisplayName: const Value(null),
                accepted: const Value(true),
                blocked: const Value(false),
                timerSeconds: const Value(null),
                keyChangedAt: const Value(null),
                eraseWithSecondary: const Value(false),
              ),
            );
            await (db.delete(db.olmSessions)..where((s) => s.peerId.equals(selfId))).go();
            await (db.delete(db.outbox)..where((o) => o.recipientId.equals(selfId))).go();
          }
          return;
        }
        final now = clock.nowMs();
        await db.into(db.chats).insert(
              ChatsCompanion.insert(
                peerId: selfId,
                peerUsername: username,
                peerIdentityKey: savedMessagesMarker,
                peerSigningKey: savedMessagesMarker,
                createdAt: now,
                lastActivityAt: now,
                accepted: const Value(true),
                directoryCheckedAt: Value(now),
              ),
            );
      });

  Future<Chat> _requireChat(String chatId) async {
    final chat = await db.chatById(chatId);
    if (chat == null) throw StateError('unknown chat');
    return chat;
  }

  Future<void> _updateChat(String chatId, ChatsCompanion values) =>
      (db.update(db.chats)..where((c) => c.peerId.equals(chatId))).write(values);

  Future<void> _notice(String chatId, String text, int now) => db.into(db.messages).insert(
        MessagesCompanion.insert(
          id: ids.newId(),
          chatId: chatId,
          fromMe: false,
          kind: MessageKind.system.name,
          body: text,
          sentAt: now,
          localAt: now,
          status: MessageStatus.received.name,
        ),
      );

  /// A local, grey notice line in a chat (nothing is sent).
  Future<void> addNotice(String chatId, String text) async {
    if (await db.chatById(chatId) == null) return;
    await _notice(chatId, text, clock.nowMs());
  }

  /// The user saw the key-change notice and continues: sending resumes.
  Future<void> confirmKeyChange(String chatId) =>
      _updateChat(chatId, const ChatsCompanion(keyChangedAt: Value(null)));

  /// Accepts a message request: receipts and the profile picture flow from now on.
  Future<void> acceptChat(String chatId) => _updateChat(chatId, const ChatsCompanion(accepted: Value(true)));

  /// Local half of blocking (the server half is in ChatActions).
  Future<void> setBlocked(String chatId, bool blocked) => db.transaction(() async {
        final chat = await db.chatById(chatId);
        if (chat == null || chat.blocked == blocked) return;
        await _updateChat(chatId, ChatsCompanion(blocked: Value(blocked), accepted: Value(blocked ? chat.accepted : true)));
        if (blocked) {
          // Nothing more leaves this phone for them.
          await db.dropOutboxFor(chatId, const ['message', 'receipt', 'timer_change']);
        }
        await _notice(chatId, blocked ? 'You blocked ${chat.name}.' : 'You unblocked ${chat.name}.', clock.nowMs());
      });

  /// Deletes the chat and everything in it from this phone only. The Olm
  /// session stays, so if the person writes again a new request appears.
  Future<void> deleteChat(String chatId) => db.transaction(() async {
        await db.deletePartsOfChat(chatId);
        await db.dropOutboxFor(chatId, const ['message', 'receipt', 'timer_change']);
        await (db.delete(db.pendingDeletes)..where((p) => p.chatId.equals(chatId))).go();
        await db.removeAvatar(chatId);
        await (db.delete(db.chats)..where((c) => c.peerId.equals(chatId))).go();
      });

  // ---------------------------------------------------------------------------
  // Sending
  // ---------------------------------------------------------------------------

  Future<Chat> _sendableChat(String chatId) async {
    final chat = await _requireChat(chatId);
    if (chat.blocked) throw const ChatBlockedException();
    if (chat.keyChangePending) throw const KeyChangeUnconfirmedException();
    // Replying to a message request accepts it.
    if (!chat.accepted) await acceptChat(chatId);
    return chat;
  }

  /// Stores the message locally and queues it, encrypted, for the relay.
  ///
  /// The countdown of an auto-delete timer starts now, and only the timer
  /// that is active at this moment applies to this message.
  Future<String> sendText(String chatId, String text, {String? replyTo}) {
    final body = text.trim();
    if (body.isEmpty) throw ArgumentError('empty message');
    if (body.length > maxBodyLength) throw ArgumentError('message too long');
    return db.transaction(() async {
      final chat = await _sendableChat(chatId);
      final now = clock.nowMs();
      final id = ids.newId();
      final ttl = chat.timerSeconds;
      final expiresAt = ttl == null ? null : now + ttl * 1000;
      await db.into(db.messages).insert(
            MessagesCompanion.insert(
              id: id,
              chatId: chatId,
              fromMe: true,
              kind: MessageKind.text.name,
              body: body,
              sentAt: now,
              localAt: now,
              expiresAt: Value(expiresAt),
              // A note in Saved Messages is done once it is stored.
              status: (chat.isSavedMessages ? MessageStatus.sent : MessageStatus.pending).name,
              replyTo: Value(replyTo),
            ),
          );
      await outbound.enqueue(
        chatId,
        TextPayload(id: id, body: body, sentAt: now, ttlSeconds: ttl, replyTo: replyTo),
        messageId: id,
        // An undelivered timed message never outlives its timer on the server.
        expiresAtMs: expiresAt,
      );
      await db.touchChat(chatId, now);
      return id;
    });
  }

  /// Sends a photo (a JPEG already shrunk and stripped of metadata by the
  /// image processor). A [viewOnce] photo is not kept on this phone at all,
  /// and the recipient can open it once.
  Future<String> sendImage(
    String chatId,
    Uint8List jpeg, {
    required int width,
    required int height,
    String? replyTo,
    bool viewOnce = false,
  }) {
    if (!_isJpeg(jpeg)) throw ArgumentError('not a JPEG');
    if (jpeg.length > maxImageBytes) throw ArgumentError('image too large');
    return _sendMedia(
      chatId,
      jpeg,
      type: MediaType.image,
      width: width,
      height: height,
      viewOnce: viewOnce,
      replyTo: replyTo,
    );
  }

  /// Sends a voice message (AAC in an MPEG-4 file, from the recorder).
  Future<String> sendVoice(String chatId, Uint8List audio, {required int durationMs, String? replyTo}) {
    if (!_isMp4(audio)) throw ArgumentError('not an MPEG-4 audio file');
    if (durationMs <= 0 || durationMs > maxVoiceDuration.inMilliseconds + 2000) {
      throw ArgumentError('voice message too long');
    }
    if (audio.length > MediaType.voice.maxBytes) throw ArgumentError('voice message too large');
    return _sendMedia(chatId, audio, type: MediaType.voice, durationMs: durationMs, replyTo: replyTo);
  }

  /// Sends a document as it is (at most [MediaType.file] max bytes).
  Future<String> sendFile(String chatId, Uint8List bytes, {required String name, String? mime, String? replyTo}) {
    if (bytes.isEmpty) throw ArgumentError('empty file');
    if (bytes.length > MediaType.file.maxBytes) throw ArgumentError('file too large');
    return _sendMedia(
      chatId,
      bytes,
      type: MediaType.file,
      fileName: cleanFileName(name),
      mime: cleanMime(mime),
      replyTo: replyTo,
    );
  }

  static MessageKind _kindOf(MediaType type) => switch (type) {
        MediaType.image => MessageKind.image,
        MediaType.voice => MessageKind.voice,
        MediaType.file => MessageKind.file,
      };

  /// Stores a media message and queues it in parts of
  /// [MediaPartPayload.partBytes].
  Future<String> _sendMedia(
    String chatId,
    Uint8List bytes, {
    required MediaType type,
    int width = 0,
    int height = 0,
    int? durationMs,
    String? fileName,
    String? mime,
    bool viewOnce = false,
    String? replyTo,
  }) {
    final parts = (bytes.length / MediaPartPayload.partBytes).ceil();
    if (parts < 1 || parts > type.maxParts) throw ArgumentError('${type.name} too large');
    return db.transaction(() async {
      final chat = await _sendableChat(chatId);
      if (viewOnce && chat.isSavedMessages) throw ArgumentError('Saved Messages has no view-once photos');
      final now = clock.nowMs();
      final id = ids.newId();
      final ttl = chat.timerSeconds;
      final expiresAt = ttl == null ? null : now + ttl * 1000;
      final serverExpiry = min(expiresAt ?? now + imageServerTtl.inMilliseconds, now + imageServerTtl.inMilliseconds);
      await db.into(db.messages).insert(
            MessagesCompanion.insert(
              id: id,
              chatId: chatId,
              fromMe: true,
              kind: _kindOf(type).name,
              // The file name doubles as the searchable text of a file message.
              body: fileName ?? '',
              sentAt: now,
              localAt: now,
              expiresAt: Value(expiresAt),
              status: (chat.isSavedMessages ? MessageStatus.sent : MessageStatus.pending).name,
              replyTo: Value(replyTo),
              viewOnce: Value(viewOnce),
            ),
          );
      if (!viewOnce) {
        await db.into(db.media).insert(
              MediaCompanion.insert(
                messageId: id,
                bytes: bytes,
                width: width,
                height: height,
                name: Value(fileName),
                mime: Value(mime),
                durationMs: Value(durationMs),
                size: Value(bytes.length),
              ),
            );
      }
      final digest = sha256.convert(bytes).hex();
      for (var i = 0; i < parts; i++) {
        final start = i * MediaPartPayload.partBytes;
        final end = min(start + MediaPartPayload.partBytes, bytes.length);
        await outbound.enqueue(
          chatId,
          MediaPartPayload(
            id: id,
            part: i,
            total: parts,
            sentAt: now,
            ttlSeconds: ttl,
            type: type,
            width: width,
            height: height,
            durationMs: durationMs,
            fileName: fileName,
            mime: mime,
            viewOnce: viewOnce,
            sha256: digest,
            data: base64Encode(Uint8List.sublistView(bytes, start, end)),
            replyTo: replyTo,
          ),
          messageId: id,
          expiresAtMs: serverExpiry,
        );
      }
      await db.touchChat(chatId, now);
      return id;
    });
  }

  /// Shares a place (the sender's current location, picked by the app).
  Future<String> sendLocation(String chatId, GeoPoint point, {String? replyTo}) {
    if (!point.isValid) throw ArgumentError('invalid location');
    return db.transaction(() async {
      final chat = await _sendableChat(chatId);
      final now = clock.nowMs();
      final id = ids.newId();
      final ttl = chat.timerSeconds;
      final expiresAt = ttl == null ? null : now + ttl * 1000;
      await db.into(db.messages).insert(
            MessagesCompanion.insert(
              id: id,
              chatId: chatId,
              fromMe: true,
              kind: MessageKind.location.name,
              body: point.encode(),
              sentAt: now,
              localAt: now,
              expiresAt: Value(expiresAt),
              status: (chat.isSavedMessages ? MessageStatus.sent : MessageStatus.pending).name,
              replyTo: Value(replyTo),
            ),
          );
      await outbound.enqueue(
        chatId,
        LocationPayload(
          id: id,
          latitude: point.latitude,
          longitude: point.longitude,
          accuracyMeters: point.accuracyMeters,
          sentAt: now,
          ttlSeconds: ttl,
          replyTo: replyTo,
        ),
        messageId: id,
        expiresAtMs: expiresAt,
      );
      await db.touchChat(chatId, now);
      return id;
    });
  }

  /// Whether [message] can still be edited by this user.
  bool canEdit(Message message, Chat chat) {
    if (!message.fromMe || message.kind != MessageKind.text.name) return false;
    if (chat.isSavedMessages) return true;
    return clock.nowMs() - message.sentAt <= editWindow.inMilliseconds;
  }

  /// Changes the text of one of this user's own messages on both phones (an
  /// encrypted edit command). The message gets an "edited" mark.
  Future<void> editMessage(String messageId, String text) {
    final body = text.trim();
    if (body.isEmpty) throw ArgumentError('empty message');
    if (body.length > maxBodyLength) throw ArgumentError('message too long');
    return db.transaction(() async {
      final message = await db.messageById(messageId);
      if (message == null) throw StateError('message gone');
      final chat = await _sendableChat(message.chatId);
      if (!canEdit(message, chat)) throw const EditWindowClosedException();
      if (message.body == body) return;
      final now = clock.nowMs();
      await (db.update(db.messages)..where((m) => m.id.equals(messageId)))
          .write(MessagesCompanion(body: Value(body), editedAt: Value(now)));
      await outbound.enqueue(
        chat.peerId,
        EditPayload(id: messageId, body: body, editedAt: now),
        messageId: messageId,
        // An edit never outlives the message on the server.
        expiresAtMs: message.expiresAt,
      );
    });
  }

  /// Sets (or with null, removes) this user's reaction to a message.
  Future<void> react(String messageId, String? emoji) {
    if (emoji != null && !isReactionEmoji(emoji)) throw ArgumentError('not an emoji');
    return db.transaction(() async {
      final message = await db.messageById(messageId);
      if (message == null || message.kind == MessageKind.system.name) return;
      final chat = await _sendableChat(message.chatId);
      final now = clock.nowMs();
      await db.setReaction(messageId, fromMe: true, emoji: emoji, at: now);
      await outbound.enqueue(
        chat.peerId,
        ReactionPayload(id: messageId, emoji: emoji, at: now),
        messageId: messageId,
        expiresAtMs: message.expiresAt,
      );
    });
  }

  Future<bool> typingEnabled() async => await db.read(typingSettingKey) != '0';

  /// Tells the peer "typing" (the caller limits how often). Only for
  /// accepted chats with a session, only while the setting is on, and only
  /// a bounded number of times until the peer's phone answers.
  Future<bool> sendTyping(String chatId) => db.transaction(() async {
        if (!await typingEnabled()) return false;
        final chat = await db.chatById(chatId);
        if (chat == null || chat.isSavedMessages || !chat.accepted || chat.blocked || chat.keyChangePending) {
          return false;
        }
        if (!await crypto.hasSession(chatId)) return false;
        final key = _typingUnheardKey(chatId);
        final unheard = int.tryParse(await db.read(key) ?? '') ?? 0;
        if (unheard >= _maxTypingUnheard) return false;
        final now = clock.nowMs();
        await outbound.enqueue(chatId, TypingPayload(at: now), expiresAtMs: now + _typingTtl.inMilliseconds);
        await db.write(key, '${unheard + 1}');
        return true;
      });

  /// Opens a received view-once photo: returns its JPEG and, in the same
  /// step, deletes it from this phone and tells the sender it was opened.
  /// Null when it was opened before.
  Future<Uint8List?> openViewOnce(String messageId) => db.transaction(() async {
        final message = await db.messageById(messageId);
        if (message == null || !message.viewOnce || message.fromMe || message.openedAt != null) return null;
        final item = await db.mediaOf(messageId);
        final now = clock.nowMs();
        await (db.delete(db.media)..where((m) => m.messageId.equals(messageId))).go();
        await (db.update(db.messages)..where((m) => m.id.equals(messageId)))
            .write(MessagesCompanion(openedAt: Value(now)));
        await db.write(walCheckpointFlag, '1');
        final chat = await db.chatById(message.chatId);
        if (chat != null &&
            chat.accepted &&
            !chat.blocked &&
            !chat.keyChangePending &&
            await crypto.hasSession(chat.peerId)) {
          await outbound.enqueue(chat.peerId, OpenedPayload(ids: [messageId]));
        }
        return item?.bytes;
      });

  /// Sends a copy of a message to another chat (no "forwarded from" label).
  Future<String> forwardMessage(String messageId, String targetChatId) async {
    final message = await db.messageById(messageId);
    if (message == null) throw StateError('message gone');
    if (message.viewOnce) throw ArgumentError('view-once photos cannot be forwarded');
    final kind = MessageKind.parse(message.kind);
    switch (kind) {
      case MessageKind.text:
        return sendText(targetChatId, message.body);
      case MessageKind.location:
        final point = GeoPoint.parse(message.body);
        if (point == null) throw StateError('bad location');
        return sendLocation(targetChatId, point);
      case MessageKind.image:
      case MessageKind.voice:
      case MessageKind.file:
        final item = await db.mediaOf(messageId);
        if (item == null) throw StateError('media gone');
        return switch (kind) {
          MessageKind.image => sendImage(targetChatId, item.bytes, width: item.width, height: item.height),
          MessageKind.voice => sendVoice(targetChatId, item.bytes, durationMs: item.durationMs ?? 1),
          _ => sendFile(targetChatId, item.bytes, name: item.name ?? message.body, mime: item.mime),
        };
      case MessageKind.system:
        throw ArgumentError('notices cannot be forwarded');
    }
  }

  /// Removes a message from this phone only. A message that has not left the
  /// phone yet is not sent at all.
  Future<void> deleteForMe(String messageId) => db.transaction(() async {
        await (db.delete(db.outbox)..where((o) => o.messageId.equals(messageId))).go();
        await db.deleteMessagesByIds([messageId]);
      });

  /// Removes one of this user's own messages from both phones (an encrypted
  /// delete command, relayed like a timer expiry).
  Future<void> deleteForEveryone(String messageId) => db.transaction(() async {
        final message = await db.messageById(messageId);
        if (message == null || !message.fromMe || message.kind == MessageKind.system.name) return;
        if ((await db.chatById(message.chatId))?.isSavedMessages ?? false) {
          // Nobody else has a copy.
          await db.deleteMessagesByIds([messageId]);
          return;
        }
        await (db.delete(db.outbox)..where((o) => o.messageId.equals(messageId))).go();
        await db.into(db.pendingDeletes).insertOnConflictUpdate(
              PendingDeletesCompanion.insert(messageId: messageId, chatId: message.chatId),
            );
        await db.deleteMessagesByIds([messageId]);
      });

  /// Changes the auto-delete timer of a chat (either participant may).
  ///
  /// Throws [TimerLimitReached] when this would be a third timer chat on the
  /// free plan.
  Future<void> setTimer(String chatId, int? seconds) => db.transaction(() async {
        if (!isOfferedTimer(seconds)) throw ArgumentError.value(seconds, 'seconds');
        final chat = await _sendableChat(chatId);
        if (chat.isSavedMessages) throw ArgumentError('Saved Messages has no auto-delete timer');
        if (chat.timerSeconds == seconds) return;
        final others = await db.countTimerChats(excluding: chatId);
        if (!TimerPolicy.canChange(current: chat.timerSeconds, next: seconds, otherTimerChats: others)) {
          throw const TimerLimitReached();
        }
        final now = clock.nowMs();
        await _updateChat(chatId, ChatsCompanion(timerSeconds: Value(seconds), timerChangedAt: Value(now)));
        await _notice(
          chatId,
          seconds == null
              ? 'You turned off the auto-delete timer.'
              : 'You set the auto-delete timer to ${timerLabel(seconds)}.',
          now,
        );
        await outbound.enqueue(chatId, TimerPayload(seconds: seconds, changedAt: now));
      });

  /// Marks incoming messages as read and, for accepted chats, queues read
  /// receipts.
  Future<void> markRead(String chatId) => db.transaction(() async {
        final unread = await (db.select(db.messages)
              ..where((m) =>
                  m.chatId.equals(chatId) &
                  m.fromMe.equals(false) &
                  m.kind.isIn(contentKinds) &
                  m.status.equals(MessageStatus.received.name)))
            .get();
        if (unread.isEmpty) return;
        final unreadIds = unread.map((m) => m.id).toList();
        for (final chunk in _chunks(unreadIds)) {
          await (db.update(db.messages)..where((m) => m.id.isIn(chunk)))
              .write(MessagesCompanion(status: Value(MessageStatus.read.name)));
        }
        final chat = await db.chatById(chatId);
        if (chat == null || !chat.accepted || chat.blocked || chat.keyChangePending) return;
        if (!await crypto.hasSession(chatId)) return;
        for (final chunk in _chunks(unreadIds)) {
          await outbound.enqueue(chatId, ReceiptPayload(ids: chunk, read: true));
        }
      });

  /// Delivery receipts, only for accepted chats (a stranger does not learn
  /// whether the message arrived until it is accepted).
  Future<void> sendDeliveryReceipts(Map<String, List<String>> idsByChat) => db.transaction(() async {
        for (final entry in idsByChat.entries) {
          if (entry.value.isEmpty) continue;
          final chat = await db.chatById(entry.key);
          if (chat == null || !chat.accepted || chat.blocked || chat.keyChangePending) continue;
          if (!await crypto.hasSession(entry.key)) continue;
          for (final chunk in _chunks(entry.value)) {
            await outbound.enqueue(entry.key, ReceiptPayload(ids: chunk, read: false));
          }
        }
      });

  /// Turns queued deletions (timer expiries and "delete for everyone") into
  /// encrypted delete commands. Ids for a chat without a session stay queued
  /// until one exists.
  Future<void> relayPendingDeletes() => db.transaction(() async {
        final rows = await db.select(db.pendingDeletes).get();
        if (rows.isEmpty) return;
        final byChat = <String, List<String>>{};
        for (final r in rows) {
          byChat.putIfAbsent(r.chatId, () => []).add(r.messageId);
        }
        final handled = <String>[];
        for (final entry in byChat.entries) {
          if (await db.chatById(entry.key) == null) {
            handled.addAll(entry.value);
            continue;
          }
          if (!await crypto.hasSession(entry.key)) continue;
          for (final chunk in _chunks(entry.value)) {
            await outbound.enqueue(entry.key, DeletePayload(ids: chunk));
          }
          handled.addAll(entry.value);
        }
        for (final chunk in _chunks(handled)) {
          await (db.delete(db.pendingDeletes)..where((p) => p.messageId.isIn(chunk))).go();
        }
      });

  /// Chats with deletions that still have to be relayed.
  Future<Set<String>> pendingDeletePeers() async =>
      {for (final r in await db.select(db.pendingDeletes).get()) r.chatId};

  Future<void> dropPendingDeletes(String peerId) =>
      (db.delete(db.pendingDeletes)..where((p) => p.chatId.equals(peerId))).go();

  /// Re-pins [peer]'s identity keys when the directory shows new ones (the
  /// peer reinstalled or moved phones) and leaves a notice in the chat.
  /// Returns true when the keys changed.
  Future<bool> refreshPeerIdentity(PeerKeys peer) => db.transaction(() async {
        final chat = await db.chatById(peer.userId);
        if (chat == null || chat.isSavedMessages || peer.userId == await selfId()) return false;
        if (chat.peerIdentityKey == peer.identityKey && chat.peerSigningKey == peer.signingKey) return false;
        await _repin(chat, peer, clock.nowMs());
        return true;
      });

  /// New keys for an existing chat: pinned, announced, and sending paused
  /// until the user confirms (audit M1).
  Future<void> _repin(Chat chat, PeerKeys peer, int now) async {
    await _updateChat(
      chat.peerId,
      ChatsCompanion(
        peerIdentityKey: Value(peer.identityKey),
        peerSigningKey: Value(peer.signingKey),
        keyChangedAt: Value(now),
      ),
    );
    await _notice(chat.peerId, securityCodeNotice(chat.name), now);
  }

  /// Content-free message that sets up (or repairs) the Olm session.
  Future<void> sendHello(String peerId) =>
      db.transaction(() => outbound.enqueue(peerId, const HelloPayload()));

  // ---------------------------------------------------------------------------
  // Own profile (picture + username) for the people this user chats with
  // ---------------------------------------------------------------------------

  Future<int> profileVersion() async => int.tryParse(await db.read(_profileVersionKey) ?? '') ?? 0;

  /// Call after the own picture or username changed: every accepted chat gets
  /// the new profile on the next sync.
  Future<void> bumpProfileVersion() async => db.write(_profileVersionKey, '${await profileVersion() + 1}');

  /// Sends the own profile (picture and display name) to accepted, unblocked
  /// chats that have not seen the current version (also covers chats started
  /// later).
  Future<void> shareProfile() async {
    final version = await profileVersion();
    if (version == 0) return;
    final avatar = await db.avatarOf(selfAvatarId);
    final encoded = avatar == null ? null : base64Encode(avatar);
    final displayName = cleanDisplayName(await db.read(selfDisplayNameKey));
    final targets = await (db.select(db.chats)
          ..where((c) =>
              c.accepted.equals(true) & c.blocked.equals(false) & c.profileSentVersion.isSmallerThanValue(version)))
        .get();
    for (final chat in targets) {
      if (chat.isSavedMessages || chat.keyChangePending) continue;
      if (!await crypto.hasSession(chat.peerId)) continue;
      await db.transaction(() async {
        await outbound.enqueue(
          chat.peerId,
          ProfilePayload(version: version, avatarBase64: encoded, displayName: displayName),
        );
        await _updateChat(chat.peerId, ChatsCompanion(profileSentVersion: Value(version)));
      });
    }
  }

  /// Chats whose peer username should be re-read from the directory: after a
  /// profile announcement, and otherwise once a day.
  Future<List<Chat>> chatsDueForDirectoryCheck() {
    final threshold = clock.nowMs() - _directoryCheckInterval.inMilliseconds;
    return (db.select(db.chats)
          ..where((c) =>
              c.peerIdentityKey.equals(savedMessagesMarker).not() &
              (c.refreshProfile.equals(true) | c.directoryCheckedAt.isSmallerThanValue(threshold)))
          ..limit(20))
        .get();
  }

  /// Applies the directory's current entry for a chat peer: a changed
  /// username is shown with a notice. Usernames are only ever taken from the
  /// directory, never from a peer's own message.
  Future<void> applyDirectoryEntry(Chat chat, PeerKeys? entry) => db.transaction(() async {
        final now = clock.nowMs();
        // An answer for someone else is ignored.
        if (entry != null && entry.userId == chat.peerId && entry.username != chat.peerUsername) {
          await _updateChat(chat.peerId, ChatsCompanion(peerUsername: Value(entry.username)));
          await _notice(chat.peerId, '${chat.name} changed their username from @${chat.peerUsername} to @${entry.username}.', now);
        }
        await _updateChat(
          chat.peerId,
          ChatsCompanion(directoryCheckedAt: Value(now), refreshProfile: const Value(false)),
        );
      });

  // ---------------------------------------------------------------------------
  // Session repair bookkeeping
  // ---------------------------------------------------------------------------

  static String _repairKey(String peerId) => 'repair.$peerId';
  static String _repairLastKey(String peerId) => 'repair.last.$peerId';

  /// Returns false when a repair was requested recently (also throttles the
  /// "could not be decrypted" notice, so garbage envelopes cannot flood a chat).
  Future<bool> _requestRepair(String peerId, int now) async {
    final last = int.tryParse(await db.read(_repairLastKey(peerId)) ?? '') ?? 0;
    if (now - last < _repairInterval.inMilliseconds) return false;
    if (await db.read(_repairKey(peerId)) != null) return false;
    await db.write(_repairKey(peerId), '$now');
    return true;
  }

  /// Peers whose messages could not be decrypted and need a fresh session.
  Future<List<String>> peersNeedingRepair() async {
    final rows = await db.valuesWithPrefix('repair.');
    return [
      for (final r in rows)
        if (!r.key.startsWith('repair.last.')) r.key.substring('repair.'.length),
    ];
  }

  /// Asks the next sync to set up a fresh session and send a content-free
  /// hello, so the peer's next message is encrypted for this phone's keys.
  Future<void> requestSessionRepair(String peerId) => db.write(_repairKey(peerId), '${clock.nowMs()}');

  // ---------------------------------------------------------------------------
  // Account backup (contact list only, never messages)
  // ---------------------------------------------------------------------------

  Future<List<BackupChat>> backupChats() async => [
        for (final c in await (db.select(db.chats)
                  ..where((c) => c.peerIdentityKey.equals(savedMessagesMarker).not())
                  ..orderBy([(c) => OrderingTerm.asc(c.peerId)]))
                .get())
          BackupChat(
            peerId: c.peerId,
            username: c.peerUsername,
            displayName: c.peerDisplayName,
            timerSeconds: c.timerSeconds,
            timerChangedAt: c.timerChangedAt,
            blocked: c.blocked,
            eraseWithSecondary: c.eraseWithSecondary,
            signingKey: c.peerSigningKey,
          ),
      ];

  /// Re-creates a contact from the backup with an empty conversation. [peer]
  /// is their current directory entry (fresh keys are pinned).
  ///
  /// The directory answer must be for the contact asked about, and never for
  /// this account (audit H4). When the contact's key differs from the one
  /// pinned in the backup, the chat starts with a key-change notice and
  /// sending paused (audit M2).
  Future<void> restoreChat(BackupChat saved, PeerKeys peer) => db.transaction(() async {
        if (peer.userId != saved.peerId || peer.userId == await selfId()) return;
        if (await db.chatById(peer.userId) != null) return;
        final now = clock.nowMs();
        final pinned = saved.signingKey;
        final keyChanged = pinned != null && pinned != peer.signingKey;
        await db.into(db.chats).insert(
              ChatsCompanion.insert(
                peerId: peer.userId,
                peerUsername: peer.username,
                peerIdentityKey: peer.identityKey,
                peerSigningKey: peer.signingKey,
                createdAt: now,
                lastActivityAt: saved.timerChangedAt > 0 ? saved.timerChangedAt : now,
                timerSeconds: Value(isAcceptableTimer(saved.timerSeconds) ? saved.timerSeconds : null),
                timerChangedAt: Value(saved.timerChangedAt),
                blocked: Value(saved.blocked),
                eraseWithSecondary: Value(saved.eraseWithSecondary),
                peerDisplayName: Value(cleanDisplayName(saved.displayName)),
                directoryCheckedAt: Value(now),
                keyChangedAt: Value(keyChanged ? now : null),
              ),
            );
        if (keyChanged) {
          final chat = (await db.chatById(peer.userId))!;
          await _notice(peer.userId, securityCodeNotice(chat.name), now);
        }
      });

  Future<void> repairDone(String peerId) async {
    await db.remove(_repairKey(peerId));
    await db.write(_repairLastKey(peerId), '${clock.nowMs()}');
  }

  // ---------------------------------------------------------------------------
  // Receiving
  // ---------------------------------------------------------------------------

  /// Whether the sender's directory entry is needed to process [env]: for a
  /// pre-key message (new session, possibly a new identity) or a new chat.
  Future<bool> needsDirectory(IncomingEnvelope env) async {
    final wire = WireEnvelope.tryParse(env.ciphertext);
    if (wire == null) return false;
    return wire.olmType == 0 || await db.chatById(env.senderId) == null;
  }

  /// Decrypts and applies one envelope. Idempotent per relay id. [sender] is
  /// the sender's current directory entry when [needsDirectory] said so.
  Future<IncomingOutcome> handleIncoming(IncomingEnvelope env, {PeerKeys? sender}) =>
      db.transaction(() async {
        if (await db.wasProcessed(env.id)) return const IncomingOutcome.skipped();
        final now = clock.nowMs();
        Future<IncomingOutcome> finish(IncomingOutcome outcome) async {
          await db.markProcessed(env.id, now);
          return outcome;
        }

        final wire = WireEnvelope.tryParse(env.ciphertext);
        if (wire == null) return finish(const IncomingOutcome.skipped());

        // Nothing ever comes from this account itself: the notes chat is
        // local only, and an envelope "from me" can only be forged (audit H4).
        if (env.senderId == await selfId()) return finish(const IncomingOutcome.skipped());
        var chat = await db.chatById(env.senderId);
        if (chat != null && chat.isSavedMessages) return finish(const IncomingOutcome.skipped());
        // A directory answer for someone else is never used.
        final directory = sender != null && sender.userId == env.senderId ? sender : null;

        // The pinned key first; the directory's key only when the pinned one
        // does not open a new session (the peer really has new keys).
        String? plaintext;
        var usedDirectoryKey = false;
        try {
          plaintext = await crypto.decrypt(env.senderId, chat?.peerIdentityKey ?? directory?.identityKey, wire);
          usedDirectoryKey = chat == null;
        } on Object {
          final pinned = chat?.peerIdentityKey;
          if (wire.olmType == 0 && directory != null && pinned != null && directory.identityKey != pinned) {
            try {
              plaintext = await crypto.decrypt(env.senderId, directory.identityKey, wire);
              usedDirectoryKey = true;
            } on Object {
              plaintext = null;
            }
          }
        }
        if (plaintext == null) {
          final first = await _requestRepair(env.senderId, now);
          if (first && chat != null && !chat.blocked && env.type == 'message') {
            await _notice(chat.peerId, 'A message could not be decrypted.', now);
          }
          return finish(const IncomingOutcome.skipped());
        }

        // The peer's phone is online and its ratchet has caught up.
        if (chat != null) await db.remove(_typingUnheardKey(env.senderId));

        final payload = Payload.decode(plaintext);
        if (payload is HelloPayload || payload is UnknownPayload) {
          return finish(const IncomingOutcome.skipped());
        }

        if (chat == null) {
          // Only content starts a chat; a stray receipt or delete does not.
          if (payload is! TextPayload && payload is! MediaPartPayload && payload is! LocationPayload) {
            return finish(const IncomingOutcome.skipped());
          }
          if (directory == null) return finish(const IncomingOutcome.skipped());
          // Someone new: a message request until this user accepts or replies.
          await db.into(db.chats).insert(
                ChatsCompanion.insert(
                  peerId: directory.userId,
                  peerUsername: directory.username,
                  peerIdentityKey: directory.identityKey,
                  peerSigningKey: directory.signingKey,
                  createdAt: now,
                  lastActivityAt: now,
                  accepted: const Value(false),
                  directoryCheckedAt: Value(now),
                ),
              );
          chat = (await db.chatById(directory.userId))!;
        } else if (usedDirectoryKey && directory != null) {
          // The new session was set up with a new identity key: the peer
          // reinstalled the app or signed in on another phone, or someone is
          // posing as them. Shown, and sending paused until confirmed.
          await _repin(chat, directory, now);
          chat = (await db.chatById(chat.peerId))!;
        }

        if (chat.blocked && payload is! DeletePayload && payload is! WipePayload) {
          // The server drops their envelopes after a block; this covers
          // anything fetched before.
          return finish(const IncomingOutcome.skipped());
        }

        final outcome = await _apply(chat, payload, now);
        return finish(outcome);
      });

  /// Expiry of an incoming message: countdown from the moment it was sent
  /// (never later than "now"). Null = keeps.
  int? _incomingExpiry(int sentAt, int? ttlSeconds, int now) {
    if (ttlSeconds == null) return null;
    return min(sentAt, now) + min(ttlSeconds, maxTimerSeconds) * 1000;
  }

  Future<IncomingOutcome> _apply(Chat chat, Payload payload, int now) async {
    switch (payload) {
      case TextPayload(:final id, :final body, :final sentAt, :final ttlSeconds, :final replyTo):
        final wipedBefore = chat.wipedBefore;
        if (wipedBefore != null && sentAt <= wipedBefore) return const IncomingOutcome.skipped();
        final expiresAt = _incomingExpiry(sentAt, ttlSeconds, now);
        if (expiresAt != null && expiresAt <= now) return const IncomingOutcome.skipped();
        final text = body.length > maxBodyLength ? body.substring(0, maxBodyLength) : body;
        await db.into(db.messages).insert(
              MessagesCompanion.insert(
                id: id,
                chatId: chat.peerId,
                fromMe: false,
                kind: MessageKind.text.name,
                body: text,
                sentAt: sentAt,
                localAt: now,
                expiresAt: Value(expiresAt),
                status: MessageStatus.received.name,
                replyTo: Value(replyTo),
              ),
              mode: InsertMode.insertOrIgnore,
            );
        await db.touchChat(chat.peerId, now);
        typing.clear(chat.peerId);
        return IncomingOutcome.delivered(chat.peerId, id);

      case MediaPartPayload():
        return _applyMediaPart(chat, payload, now);

      case LocationPayload(:final id, :final sentAt, :final ttlSeconds, :final replyTo):
        final wipedBefore = chat.wipedBefore;
        if (wipedBefore != null && sentAt <= wipedBefore) return const IncomingOutcome.skipped();
        final expiresAt = _incomingExpiry(sentAt, ttlSeconds, now);
        if (expiresAt != null && expiresAt <= now) return const IncomingOutcome.skipped();
        final accuracy = payload.accuracyMeters;
        final point = GeoPoint(
          payload.latitude,
          payload.longitude,
          accuracy != null && accuracy >= 0 && accuracy <= 100000 ? accuracy : null,
        );
        if (!point.isValid) return const IncomingOutcome.skipped();
        await db.into(db.messages).insert(
              MessagesCompanion.insert(
                id: id,
                chatId: chat.peerId,
                fromMe: false,
                kind: MessageKind.location.name,
                body: point.encode(),
                sentAt: sentAt,
                localAt: now,
                expiresAt: Value(expiresAt),
                status: MessageStatus.received.name,
                replyTo: Value(replyTo),
              ),
              mode: InsertMode.insertOrIgnore,
            );
        await db.touchChat(chat.peerId, now);
        typing.clear(chat.peerId);
        return IncomingOutcome.delivered(chat.peerId, id);

      case EditPayload(:final id, :final body, :final editedAt):
        // Only the author edits, only text, only within the edit window.
        final message = await db.messageById(id);
        if (message == null ||
            message.chatId != chat.peerId ||
            message.fromMe ||
            message.kind != MessageKind.text.name ||
            editedAt < message.sentAt ||
            editedAt - message.sentAt > editWindow.inMilliseconds + 60000 ||
            (message.editedAt != null && editedAt <= message.editedAt!)) {
          return const IncomingOutcome.skipped();
        }
        final text = body.trim();
        if (text.isEmpty) return const IncomingOutcome.skipped();
        await (db.update(db.messages)..where((m) => m.id.equals(id))).write(
              MessagesCompanion(
                body: Value(text.length > maxBodyLength ? text.substring(0, maxBodyLength) : text),
                editedAt: Value(editedAt),
              ),
            );
        return const IncomingOutcome.skipped();

      case ReactionPayload(:final id, :final emoji, :final at):
        final message = await db.messageById(id);
        if (message == null || message.chatId != chat.peerId || message.kind == MessageKind.system.name) {
          return const IncomingOutcome.skipped();
        }
        if (emoji != null && !isReactionEmoji(emoji)) return const IncomingOutcome.skipped();
        final previous = await db.reactionOf(id, fromMe: false);
        if (previous != null && at < previous.at) return const IncomingOutcome.skipped();
        await db.setReaction(id, fromMe: false, emoji: emoji, at: at);
        return const IncomingOutcome.skipped();

      case TypingPayload(:final at):
        // Fetched late (the server keeps it a minute): already over.
        if ((now - at).abs() <= 30000 && chat.accepted && await typingEnabled()) {
          typing.typing(chat.peerId);
        }
        return const IncomingOutcome.skipped();

      case OpenedPayload(ids: final openedIds):
        for (final chunk in _chunks(openedIds)) {
          await (db.update(db.messages)
                ..where((m) =>
                    m.chatId.equals(chat.peerId) &
                    m.fromMe.equals(true) &
                    m.viewOnce.equals(true) &
                    m.openedAt.isNull() &
                    m.id.isIn(chunk)))
              .write(MessagesCompanion(openedAt: Value(now)));
        }
        return const IncomingOutcome.skipped();

      case ProfilePayload(:final avatarBase64, :final displayName):
        final name = cleanDisplayName(displayName);
        if (name != chat.peerDisplayName) {
          await _updateChat(chat.peerId, ChatsCompanion(peerDisplayName: Value(name)));
        }
        if (avatarBase64 == null) {
          await db.removeAvatar(chat.peerId);
        } else {
          try {
            final bytes = base64Decode(avatarBase64);
            if (bytes.length <= maxAvatarBytes &&
                _isJpeg(bytes) &&
                jpegWithinLimits(bytes, maxSide: maxAvatarSide, maxPixels: maxAvatarSide * maxAvatarSide)) {
              await db.setAvatar(chat.peerId, bytes, now);
            }
          } on FormatException {
            // Ignore a malformed picture.
          }
        }
        await _updateChat(chat.peerId, const ChatsCompanion(refreshProfile: Value(true)));
        return const IncomingOutcome.skipped();

      case ReceiptPayload(ids: final receiptIds, :final read):
        final target = read ? MessageStatus.read : MessageStatus.delivered;
        for (final chunk in _chunks(receiptIds)) {
          final rows = await (db.select(db.messages)
                ..where((m) => m.chatId.equals(chat.peerId) & m.fromMe.equals(true) & m.id.isIn(chunk)))
              .get();
          for (final row in rows) {
            if (parseStatus(row.status).rank < target.rank) await db.setStatus(row.id, target);
          }
        }
        return const IncomingOutcome.skipped();

      case DeletePayload(ids: final deleteIds):
        // The author deletes their own messages only (timer expiry or
        // "delete for everyone").
        for (final chunk in _chunks(deleteIds)) {
          await (db.delete(db.messages)
                ..where((m) => m.chatId.equals(chat.peerId) & m.fromMe.equals(false) & m.id.isIn(chunk)))
              .go();
          await (db.delete(db.mediaParts)..where((p) => p.chatId.equals(chat.peerId) & p.messageId.isIn(chunk))).go();
        }
        return const IncomingOutcome.skipped();

      case WipePayload(:final before):
        // Silent: the conversation disappears exactly as on the sender's
        // phone. Only what was sent up to the wipe (plus a margin for clock
        // differences) goes, so a wipe delayed on the way cannot destroy
        // newer messages (audit L1).
        final cutoff = before + _wipeClockMargin.inMilliseconds;
        final doomed = await (db.select(db.messages)
              ..where((m) => m.chatId.equals(chat.peerId) & m.sentAt.isSmallerOrEqualValue(cutoff)))
            .get();
        final ids = doomed.map((m) => m.id).toList();
        for (final chunk in _chunks(ids)) {
          await (db.delete(db.outbox)..where((o) => o.messageId.isIn(chunk))).go();
          await (db.delete(db.pendingDeletes)..where((p) => p.messageId.isIn(chunk))).go();
        }
        await db.deleteMessagesByIds(ids);
        await (db.delete(db.mediaParts)
              ..where((p) => p.chatId.equals(chat.peerId) & p.sentAt.isSmallerOrEqualValue(cutoff)))
            .go();
        await db.dropOutboxFor(chat.peerId, const ['delete']);
        final previous = chat.wipedBefore ?? 0;
        await _updateChat(chat.peerId, ChatsCompanion(wipedBefore: Value(max(previous, before))));
        await db.write(walCheckpointFlag, '1');
        return const IncomingOutcome.skipped();

      case TimerPayload(:final seconds, :final changedAt):
        if (!isAcceptableTimer(seconds) || changedAt <= chat.timerChangedAt) {
          return const IncomingOutcome.skipped();
        }
        // A peer's choice is always applied, even beyond this device's free
        // limit: refusing it would keep their messages longer than they asked.
        await _updateChat(chat.peerId, ChatsCompanion(timerSeconds: Value(seconds), timerChangedAt: Value(changedAt)));
        await _notice(
          chat.peerId,
          seconds == null
              ? '${chat.name} turned off the auto-delete timer.'
              : '${chat.name} set the auto-delete timer to ${timerLabel(seconds)}.',
          now,
        );
        return const IncomingOutcome.skipped();

      case HelloPayload():
      case UnknownPayload():
        return const IncomingOutcome.skipped();
    }
  }

  /// Stores one part of a photo, voice message or file; once all parts are
  /// there, joins them, checks the hash and the content, and stores the
  /// message.
  Future<IncomingOutcome> _applyMediaPart(Chat chat, MediaPartPayload p, int now) async {
    final wipedBefore = chat.wipedBefore;
    if (wipedBefore != null && p.sentAt <= wipedBefore) return const IncomingOutcome.skipped();
    final expiresAt = _incomingExpiry(p.sentAt, p.ttlSeconds, now);
    if (expiresAt != null && expiresAt <= now) return const IncomingOutcome.skipped();
    switch (p.type) {
      case MediaType.image:
        if (p.width <= 0 || p.height <= 0 || p.width > 8192 || p.height > 8192) return const IncomingOutcome.skipped();
      case MediaType.voice:
        final duration = p.durationMs;
        if (duration == null || duration <= 0 || duration > maxVoiceDuration.inMilliseconds + 5000) {
          return const IncomingOutcome.skipped();
        }
      case MediaType.file:
        break;
    }
    if (await db.messageById(p.id) != null) return const IncomingOutcome.skipped();

    final Uint8List data;
    try {
      data = base64Decode(p.data);
    } on FormatException {
      return const IncomingOutcome.skipped();
    }
    if (data.isEmpty || data.length > MediaPartPayload.partBytes) return const IncomingOutcome.skipped();

    await db.into(db.mediaParts).insert(
          MediaPartsCompanion.insert(
            messageId: p.id,
            part: p.part,
            chatId: chat.peerId,
            total: p.total,
            data: data,
            sentAt: p.sentAt,
            ttlSeconds: Value(p.ttlSeconds),
            width: p.type == MediaType.image ? p.width : 0,
            height: p.type == MediaType.image ? p.height : 0,
            sha256: p.sha256,
            replyTo: Value(p.replyTo),
            createdAt: now,
            mediaType: Value(p.type.name),
            name: Value(p.type == MediaType.file ? cleanFileName(p.fileName) : null),
            mime: Value(cleanMime(p.mime)),
            durationMs: Value(p.type == MediaType.voice ? p.durationMs : null),
            viewOnce: Value(p.viewOnce),
          ),
          mode: InsertMode.insertOrIgnore,
        );

    Expression<bool> sameMessage($MediaPartsTable r) => r.messageId.equals(p.id) & r.chatId.equals(chat.peerId);

    // Counting first: joining loads every part, so it happens only once,
    // when the last one has arrived.
    final countExpr = db.mediaParts.part.count();
    final countQuery = db.selectOnly(db.mediaParts)
      ..addColumns([countExpr])
      ..where(sameMessage(db.mediaParts));
    final count = (await countQuery.getSingle()).read(countExpr) ?? 0;
    if (count < p.total) return const IncomingOutcome.skipped();

    final parts = await (db.select(db.mediaParts)
          ..where(sameMessage)
          ..orderBy([(r) => OrderingTerm.asc(r.part)]))
        .get();
    final first = parts.first;
    Future<void> dropParts() => (db.delete(db.mediaParts)..where(sameMessage)).go();

    final type = MediaType.parse(first.mediaType) ?? MediaType.image;
    var consistent = parts.length == first.total;
    for (var i = 0; consistent && i < parts.length; i++) {
      final r = parts[i];
      consistent = r.part == i &&
          r.total == first.total &&
          r.sha256 == first.sha256 &&
          r.mediaType == first.mediaType &&
          r.viewOnce == first.viewOnce;
    }
    final size = parts.fold<int>(0, (sum, r) => sum + r.data.length);
    if (!consistent || size > type.maxBytes) {
      await dropParts();
      return const IncomingOutcome.skipped();
    }
    final bytes = Uint8List(size);
    var offset = 0;
    for (final r in parts) {
      bytes.setRange(offset, offset + r.data.length, r.data);
      offset += r.data.length;
    }
    final valid = sha256.convert(bytes).hex() == first.sha256 &&
        switch (type) {
          // Refuses "decode bombs": the real frame size must be sane (audit M10).
          MediaType.image => _isJpeg(bytes) && jpegWithinLimits(bytes),
          MediaType.voice => _isMp4(bytes),
          MediaType.file => true,
        };
    if (!valid) {
      await dropParts();
      return const IncomingOutcome.skipped();
    }

    final viewOnce = type == MediaType.image && first.viewOnce;
    var expiry = _incomingExpiry(first.sentAt, first.ttlSeconds, now);
    if (viewOnce) expiry = min(expiry ?? now + viewOnceKeptFor.inMilliseconds, now + viewOnceKeptFor.inMilliseconds);
    await db.into(db.messages).insert(
          MessagesCompanion.insert(
            id: p.id,
            chatId: chat.peerId,
            fromMe: false,
            kind: _kindOf(type).name,
            body: type == MediaType.file ? (first.name ?? 'file') : '',
            sentAt: first.sentAt,
            localAt: now,
            expiresAt: Value(expiry),
            status: MessageStatus.received.name,
            replyTo: Value(first.replyTo),
            viewOnce: Value(viewOnce),
          ),
        );
    await db.into(db.media).insert(
          MediaCompanion.insert(
            messageId: p.id,
            bytes: bytes,
            width: first.width,
            height: first.height,
            name: Value(first.name),
            mime: Value(first.mime),
            durationMs: Value(first.durationMs),
            size: Value(size),
          ),
        );
    await dropParts();
    await db.touchChat(chat.peerId, now);
    typing.clear(chat.peerId);
    return IncomingOutcome.delivered(chat.peerId, p.id);
  }

  static bool _isJpeg(List<int> bytes) => bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF;

  /// An ISO base media file (MPEG-4 / M4A): a 'ftyp' box comes first.
  static bool _isMp4(List<int> bytes) =>
      bytes.length > 12 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70;

  static Iterable<List<String>> _chunks(List<String> items) sync* {
    for (var i = 0; i < items.length; i += _idsPerEnvelope) {
      yield items.sublist(i, min(i + _idsPerEnvelope, items.length));
    }
  }
}
