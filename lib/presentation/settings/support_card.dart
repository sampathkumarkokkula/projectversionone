import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/env.dart';
import '../widgets/common.dart';

/// "Support BVM": an invitation to donate, shown in Settings.
///
/// Google Play treats a tip as a peer-to-peer payment (no Play billing) only
/// when all of it goes to the developer and it unlocks nothing. So this card
/// only opens the donation page in the browser; the app never asks whether
/// someone donated and treats everyone the same.
class SupportCard extends StatelessWidget {
  const SupportCard({super.key});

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
                    'Keep BVM private and ad-free',
                    style: text.titleMedium?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'BVM is made by one person. There are no ads, no trackers, and your data is never sold, '
              'so the servers that carry your messages are paid for by people like you. '
              'If BVM keeps a conversation of yours safe, a cup of chai for the developer keeps it running.',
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
                      icon: const Icon(Icons.favorite_outline),
                      label: const Text('Buy me a chai'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
