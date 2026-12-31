import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/local/app_database.dart';
import '../../data/platform/file_opener.dart';
import '../../domain/models.dart';
import '../providers.dart';
import '../widgets/avatar.dart';
import '../widgets/common.dart';

/// What the attach button offers.
enum AttachChoice { gallery, camera, viewOnce, file, location }

Future<AttachChoice?> showAttachSheet(BuildContext context, {required bool allowViewOnce}) =>
    showModalBottomSheet<AttachChoice>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        Widget item(AttachChoice choice, IconData icon, String title, [String? subtitle]) => ListTile(
              leading: Icon(icon),
              title: Text(title),
              subtitle: subtitle == null ? null : Text(subtitle),
              onTap: () => Navigator.of(sheetContext).pop(choice),
            );
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              item(AttachChoice.gallery, Icons.photo_library_outlined, 'Photo from gallery'),
              item(AttachChoice.camera, Icons.photo_camera_outlined, 'Take a photo'),
              if (allowViewOnce)
                item(
                  AttachChoice.viewOnce,
                  Icons.looks_one_outlined,
                  'View-once photo',
                  'Can be opened once, then it is gone. Not kept on your phone.',
                ),
              item(AttachChoice.file, Icons.attach_file, 'File', 'PDF, documents and other files up to 5 MB'),
              item(AttachChoice.location, Icons.location_on_outlined, 'Location', 'Your current location, once'),
            ],
          ),
        );
      },
    );

/// "1.4 MB", "820 KB".
String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  if (bytes >= 1024) return '${(bytes / 1024).round()} KB';
  return '$bytes B';
}

/// "0:42", "4:05".
String formatDuration(Duration d) {
  final seconds = d.inSeconds;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

IconData fileIcon(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.pdf')) return Icons.picture_as_pdf_outlined;
  if (RegExp(r'\.(docx?|odt|rtf|txt)$').hasMatch(lower)) return Icons.description_outlined;
  if (RegExp(r'\.(xlsx?|ods|csv)$').hasMatch(lower)) return Icons.table_chart_outlined;
  if (RegExp(r'\.(pptx?|odp)$').hasMatch(lower)) return Icons.slideshow_outlined;
  if (RegExp(r'\.(zip|7z|rar)$').hasMatch(lower)) return Icons.folder_zip_outlined;
  return Icons.insert_drive_file_outlined;
}

/// Tap on a file message: open it in another app or save a copy.
Future<void> openOrSaveFile(BuildContext context, WidgetRef ref, Message message) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.open_in_new),
            title: const Text('Open'),
            subtitle: const Text('In another app on this phone'),
            onTap: () => Navigator.of(sheetContext).pop('open'),
          ),
          ListTile(
            leading: const Icon(Icons.download_outlined),
            title: const Text('Save to phone'),
            subtitle: const Text('The saved copy is not encrypted by BVM'),
            onTap: () => Navigator.of(sheetContext).pop('save'),
          ),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  final item = await ref.read(servicesProvider).db.mediaOf(message.id);
  if (!context.mounted) return;
  if (item == null) {
    showSnack(context, 'This file is no longer on this phone.');
    return;
  }
  final name = item.name ?? message.body;
  try {
    if (action == 'open') {
      final opened = await FileOpener.open(item.bytes, name: name, mime: mimeForFileName(name));
      if (!opened && context.mounted) {
        showSnack(context, 'No app on this phone can open this file. Save it to your phone instead.');
      }
    } else {
      final saved = await FilePicker.saveFile(
        fileName: name,
        bytes: item.bytes,
        mimeType: mimeForFileName(name),
      );
      if (saved != null && context.mounted) showSnack(context, 'Saved.');
    }
  } on Object {
    if (context.mounted) showSnack(context, 'Could not ${action == 'open' ? 'open' : 'save'} the file.');
  }
}

/// Opens a maps app at [point] (nothing is loaded inside BVM). Without a
/// maps app, the browser shows it on OpenStreetMap.
Future<void> openInMaps(BuildContext context, GeoPoint point) async {
  final lat = point.latitude.toStringAsFixed(6);
  final lon = point.longitude.toStringAsFixed(6);
  try {
    if (await launchUrl(Uri.parse('geo:$lat,$lon?q=$lat,$lon'), mode: LaunchMode.externalApplication)) return;
  } on Object {
    // No maps app; try the browser.
  }
  try {
    final web = Uri.https('www.openstreetmap.org', '/', {'mlat': lat, 'mlon': lon});
    if (await launchUrl(web.replace(fragment: 'map=17/$lat/$lon'), mode: LaunchMode.externalApplication)) return;
  } on Object {
    // Fall through.
  }
  if (context.mounted) showSnack(context, 'No maps app or browser found.');
}

/// Lets the user pick the chat to forward a message to.
Future<String?> pickForwardTarget(BuildContext context, WidgetRef ref) {
  final chats = [
    for (final s in ref.read(chatSummariesProvider).value ?? const <ChatSummary>[])
      if (s.chat.accepted && !s.chat.blocked && !s.chat.keyChangePending) s.chat,
  ];
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(sheetContext).size.height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Forward to', style: Theme.of(sheetContext).textTheme.titleMedium),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final chat in chats)
                    ListTile(
                      leading: chat.isSavedMessages
                          ? CircleAvatar(
                              backgroundColor: Theme.of(sheetContext).colorScheme.primary,
                              foregroundColor: Theme.of(sheetContext).colorScheme.onPrimary,
                              child: const Icon(Icons.bookmark),
                            )
                          : AvatarCircle(ownerId: chat.peerId, name: chat.name),
                      title: Text(chat.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: chat.isSavedMessages ? null : Text('@${chat.peerUsername}'),
                      onTap: () => Navigator.of(sheetContext).pop(chat.peerId),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
