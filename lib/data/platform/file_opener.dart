import 'package:flutter/services.dart';

/// Opens a received file in another app (PDF viewer, office app, ...) via
/// MainActivity. The decrypted copy is written to BVM's private cache only
/// for that, behind a content URI that only the chosen app may read; the
/// copies are deleted when BVM starts and whenever it locks.
abstract final class FileOpener {
  static const MethodChannel _channel = MethodChannel('bvm/files');

  /// False when no installed app can open this kind of file.
  static Future<bool> open(Uint8List bytes, {required String name, required String mime}) async =>
      await _channel.invokeMethod<bool>('open', {'bytes': bytes, 'name': name, 'mime': mime}) ?? false;

  /// Deletes every copy made by [open]. Never throws.
  static Future<void> clear() async {
    try {
      await _channel.invokeMethod<void>('clear');
    } on Object {
      // Not on Android, or nothing to delete.
    }
  }
}

/// MIME type for opening a file, from its extension only: what the sender
/// claims is never used to pick the app that opens it.
String mimeForFileName(String name) {
  final dot = name.lastIndexOf('.');
  final ext = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  return _mimeByExtension[ext] ?? 'application/octet-stream';
}

const Map<String, String> _mimeByExtension = {
  'pdf': 'application/pdf',
  'txt': 'text/plain',
  'csv': 'text/csv',
  'rtf': 'application/rtf',
  'doc': 'application/msword',
  'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'odt': 'application/vnd.oasis.opendocument.text',
  'ods': 'application/vnd.oasis.opendocument.spreadsheet',
  'odp': 'application/vnd.oasis.opendocument.presentation',
  'epub': 'application/epub+zip',
  'zip': 'application/zip',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'heic': 'image/heic',
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'ogg': 'audio/ogg',
  'wav': 'audio/wav',
  'mp4': 'video/mp4',
  'json': 'application/json',
  'vcf': 'text/vcard',
  'ics': 'text/calendar',
};
