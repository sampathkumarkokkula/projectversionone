import 'dart:convert';

/// Plaintext payloads carried inside the end-to-end-encrypted envelope.
///
/// The server only sees the relay `type` column (message, receipt, delete,
/// timer_change). A duress wipe is sent as type `delete`, the same type as a
/// routine timer-expiry deletion, so the server cannot tell them apart.
/// Every payload is padded to a multiple of [_padBlock] bytes before
/// encryption so ciphertext length reveals little about the content.
sealed class Payload {
  const Payload();

  /// Value for the relay table's `type` column.
  String get relayType;

  /// Whether the recipient should get a content-free wake-up push.
  bool get wantsPush => false;

  String get _kind;

  Map<String, Object?> _fields();

  static const int _padBlock = 256;

  /// JSON, padded with spaces to a multiple of 256 bytes.
  String encode() {
    final map = <String, Object?>{'v': 1, 'k': _kind, ..._fields(), 'p': ''};
    final unpadded = jsonEncode(map);
    final length = utf8.encode(unpadded).length;
    final remainder = length % _padBlock;
    if (remainder == 0) return unpadded;
    map['p'] = ' ' * (_padBlock - remainder);
    return jsonEncode(map);
  }

  /// Parses a decrypted payload. Returns [UnknownPayload] for anything that
  /// is malformed or comes from a newer app version.
  static Payload decode(String plaintext) {
    try {
      final map = jsonDecode(plaintext);
      if (map is! Map<String, Object?>) return const UnknownPayload();
      final kind = map['k'];
      switch (kind) {
        case 'text':
          final id = map['id'];
          final body = map['b'];
          final at = map['at'];
          final ttl = map['ttl'];
          if (id is! String || body is! String || at is! int) return const UnknownPayload();
          final reply = map['r'];
          return TextPayload(
            id: id,
            body: body,
            sentAt: at,
            ttlSeconds: ttl is int && ttl > 0 ? ttl : null,
            replyTo: reply is String ? reply : null,
          );
        case 'media':
          final id = map['id'];
          final part = map['i'];
          final total = map['n'];
          final at = map['at'];
          final ttl = map['ttl'];
          final type = MediaType.parse(map['t']);
          final width = map['w'];
          final height = map['h'];
          final duration = map['dur'];
          final name = map['fn'];
          final mime = map['mt'];
          final sha = map['sha'];
          final data = map['d'];
          final reply = map['r'];
          if (id is! String ||
              part is! int ||
              total is! int ||
              at is! int ||
              type == null ||
              width is! int ||
              height is! int ||
              sha is! String ||
              data is! String) {
            return const UnknownPayload();
          }
          if (total < 1 || total > type.maxParts || part < 0 || part >= total) {
            return const UnknownPayload();
          }
          return MediaPartPayload(
            id: id,
            part: part,
            total: total,
            sentAt: at,
            ttlSeconds: ttl is int && ttl > 0 ? ttl : null,
            type: type,
            width: width,
            height: height,
            durationMs: duration is int ? duration : null,
            fileName: name is String ? name : null,
            mime: mime is String ? mime : null,
            viewOnce: type == MediaType.image && map['vo'] == true,
            sha256: sha,
            data: data,
            replyTo: reply is String ? reply : null,
          );
        case 'loc':
          final id = map['id'];
          final lat = map['lat'];
          final lon = map['lon'];
          final acc = map['acc'];
          final at = map['at'];
          final ttl = map['ttl'];
          final reply = map['r'];
          if (id is! String || lat is! num || lon is! num || at is! int) return const UnknownPayload();
          return LocationPayload(
            id: id,
            latitude: lat.toDouble(),
            longitude: lon.toDouble(),
            accuracyMeters: acc is int ? acc : null,
            sentAt: at,
            ttlSeconds: ttl is int && ttl > 0 ? ttl : null,
            replyTo: reply is String ? reply : null,
          );
        case 'edit':
          final id = map['id'];
          final body = map['b'];
          final at = map['at'];
          if (id is! String || body is! String || at is! int) return const UnknownPayload();
          return EditPayload(id: id, body: body, editedAt: at);
        case 'react':
          final id = map['id'];
          final emoji = map['e'];
          final at = map['at'];
          if (id is! String || at is! int || (emoji != null && emoji is! String)) return const UnknownPayload();
          return ReactionPayload(id: id, emoji: emoji as String?, at: at);
        case 'typing':
          final at = map['at'];
          return at is int ? TypingPayload(at: at) : const UnknownPayload();
        case 'opened':
          final ids = _stringList(map['ids']);
          return ids == null ? const UnknownPayload() : OpenedPayload(ids: ids);
        case 'profile':
          final version = map['pv'];
          final avatar = map['a'];
          final name = map['dn'];
          if (version is! int || (avatar != null && avatar is! String)) return const UnknownPayload();
          return ProfilePayload(
            version: version,
            avatarBase64: avatar as String?,
            displayName: name is String ? name : null,
          );
        case 'receipt':
          final ids = _stringList(map['ids']);
          final st = map['st'];
          if (ids == null || (st != 'delivered' && st != 'read')) return const UnknownPayload();
          return ReceiptPayload(ids: ids, read: st == 'read');
        case 'delete':
          final ids = _stringList(map['ids']);
          return ids == null ? const UnknownPayload() : DeletePayload(ids: ids);
        case 'wipe':
          final before = map['before'];
          return before is int ? WipePayload(before: before) : const UnknownPayload();
        case 'timer':
          final ttl = map['ttl'];
          final at = map['at'];
          if (at is! int || (ttl != null && ttl is! int)) return const UnknownPayload();
          return TimerPayload(seconds: ttl as int?, changedAt: at);
        case 'hello':
          return const HelloPayload();
        default:
          return const UnknownPayload();
      }
    } on FormatException {
      return const UnknownPayload();
    }
  }

  static List<String>? _stringList(Object? value) {
    if (value is! List) return null;
    final out = <String>[];
    for (final v in value) {
      if (v is! String) return null;
      out.add(v);
    }
    return out;
  }
}

/// A chat message. [ttlSeconds] is the sender's auto-delete timer at the
/// moment of sending (`null` = never expires). [replyTo] is the id of the
/// message being answered; the quoted text itself is never re-sent, so a
/// reply cannot keep an expired message alive.
final class TextPayload extends Payload {
  const TextPayload({
    required this.id,
    required this.body,
    required this.sentAt,
    this.ttlSeconds,
    this.replyTo,
  });

  final String id;
  final String body;
  final int sentAt;
  final int? ttlSeconds;
  final String? replyTo;

  @override
  String get relayType => 'message';

  @override
  bool get wantsPush => true;

  @override
  String get _kind => 'text';

  @override
  Map<String, Object?> _fields() => {'id': id, 'b': body, 'at': sentAt, 'ttl': ttlSeconds, 'r': replyTo};
}

/// What a [MediaPartPayload] carries, with its size limit.
enum MediaType {
  /// JPEG, already shrunk to at most ~300 KB and stripped of metadata.
  image(512 * 1024),

  /// AAC voice recording (MPEG-4 audio), at most a few minutes.
  voice(2 * 1024 * 1024),

  /// Any document (PDF, Word, ...), sent as it is.
  file(5 * 1024 * 1024);

  const MediaType(this.maxBytes);

  final int maxBytes;

  int get maxParts => (maxBytes / MediaPartPayload.partBytes).ceil();

  static MediaType? parse(Object? value) {
    for (final t in values) {
      if (t.name == value) return t;
    }
    return null;
  }
}

/// One part of a photo, voice message or file. The content is split into
/// parts of [partBytes] so every part fits a normal relay envelope; each part
/// is Olm-encrypted like a text message and deleted from the server once
/// delivered. [sha256] covers the whole content and is checked after the
/// parts are joined.
final class MediaPartPayload extends Payload {
  const MediaPartPayload({
    required this.id,
    required this.part,
    required this.total,
    required this.sentAt,
    required this.type,
    required this.sha256,
    required this.data,
    this.width = 0,
    this.height = 0,
    this.durationMs,
    this.fileName,
    this.mime,
    this.viewOnce = false,
    this.ttlSeconds,
    this.replyTo,
  });

  /// Raw bytes per part. Keeps the double-base64 envelope under the relay's
  /// 64 KiB limit.
  static const int partBytes = 30 * 1024;

  final String id;
  final int part;
  final int total;
  final int sentAt;
  final MediaType type;

  /// Photo size in pixels (0 for other types).
  final int width;
  final int height;

  /// Length of a voice message.
  final int? durationMs;

  /// Name and MIME type of a file, as chosen by the sender (never trusted
  /// for anything but display; see MessageService.cleanFileName).
  final String? fileName;
  final String? mime;

  /// A photo the recipient can open once; it is deleted when opened.
  final bool viewOnce;
  final String sha256;

  /// Base64 of this part's bytes.
  final String data;
  final int? ttlSeconds;
  final String? replyTo;

  @override
  String get relayType => 'message';

  /// One wake-up per photo or file, not per part.
  @override
  bool get wantsPush => part == 0;

  @override
  String get _kind => 'media';

  @override
  Map<String, Object?> _fields() => {
        'id': id,
        'i': part,
        'n': total,
        'at': sentAt,
        'ttl': ttlSeconds,
        't': type.name,
        'w': width,
        'h': height,
        'dur': durationMs,
        'fn': fileName,
        'mt': mime,
        'vo': viewOnce,
        'sha': sha256,
        'd': data,
        'r': replyTo,
      };
}

/// A place the sender chose to share once (their current location). Only the
/// coordinates travel; no map is loaded unless the recipient taps "Open in
/// maps".
final class LocationPayload extends Payload {
  const LocationPayload({
    required this.id,
    required this.latitude,
    required this.longitude,
    required this.sentAt,
    this.accuracyMeters,
    this.ttlSeconds,
    this.replyTo,
  });

  final String id;
  final double latitude;
  final double longitude;
  final int? accuracyMeters;
  final int sentAt;
  final int? ttlSeconds;
  final String? replyTo;

  @override
  String get relayType => 'message';

  @override
  bool get wantsPush => true;

  @override
  String get _kind => 'loc';

  @override
  Map<String, Object?> _fields() => {
        'id': id,
        'lat': latitude,
        'lon': longitude,
        'acc': accuracyMeters,
        'at': sentAt,
        'ttl': ttlSeconds,
        'r': replyTo,
      };
}

/// New text for one of the sender's own messages (within the edit window).
/// Travels as type `message` so it is kept as long as messages are, but
/// without a wake-up push.
final class EditPayload extends Payload {
  const EditPayload({required this.id, required this.body, required this.editedAt});

  final String id;
  final String body;

  /// Sender's clock at the moment of the edit.
  final int editedAt;

  @override
  String get relayType => 'message';

  @override
  String get _kind => 'edit';

  @override
  Map<String, Object?> _fields() => {'id': id, 'b': body, 'at': editedAt};
}

/// The sender's reaction to a message ([emoji] null = reaction removed).
/// Each person has at most one reaction per message.
final class ReactionPayload extends Payload {
  const ReactionPayload({required this.id, required this.emoji, required this.at});

  final String id;
  final String? emoji;
  final int at;

  @override
  String get relayType => 'receipt';

  @override
  String get _kind => 'react';

  @override
  Map<String, Object?> _fields() => {'id': id, 'e': emoji, 'at': at};
}

/// "Is typing": shown for a few seconds, never stored. Travels as type
/// `receipt` and expires on the server within a minute.
final class TypingPayload extends Payload {
  const TypingPayload({required this.at});

  final int at;

  @override
  String get relayType => 'receipt';

  @override
  String get _kind => 'typing';

  @override
  Map<String, Object?> _fields() => {'at': at};
}

/// The recipient opened these view-once photos (they are gone on their phone).
final class OpenedPayload extends Payload {
  const OpenedPayload({required this.ids});

  final List<String> ids;

  @override
  String get relayType => 'receipt';

  @override
  String get _kind => 'opened';

  @override
  Map<String, Object?> _fields() => {'ids': ids};
}

/// The sender's profile picture (or its removal), sent only to people they
/// chat with. Also tells the receiver to re-read the sender's username from
/// the directory, so a changed username shows up without being trusted from
/// the message itself.
final class ProfilePayload extends Payload {
  const ProfilePayload({required this.version, this.avatarBase64, this.displayName});

  final int version;

  /// Base64 JPEG (at most ~24 KB), or null when the picture was removed.
  final String? avatarBase64;

  /// The name the sender wants to be shown as (null = their username). It is
  /// self-chosen, so the app always shows the username next to it.
  final String? displayName;

  /// Travels as type `receipt`, so the server cannot tell profile updates
  /// apart from read receipts.
  @override
  String get relayType => 'receipt';

  @override
  String get _kind => 'profile';

  @override
  Map<String, Object?> _fields() => {'pv': version, 'a': avatarBase64, 'dn': displayName};
}

/// Delivery or read receipt for messages the recipient sent.
final class ReceiptPayload extends Payload {
  const ReceiptPayload({required this.ids, required this.read});

  final List<String> ids;
  final bool read;

  @override
  String get relayType => 'receipt';

  @override
  String get _kind => 'receipt';

  @override
  Map<String, Object?> _fields() => {'ids': ids, 'st': read ? 'read' : 'delivered'};
}

/// Relayed deletion of specific messages (timer expiry), sent by the author.
final class DeletePayload extends Payload {
  const DeletePayload({required this.ids});

  final List<String> ids;

  @override
  String get relayType => 'delete';

  @override
  String get _kind => 'delete';

  @override
  Map<String, Object?> _fields() => {'ids': ids};
}

/// Wipe command: delete the whole conversation (secondary-password unlock).
final class WipePayload extends Payload {
  const WipePayload({required this.before});

  /// Sender's clock at the moment of the wipe; anything sent up to this time
  /// that arrives later is dropped as well.
  final int before;

  @override
  String get relayType => 'delete';

  @override
  String get _kind => 'wipe';

  @override
  Map<String, Object?> _fields() => {'before': before};
}

/// Auto-delete timer change, made by either participant.
final class TimerPayload extends Payload {
  const TimerPayload({required this.seconds, required this.changedAt});

  final int? seconds;
  final int changedAt;

  @override
  String get relayType => 'timer_change';

  @override
  String get _kind => 'timer';

  @override
  Map<String, Object?> _fields() => {'ttl': seconds, 'at': changedAt};
}

/// Establishes (or repairs) an Olm session without user-visible content.
final class HelloPayload extends Payload {
  const HelloPayload();

  @override
  String get relayType => 'receipt';

  @override
  String get _kind => 'hello';

  @override
  Map<String, Object?> _fields() => const {};
}

/// Anything this version does not understand. Never encoded.
final class UnknownPayload extends Payload {
  const UnknownPayload();

  @override
  String get relayType => 'receipt';

  @override
  String get _kind => 'unknown';

  @override
  Map<String, Object?> _fields() => const {};
}

/// What travels in `relay.ciphertext`: an Olm message and its type
/// (0 = pre-key message that sets up a session, 1 = normal message).
class WireEnvelope {
  const WireEnvelope({required this.olmType, required this.body});

  final int olmType;
  final String body;

  String encode() => jsonEncode({'v': 1, 't': olmType, 'c': body});

  static WireEnvelope? tryParse(String raw) {
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, Object?>) return null;
      final t = map['t'];
      final c = map['c'];
      if (t is! int || (t != 0 && t != 1) || c is! String || c.isEmpty) return null;
      return WireEnvelope(olmType: t, body: c);
    } on FormatException {
      return null;
    }
  }
}
