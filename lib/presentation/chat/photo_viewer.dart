import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Full-screen photo with pinch-zoom. There is deliberately no "save" or
/// "share": photos stay inside BVM's encrypted storage (and screenshots are
/// blocked).
class PhotoViewer extends StatelessWidget {
  const PhotoViewer({super.key, required this.bytes, this.title});

  final Uint8List bytes;

  /// Shown in the app bar (for example for a view-once photo).
  final String? title;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: title == null ? null : Text(title!),
      ),
      body: Center(
        child: InteractiveViewer(
          maxScale: 5,
          // Decoded at most 2048 px wide/high, whatever the file declares
          // (audit M10: no memory blow-up from a crafted picture).
          child: Image(
            image: ResizeImage(MemoryImage(bytes), width: 2048, height: 2048, policy: ResizeImagePolicy.fit),
            fit: BoxFit.contain,
          ),
        ),
      ),
    );
  }
}
