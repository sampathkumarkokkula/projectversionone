import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';

/// Round profile picture, or the first letter of [name] when there is none.
///
/// With [enlargeOnTap], tapping a picture opens it full screen (nothing
/// happens when there is no picture).
class AvatarCircle extends ConsumerWidget {
  const AvatarCircle({
    super.key,
    required this.ownerId,
    required this.name,
    this.radius = 20,
    this.enlargeOnTap = false,
  });

  /// A peer's user id, or `selfAvatarId`.
  final String ownerId;
  final String name;
  final double radius;
  final bool enlargeOnTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final bytes = ref.watch(avatarProvider(ownerId)).value;
    final cache = (radius * 2 * MediaQuery.of(context).devicePixelRatio).round();
    final circle = CircleAvatar(
      radius: radius,
      backgroundColor: scheme.primaryContainer,
      foregroundColor: scheme.onPrimaryContainer,
      foregroundImage: bytes == null ? null : ResizeImage(MemoryImage(bytes), width: cache, height: cache),
      child: Text(
        name.isEmpty ? '?' : name[0].toUpperCase(),
        style: TextStyle(fontSize: radius * 0.8),
      ),
    );
    if (!enlargeOnTap || bytes == null) return circle;
    return Semantics(
      button: true,
      label: 'View profile picture of $name',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => showEnlargedAvatar(context, ref, ownerId: ownerId, title: name),
        child: circle,
      ),
    );
  }
}

/// Full-screen profile picture with pinch-zoom. Like chat photos, there is no
/// save or share, and screenshots stay blocked.
Future<void> showEnlargedAvatar(
  BuildContext context,
  WidgetRef ref, {
  required String ownerId,
  required String title,
}) async {
  final bytes = ref.read(avatarProvider(ownerId)).value;
  if (bytes == null) return;
  await Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (context, animation, _) => FadeTransition(
        opacity: animation,
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(title, overflow: TextOverflow.ellipsis),
          ),
          body: GestureDetector(
            // Tap outside the picture (or swipe down) to close.
            onTap: () => Navigator.of(context).maybePop(),
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) > 300) Navigator.of(context).maybePop();
            },
            child: Center(
              child: InteractiveViewer(
                maxScale: 4,
                child: AspectRatio(
                  aspectRatio: 1,
                  child: Image(
                    image: ResizeImage(MemoryImage(bytes), width: 1024, height: 1024, policy: ResizeImagePolicy.fit),
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
