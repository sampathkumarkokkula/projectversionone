/// Outcome of checking a typed password against the two local verifiers.
enum UnlockResult {
  /// Main password: normal unlock.
  normal,

  /// Secondary (duress) password: unlock that looks identical, but wipes
  /// every chat that has an auto-delete timer (here and on the peer's phone).
  duress,

  /// Neither verifier matched.
  invalid,
}

/// Which password the current (in-memory only) session was unlocked with.
enum UnlockMode { normal, duress }

/// Kind of a locally stored chat item. Everything except [system] is a chat
/// message from one of the two people.
enum MessageKind {
  text,
  image,
  voice,
  file,
  location,
  system;

  static MessageKind parse(String value) =>
      MessageKind.values.firstWhere((k) => k.name == value, orElse: () => MessageKind.system);
}

/// A shared location. Stored as the body of a location message:
/// "latitude,longitude[,accuracy in metres]".
class GeoPoint {
  const GeoPoint(this.latitude, this.longitude, [this.accuracyMeters]);

  final double latitude;
  final double longitude;
  final int? accuracyMeters;

  bool get isValid =>
      latitude.isFinite && longitude.isFinite && latitude.abs() <= 90 && longitude.abs() <= 180;

  String encode() => [
        latitude.toStringAsFixed(6),
        longitude.toStringAsFixed(6),
        if (accuracyMeters != null) '$accuracyMeters',
      ].join(',');

  static GeoPoint? parse(String value) {
    final parts = value.split(',');
    if (parts.length < 2 || parts.length > 3) return null;
    final lat = double.tryParse(parts[0]);
    final lon = double.tryParse(parts[1]);
    if (lat == null || lon == null) return null;
    final point = GeoPoint(lat, lon, parts.length == 3 ? int.tryParse(parts[2]) : null);
    return point.isValid ? point : null;
  }
}

/// Names of every [MessageKind] that is a chat message (not a notice).
final List<String> contentKinds = [
  for (final k in MessageKind.values)
    if (k != MessageKind.system) k.name,
];

/// Delivery state.
///
/// Outgoing: pending -> sent -> delivered -> read (or failed).
/// Incoming: received -> read.
enum MessageStatus { pending, sent, delivered, read, received, failed }

extension MessageStatusRank on MessageStatus {
  /// Ordering used so a late "delivered" receipt never downgrades "read".
  int get rank => switch (this) {
        MessageStatus.pending => 0,
        MessageStatus.failed => 0,
        MessageStatus.sent => 1,
        MessageStatus.delivered => 2,
        MessageStatus.received => 2,
        MessageStatus.read => 3,
      };
}

MessageStatus parseStatus(String value) => MessageStatus.values.firstWhere(
      (s) => s.name == value,
      orElse: () => MessageStatus.pending,
    );

/// Public directory entry of another user, as returned by the server.
class PeerKeys {
  const PeerKeys({
    required this.userId,
    required this.username,
    required this.identityKey,
    required this.signingKey,
  });

  final String userId;
  final String username;

  /// Curve25519 identity key (base64).
  final String identityKey;

  /// Ed25519 identity key (base64).
  final String signingKey;
}

/// A one-time key (or the fallback key) handed out by the server.
class ClaimedKey {
  const ClaimedKey({
    required this.keyId,
    required this.publicKey,
    required this.signature,
    required this.isFallback,
  });

  final String keyId;
  final String publicKey;
  final String signature;
  final bool isFallback;
}

/// A public key signed with this device's Ed25519 identity key.
class SignedKey {
  const SignedKey({required this.id, required this.key, required this.signature});

  final String id;
  final String key;
  final String signature;

  Map<String, String> toJson() => {'id': id, 'key': key, 'sig': signature};
}

/// Public key material to publish for this device.
class KeyUpload {
  const KeyUpload({
    required this.identityKey,
    required this.signingKey,
    required this.oneTimeKeys,
    this.fallbackKey,
  });

  final String identityKey;
  final String signingKey;
  final List<SignedKey> oneTimeKeys;
  final SignedKey? fallbackKey;
}

/// The signed-key message format shared by uploader and claimer.
String signedKeyMessage(String publicKey) => 'bvm-key-v1:$publicKey';
