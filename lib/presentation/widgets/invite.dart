import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/env.dart';
import '../providers.dart';

/// Opens the phone's share sheet with an invitation: the own username and,
/// when configured, the download link (INVITE_URL or the website). Nothing
/// is sent by BVM itself and no contacts are read.
Future<void> inviteFriend(WidgetRef ref) async {
  final username = ref.read(usernameProvider).value;
  final link = Env.inviteUri;
  final text = [
    'Let\'s chat on BVM, a private 1-to-1 messenger: end-to-end encrypted, and our chats stay only on our two phones.',
    if (username != null && username.isNotEmpty) 'Find me there as @$username.',
    if (link != null) 'Get BVM: $link',
  ].join(' ');
  await SharePlus.instance.share(ShareParams(text: text, subject: 'Chat with me on BVM'));
}
