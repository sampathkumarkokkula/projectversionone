import 'dart:typed_data';

/// Largest photo side accepted from other people. BVM itself sends at most
/// 1600 px; the limit stops "decode bombs" (a small file that declares a
/// huge image and exhausts memory when shown).
const int maxPhotoSide = 4096;
const int maxPhotoPixels = 16 * 1024 * 1024;

/// Largest profile picture side accepted (BVM sends 256 px).
const int maxAvatarSide = 1024;

/// Width and height from the JPEG frame header (SOFn), without decoding the
/// image. Null when the bytes are not a well-formed JPEG header.
({int width, int height})? jpegDimensions(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  var i = 2;
  while (i + 3 < b.length) {
    if (b[i] != 0xFF) return null;
    var marker = b[i + 1];
    // Fill bytes before a marker.
    while (marker == 0xFF && i + 2 < b.length) {
      i++;
      marker = b[i + 1];
    }
    i += 2;
    // Markers without a length field.
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) continue;
    // End of image or start of scan before any frame header.
    if (marker == 0xD9 || marker == 0xDA) return null;
    if (i + 1 >= b.length) return null;
    final length = (b[i] << 8) | b[i + 1];
    if (length < 2) return null;
    final isFrame = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
    if (isFrame) {
      if (i + 6 >= b.length) return null;
      final height = (b[i + 3] << 8) | b[i + 4];
      final width = (b[i + 5] << 8) | b[i + 6];
      return (width: width, height: height);
    }
    i += length;
  }
  return null;
}

/// True when [jpeg] declares a size BVM is willing to decode.
bool jpegWithinLimits(Uint8List jpeg, {int maxSide = maxPhotoSide, int maxPixels = maxPhotoPixels}) {
  final d = jpegDimensions(jpeg);
  if (d == null || d.width <= 0 || d.height <= 0) return false;
  return d.width <= maxSide && d.height <= maxSide && d.width * d.height <= maxPixels;
}
