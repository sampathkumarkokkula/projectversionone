import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/account_service.dart';
import '../../data/local/app_database.dart';
import '../chat/chat_screen.dart';
import '../chats/new_chat_screen.dart';
import '../providers.dart';
import '../util/format.dart';
import '../widgets/avatar.dart';
import '../widgets/private_text_field.dart';

/// Searches text messages on this phone (never on a server). With [chatId]
/// the search is limited to that chat and picking a result returns its id to
/// the chat screen; otherwise it searches all chats and opens the result.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.chatId});

  final String? chatId;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _query = TextEditingController();
  Timer? _debounce;
  List<SearchHit> _hits = const [];
  String _searched = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => unawaited(_search(value.trim())));
  }

  Future<void> _search(String q) async {
    if (q.isEmpty) {
      setState(() {
        _hits = const [];
        _searched = '';
      });
      return;
    }
    final services = ref.read(servicesProvider);
    final hits = await services.db.searchMessages(q, chatId: widget.chatId, now: services.clock.nowMs());
    if (!mounted || _query.text.trim() != q) return;
    setState(() {
      _hits = hits;
      _searched = q;
    });
  }

  /// Chats whose name or username contains [q] (all-chats search only).
  List<Chat> _people(List<ChatSummary>? chats, String q) {
    if (widget.chatId != null || q.isEmpty || chats == null) return const [];
    final needle = q.toLowerCase().replaceFirst('@', '');
    if (needle.isEmpty) return const [];
    return [
      for (final s in chats)
        if (s.chat.name.toLowerCase().contains(needle) ||
            (!s.chat.isSavedMessages && s.chat.peerUsername.contains(needle)))
          s.chat,
    ];
  }

  /// A valid username nobody in the list has: offer to start a chat with it.
  /// The directory is only asked when the user taps (exact match, rate limited).
  String? _newUsername(List<Chat> people, String q) {
    if (widget.chatId != null) return null;
    final name = AccountService.normalizeUsername(q.replaceFirst('@', ''));
    if (!AccountService.usernamePattern.hasMatch(name)) return null;
    if (people.any((c) => !c.isSavedMessages && c.peerUsername == name)) return null;
    return name;
  }

  void _open(SearchHit hit) {
    if (widget.chatId != null) {
      Navigator.of(context).pop(hit.message.id);
      return;
    }
    unawaited(Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ChatScreen(chatId: hit.chat.peerId, focusMessageId: hit.message.id)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final people = _people(ref.watch(chatSummariesProvider).value, _searched);
    final newUsername = _searched.isEmpty ? null : _newUsername(people, _searched);
    final peopleTiles = <Widget>[
      if (people.isNotEmpty || newUsername != null) const _Section('People'),
      for (final chat in people)
        ListTile(
          leading: AvatarCircle(ownerId: chat.avatarOwnerId, name: chat.name),
          title: Text(chat.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: chat.isSavedMessages ? const Text('Your notes') : Text('@${chat.peerUsername}'),
          onTap: () => unawaited(Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => ChatScreen(chatId: chat.peerId)),
          )),
        ),
      if (newUsername != null)
        ListTile(
          leading: CircleAvatar(
            backgroundColor: scheme.primaryContainer,
            foregroundColor: scheme.onPrimaryContainer,
            child: const Icon(Icons.person_search_outlined),
          ),
          title: Text('Find @$newUsername'),
          subtitle: const Text('Start a chat if someone has exactly this username'),
          onTap: () => unawaited(Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => NewChatScreen(initialUsername: newUsername)),
          )),
        ),
      if (_hits.isNotEmpty && (people.isNotEmpty || newUsername != null)) const _Section('Messages'),
    ];
    return Scaffold(
      appBar: AppBar(
        title: PrivateTextField(
          controller: _query,
          autofocus: true,
          onChanged: _onChanged,
          textInputAction: TextInputAction.search,
          onSubmitted: (v) => unawaited(_search(v.trim())),
          decoration: InputDecoration(
            hintText: widget.chatId == null ? 'Search people and messages' : 'Search in this chat',
            border: InputBorder.none,
          ),
        ),
      ),
      body: _searched.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  widget.chatId == null
                      ? 'Find a chat by name or @username, or search your messages. '
                          'Runs only on this phone; photos are not searched.'
                      : 'Search runs only on this phone. Photos are not searched.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : _hits.isEmpty && peopleTiles.isEmpty
              ? Center(child: Text('Nothing matches "$_searched".'))
              : ListView.separated(
                  itemCount: peopleTiles.length + _hits.length,
                  separatorBuilder: (_, i) =>
                      i < peopleTiles.length ? const SizedBox.shrink() : const Divider(height: 1, indent: 72),
                  itemBuilder: (context, index) {
                    if (index < peopleTiles.length) return peopleTiles[index];
                    final hit = _hits[index - peopleTiles.length];
                    return ListTile(
                      leading: AvatarCircle(ownerId: hit.chat.avatarOwnerId, name: hit.chat.name),
                      title: Text(
                        hit.message.fromMe && !hit.chat.isSavedMessages
                            ? 'You → ${hit.chat.name}'
                            : hit.chat.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: _Highlighted(text: hit.message.body, query: _searched, color: scheme.primary),
                      trailing: Text(formatListTime(context, hit.message.localAt),
                          style: Theme.of(context).textTheme.labelSmall),
                      onTap: () => _open(hit),
                    );
                  },
                ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.labelLarge),
      );
}

/// The message text with every occurrence of [query] in bold, trimmed so the
/// first match is visible.
class _Highlighted extends StatelessWidget {
  const _Highlighted({required this.text, required this.query, required this.color});

  final String text;
  final String query;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final flat = text.replaceAll('\n', ' ');
    final lower = flat.toLowerCase();
    final q = query.toLowerCase();
    var start = lower.indexOf(q);
    var shown = flat;
    if (start > 30) {
      shown = '…${flat.substring(start - 20)}';
    }
    final shownLower = shown.toLowerCase();
    final spans = <TextSpan>[];
    var i = 0;
    while (true) {
      start = shownLower.indexOf(q, i);
      if (start < 0 || q.isEmpty) {
        spans.add(TextSpan(text: shown.substring(i)));
        break;
      }
      if (start > i) spans.add(TextSpan(text: shown.substring(i, start)));
      spans.add(TextSpan(
        text: shown.substring(start, start + q.length),
        style: TextStyle(fontWeight: FontWeight.bold, color: color),
      ));
      i = start + q.length;
    }
    return Text.rich(TextSpan(children: spans), maxLines: 2, overflow: TextOverflow.ellipsis);
  }
}
