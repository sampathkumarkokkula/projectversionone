import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/app_database.dart';
import '../../domain/wipe_service.dart';
import '../providers.dart';
import '../session_controller.dart';
import '../widgets/avatar.dart';
import '../widgets/common.dart';

/// Which chats the secondary password erases. Looks and behaves the same in
/// every session; see WipeService for what a secondary-password session sees.
/// The free version allows [WipeService.freeEraseLimit] chat(s).
class EraseChatsScreen extends ConsumerStatefulWidget {
  const EraseChatsScreen({super.key});

  @override
  ConsumerState<EraseChatsScreen> createState() => _EraseChatsScreenState();
}

class _EraseChatsScreenState extends ConsumerState<EraseChatsScreen> {
  Set<String>? _selected;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final selected = await ref.read(servicesProvider).wipe.selectedChats(ref.read(sessionProvider).mode);
    if (mounted) setState(() => _selected = selected);
  }

  Future<void> _toggle(String peerId, bool selected, Map<String, String> names) async {
    final replaced = await ref
        .read(servicesProvider)
        .wipe
        .setSelected(peerId, selected: selected, mode: ref.read(sessionProvider).mode);
    if (!mounted) return;
    setState(() {
      _selected!.removeAll(replaced);
      selected ? _selected!.add(peerId) : _selected!.remove(peerId);
    });
    if (replaced.isNotEmpty) {
      final previous = replaced.map((id) => names[id] ?? 'the previous chat').join(', ');
      showSnack(context, 'The free version erases one chat. $previous is no longer selected.');
    }
    // The selection is part of the encrypted account backup.
    unawaited(ref.read(runtimeProvider).syncNow());
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    final chats = ref.watch(chatSummariesProvider).value;
    final names = <String, String>{
      if (chats != null)
        for (final s in chats) s.chat.peerId: s.chat.name,
    };
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Chats erased by secondary password')),
      body: selected == null || chats == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Text(
                    'When BVM is unlocked with the secondary password, every message and photo of the '
                    'chat selected here is deleted from this phone and from the other person\'s phone. '
                    'The chat stays in the list, empty. Other chats are not touched.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(
                    'Free version: you can select one chat. Selecting another one replaces it. '
                    'Protecting more chats, and Saved Messages, will come with a paid plan.',
                    style: text.bodySmall,
                  ),
                ),
                // Saved Messages is listed but locked: erasing your own notes
                // will come with the paid plan.
                CheckboxListTile(
                  enabled: false,
                  value: false,
                  onChanged: null,
                  secondary: CircleAvatar(
                    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: const Icon(Icons.bookmark_outline),
                  ),
                  title: const Text(savedMessagesTitle),
                  subtitle: const Row(
                    children: [
                      Icon(Icons.lock_outline, size: 14),
                      SizedBox(width: 4),
                      Flexible(child: Text('Needs BVM Plus (coming soon)')),
                    ],
                  ),
                ),
                if (chats.every((s) => s.chat.isSavedMessages))
                  const Padding(padding: EdgeInsets.all(16), child: Text('No chats yet.')),
                for (final summary in chats.where((s) => !s.chat.isSavedMessages))
                  CheckboxListTile(
                    secondary: AvatarCircle(ownerId: summary.chat.avatarOwnerId, name: summary.chat.name),
                    title: Text(summary.chat.name),
                    subtitle: Text('@${summary.chat.peerUsername}'),
                    value: selected.contains(summary.chat.peerId),
                    onChanged: (v) => _toggle(summary.chat.peerId, v ?? false, names),
                  ),
              ],
            ),
    );
  }
}
