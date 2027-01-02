import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/env.dart';
import '../widgets/common.dart';

/// "Support BVM": an invitation to donate, shown in Settings of the website
/// APK only ([Env.donationsAllowed]).
///
/// Google Play's payments policy exempts only tax-exempt donations from Play
/// billing, and apps have been removed over donation buttons, so the Play
/// build shows nothing here. The card only opens the donation page in the
/// browser; the app never asks whether someone donated and treats everyone
/// the same.
class SupportCard extends StatelessWidget {
  const SupportCard({super.key});

  /// Whether this build shows the card at all.
  static bool get visible => Env.donationsAllowed;

  Future<void> _open(BuildContext context, Uri uri) async {
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && context.mounted) showSnack(context, 'No browser found to open the page.');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final uri = Env.donationUri;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.local_cafe_outlined, color: scheme.onSecondaryContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Help keep BVM running',
                    style: text.titleMedium?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'BVM is built by a single developer, created to bring real end-to-end encryption to '
              'everyday conversations. There are no ads and no trackers, and your data is never sold, '
              'so the servers that carry your messages are paid for by the people who use it. '
              'If BVM keeps your conversations private, buying the developer a coffee helps keep it running.',
              style: text.bodyMedium?.copyWith(color: scheme.onSecondaryContainer),
            ),
            const SizedBox(height: 4),
            Text(
              'Optional, any amount. It unlocks nothing: everyone gets the same app.',
              style: text.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: uri == null
                  ? Text(
                      'Donations open soon. Telling a friend about BVM helps too.',
                      style: text.labelMedium?.copyWith(color: scheme.onSecondaryContainer),
                    )
                  : FilledButton.icon(
                      onPressed: () => _open(context, uri),
                      icon: const Icon(Icons.local_cafe_outlined),
                      label: const Text('Buy me a coffee'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
