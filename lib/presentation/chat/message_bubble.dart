import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/app_database.dart';
import '../../domain/models.dart';
import '../providers.dart';
import '../util/format.dart';
import 'attachments.dart';
import 'emoji_picker.dart';
import 'photo_viewer.dart';
import 'voice_player.dart';

/// Short text describing a message, for quotes and lists.
String messagePreview(Message m) => switch (MessageKind.parse(m.kind)) {
      MessageKind.image => m.viewOnce ? 'View-once photo' : 'Photo',
      MessageKind.voice => 'Voice message',
      MessageKind.file => 'File: ${m.body}',
      MessageKind.location => 'Location',
      _ => m.body.replaceAll('\n', ' '),
    };

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.peerName,
    required this.quoted,
    required this.hasQuote,
    required this.highlighted,
    required this.onLongPress,
    this.reactions = const [],
    this.onRemoveReaction,
    this.onOpenViewOnce,
  });

  final Message message;
  final String peerName;

  /// The replied-to message, if it still exists on this phone.
  final Message? quoted;
  final bool hasQuote;
  final bool highlighted;
  final VoidCallback? onLongPress;
  final List<Reaction> reactions;

  /// Tapping the own reaction removes it.
  final VoidCallback? onRemoveReaction;
  final VoidCallback? onOpenViewOnce;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final kind = MessageKind.parse(message.kind);
    if (kind == MessageKind.system) {
      return GestureDetector(
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(message.body, textAlign: TextAlign.center, style: text.labelMedium),
            ),
          ),
        ),
      );
    }
    final mine = message.fromMe;
    final status = parseStatus(message.status);
    final meta = <Widget>[
      if (message.expiresAt != null) Icon(Icons.timer_outlined, size: 12, color: scheme.outline),
      if (message.editedAt != null) Text('edited', style: text.labelSmall?.copyWith(color: scheme.outline)),
      Text(formatClock(context, message.sentAt), style: text.labelSmall?.copyWith(color: scheme.outline)),
      if (mine) StatusIcon(status: status),
    ];
    final isPhoto = kind == MessageKind.image && !message.viewOnce;
    final background = highlighted
        ? scheme.tertiaryContainer
        : mine
            ? scheme.primaryContainer
            : scheme.surfaceContainerHigh;
    final Widget content = switch (kind) {
      MessageKind.image when message.viewOnce => _ViewOnceTile(message: message, onOpen: onOpenViewOnce),
      MessageKind.image => _PhotoThumbnail(messageId: message.id),
      MessageKind.voice => _VoiceTile(messageId: message.id),
      MessageKind.file => _FileTile(message: message),
      MessageKind.location => _LocationTile(message: message),
      _ => Align(
          alignment: Alignment.centerLeft,
          child: Text(
            message.body,
            // A few emojis on their own are shown big.
            style: isEmojiOnly(message.body) ? const TextStyle(fontSize: 36, height: 1.2) : null,
          ),
        ),
    };
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        child: Column(
          crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onLongPress: onLongPress,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                margin: EdgeInsets.only(top: 3, bottom: reactions.isEmpty ? 3 : 0),
                padding: EdgeInsets.fromLTRB(isPhoto ? 4 : 12, isPhoto ? 4 : 8, isPhoto ? 4 : 12, 6),
                decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(16)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasQuote) _Quote(quoted: quoted, peerName: peerName),
                    content,
                    const SizedBox(height: 2),
                    Padding(
                      padding: EdgeInsets.only(right: isPhoto ? 6 : 0),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [for (final w in meta) Padding(padding: const EdgeInsets.only(left: 4), child: w)],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (reactions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 3, left: 6, right: 6),
                child: Wrap(
                  spacing: 4,
                  children: [
                    for (final r in reactions)
                      Semantics(
                        label: r.fromMe ? 'Your reaction ${r.emoji}, tap to remove' : '$peerName reacted ${r.emoji}',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: r.fromMe ? onRemoveReaction : null,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: r.fromMe ? scheme.secondaryContainer : scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: scheme.surface, width: 1.5),
                            ),
                            child: Text(r.emoji, style: const TextStyle(fontSize: 16)),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Quote extends StatelessWidget {
  const _Quote({required this.quoted, required this.peerName});

  final Message? quoted;
  final String peerName;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final q = quoted;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      child: q == null
          ? Text('Message no longer available', style: TextStyle(fontStyle: FontStyle.italic, color: scheme.outline))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  q.fromMe ? 'You' : peerName,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.primary),
                ),
                Text(messagePreview(q), maxLines: 2, overflow: TextOverflow.ellipsis),
              ],
            ),
    );
  }
}

class _PhotoThumbnail extends ConsumerWidget {
  const _PhotoThumbnail({required this.messageId});

  final String messageId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = ref.watch(mediaProvider(messageId)).value;
    const width = 240.0;
    if (media == null) {
      return const SizedBox(width: width, height: 180, child: Center(child: Icon(Icons.image_outlined)));
    }
    final height = (width * media.height / max(media.width, 1)).clamp(80.0, 360.0);
    final cacheWidth = (width * MediaQuery.of(context).devicePixelRatio).round();
    return GestureDetector(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => PhotoViewer(bytes: media.bytes)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.memory(media.bytes, width: width, height: height, fit: BoxFit.cover, cacheWidth: cacheWidth),
      ),
    );
  }
}

/// A view-once photo: never previewed. The recipient taps to open it once;
/// the sender only sees whether it was opened.
class _ViewOnceTile extends StatelessWidget {
  const _ViewOnceTile({required this.message, required this.onOpen});

  final Message message;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final opened = message.openedAt != null;
    final canOpen = !message.fromMe && !opened && onOpen != null;
    final label = opened
        ? 'Opened'
        : message.fromMe
            ? 'View-once photo'
            : 'Tap to view once';
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: canOpen ? onOpen : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(opened ? Icons.check_circle_outline : Icons.looks_one_outlined,
                color: opened ? scheme.outline : scheme.primary),
            const SizedBox(width: 8),
            Text(
              label,
              style: opened ? TextStyle(color: scheme.outline, fontStyle: FontStyle.italic) : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _VoiceTile extends ConsumerWidget {
  const _VoiceTile({required this.messageId});

  final String messageId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(mediaInfoProvider(messageId)).value;
    final playback = VoicePlayback.instance;
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 230,
      child: ListenableBuilder(
        listenable: playback,
        builder: (context, _) {
          final playing = playback.isPlaying(messageId);
          final total = playback.durationOf(messageId) ?? Duration(milliseconds: info?.durationMs ?? 0);
          final position = playback.positionOf(messageId);
          final fraction = total.inMilliseconds <= 0
              ? 0.0
              : (position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
          return Row(
            children: [
              IconButton(
                tooltip: playing ? 'Pause' : 'Play voice message',
                icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, size: 36, color: scheme.primary),
                onPressed: info == null
                    ? null
                    : () => playback.toggle(
                          messageId,
                          () async => (await ref.read(servicesProvider).db.mediaOf(messageId))?.bytes,
                        ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        overlayShape: SliderComponentShape.noOverlay,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      ),
                      child: Slider(
                        value: fraction,
                        onChanged: playback.isCurrent(messageId)
                            ? (v) => playback.seek(messageId, total * v)
                            : null,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      formatDuration(playback.isCurrent(messageId) ? position : total),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FileTile extends ConsumerWidget {
  const _FileTile({required this.message});

  final Message message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(mediaInfoProvider(message.id)).value;
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: info == null ? null : () => openOrSaveFile(context, ref, message),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
              child: Icon(fileIcon(message.body)),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(message.body, maxLines: 2, overflow: TextOverflow.ellipsis),
                  Text(
                    info == null ? 'No longer on this phone' : formatBytes(info.size),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.outline),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocationTile extends StatelessWidget {
  const _LocationTile({required this.message});

  final Message message;

  @override
  Widget build(BuildContext context) {
    final point = GeoPoint.parse(message.body);
    final scheme = Theme.of(context).colorScheme;
    if (point == null) return const Text('Location');
    final accuracy = point.accuracyMeters;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.location_on, color: scheme.primary),
            const SizedBox(width: 6),
            Text(message.fromMe ? 'Your location' : 'Location', style: Theme.of(context).textTheme.titleSmall),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}'
          '${accuracy == null ? '' : '  ·  ±$accuracy m'}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        TextButton.icon(
          style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
          onPressed: () => openInMaps(context, point),
          icon: const Icon(Icons.map_outlined, size: 18),
          label: const Text('Open in maps'),
        ),
      ],
    );
  }
}

class StatusIcon extends StatelessWidget {
  const StatusIcon({super.key, required this.status});

  final MessageStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (IconData icon, Color color, String label) = switch (status) {
      MessageStatus.pending => (Icons.schedule, scheme.outline, 'Waiting to send'),
      MessageStatus.sent => (Icons.check, scheme.outline, 'Sent'),
      MessageStatus.delivered => (Icons.done_all, scheme.outline, 'Delivered'),
      MessageStatus.read => (Icons.done_all, scheme.primary, 'Read'),
      MessageStatus.failed => (Icons.error_outline, scheme.error, 'Not delivered'),
      MessageStatus.received => (Icons.check, scheme.outline, 'Received'),
    };
    return Semantics(label: label, child: Icon(icon, size: 14, color: color));
  }
}
