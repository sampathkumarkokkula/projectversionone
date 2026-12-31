import 'dart:async';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;

import '../../data/local/app_database.dart';
import '../../data/media/image_processor.dart';
import '../../data/media/voice_recorder.dart';
import '../../data/platform/location_reader.dart';
import '../../domain/message_service.dart';
import '../../domain/models.dart';
import '../../domain/payload.dart' show MediaType;
import '../../domain/timer_policy.dart';
import '../providers.dart';
import '../search/search_screen.dart';
import '../util/format.dart';
import '../widgets/avatar.dart';
import '../widgets/common.dart';
import '../widgets/image_pick.dart';
import '../widgets/private_text_field.dart';
import 'attachments.dart';
import 'chat_info_screen.dart';
import 'emoji_picker.dart';
import 'message_bubble.dart';
import 'photo_viewer.dart';
import 'safety_actions.dart';
import 'timer_sheet.dart';
import 'voice_player.dart';

export 'message_bubble.dart' show messagePreview;

/// Quick reactions offered first when a message is long-pressed.
const List<String> quickReactions = ['❤️', '👍', '😂', '😮', '😢', '🙏'];

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key, required this.chatId, this.focusMessageId});

  final String chatId;

  /// Scroll to and highlight this message (from search).
  final String? focusMessageId;

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  /// At most one "typing" signal per this interval while typing.
  static const Duration _typingInterval = Duration(seconds: 5);

  final _composer = TextEditingController();
  final _composerFocus = FocusNode();
  final _scroll = ScrollController();
  final _focusKey = GlobalKey();
  final _recorder = VoiceRecorder();
  late final AppLifecycleListener _lifecycle;
  bool _sending = false;
  Message? _replyTo;
  Message? _editing;
  String? _highlightId;
  bool _focusPending = false;
  bool _hasText = false;
  DateTime? _lastTypingSent;
  bool _recording = false;
  bool _recordingFull = false;
  Timer? _recordTicker;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _markRead, onHide: _onHidden);
    _highlightId = widget.focusMessageId;
    _focusPending = widget.focusMessageId != null;
    _composer.addListener(_onComposerValue);
    WidgetsBinding.instance.addPostFrameCallback((_) => _markRead());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _recordTicker?.cancel();
    unawaited(_recorder.dispose());
    unawaited(VoicePlayback.instance.stop());
    _composer.removeListener(_onComposerValue);
    _composer.dispose();
    _composerFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Leaving the app: no recording or playback continues in the background.
  void _onHidden() {
    if (_recording) unawaited(_cancelRecording());
    unawaited(VoicePlayback.instance.stop());
  }

  void _onComposerValue() {
    final has = _composer.text.trim().isNotEmpty;
    if (has != _hasText) setState(() => _hasText = has);
  }

  /// Typed by the user (not set by the app): tell the peer, at most every
  /// few seconds.
  void _onTyped(String text) {
    if (text.trim().isEmpty || _editing != null) return;
    final now = DateTime.now();
    final last = _lastTypingSent;
    if (last != null && now.difference(last) < _typingInterval) return;
    _lastTypingSent = now;
    final services = ref.read(servicesProvider);
    unawaited(() async {
      try {
        if (await services.messages.sendTyping(widget.chatId)) unawaited(ref.read(runtimeProvider).syncNow());
      } on Object {
        // Best effort.
      }
    }());
  }

  /// Read receipts only while the chat is actually on screen.
  void _markRead() {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    final services = ref.read(servicesProvider);
    unawaited(() async {
      try {
        await services.messages.markRead(widget.chatId);
        unawaited(ref.read(runtimeProvider).syncNow());
      } on Object {
        // Retried the next time messages change.
      }
    }());
  }

  /// Runs a send action with the busy flag, session setup and error display.
  Future<void> _run(Future<void> Function() action) async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      // Needs the network only when no session exists yet (for example after
      // this phone got new keys); afterwards sending works offline.
      await ref.read(servicesProvider).sessions.ensure(widget.chatId);
      await action();
      unawaited(ref.read(runtimeProvider).syncNow());
    } on Object catch (e) {
      if (mounted) showSnack(context, describeError(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _send() async {
    final text = _composer.text.trim();
    if (text.isEmpty || _sending) return;
    if (text.length > MessageService.maxBodyLength) {
      showSnack(context, 'Messages can have at most ${MessageService.maxBodyLength} characters.');
      return;
    }
    final services = ref.read(servicesProvider);
    final editing = _editing;
    if (editing != null) {
      setState(() => _sending = true);
      try {
        await services.sessions.ensure(widget.chatId);
        await services.messages.editMessage(editing.id, text);
        _composer.clear();
        setState(() => _editing = null);
        unawaited(ref.read(runtimeProvider).syncNow());
      } on Object catch (e) {
        if (mounted) showSnack(context, describeError(e));
      } finally {
        if (mounted) setState(() => _sending = false);
      }
      return;
    }
    await _run(() async {
      await services.messages.sendText(widget.chatId, text, replyTo: _replyTo?.id);
      _composer.clear();
      _lastTypingSent = null;
      if (mounted) setState(() => _replyTo = null);
    });
  }

  Future<void> _attach(Chat chat) async {
    final choice = await showAttachSheet(context, allowViewOnce: !chat.isSavedMessages);
    if (choice == null || !mounted) return;
    switch (choice) {
      case AttachChoice.gallery:
        await _sendPhoto(source: ImageSource.gallery);
      case AttachChoice.camera:
        await _sendPhoto(source: ImageSource.camera);
      case AttachChoice.viewOnce:
        await _sendPhoto(viewOnce: true);
      case AttachChoice.file:
        await _sendFile();
      case AttachChoice.location:
        await _sendLocation();
    }
  }

  Future<void> _sendPhoto({ImageSource? source, bool viewOnce = false}) async {
    if (_sending) return;
    final Uint8List? raw;
    try {
      raw = source == null ? await pickImage(context) : await pickImageFrom(source);
    } on Object catch (e) {
      if (mounted) showSnack(context, describeError(e));
      return;
    }
    if (raw == null || !mounted) return;
    final ProcessedImage photo;
    try {
      photo = await ImageProcessor.preparePhoto(raw);
    } on Object catch (e) {
      if (mounted) showSnack(context, describeError(e));
      return;
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        contentPadding: const EdgeInsets.all(12),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: Image.memory(photo.bytes, fit: BoxFit.contain),
            ),
            if (viewOnce)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text(
                  'View once: it can be opened one time, then it is deleted. It is not kept on your phone. '
                  'Screenshots are blocked in BVM, but someone could still photograph the screen.',
                ),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(viewOnce ? 'Send view once' : 'Send'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      await ref.read(servicesProvider).messages.sendImage(
            widget.chatId,
            photo.bytes,
            width: photo.width,
            height: photo.height,
            replyTo: _replyTo?.id,
            viewOnce: viewOnce,
          );
      if (mounted) setState(() => _replyTo = null);
    });
  }

  Future<void> _sendFile() async {
    if (_sending) return;
    PlatformFile? picked;
    try {
      picked = await FilePicker.pickFile();
    } on Object {
      if (mounted) showSnack(context, 'Could not open the file picker.');
      return;
    }
    if (picked == null || !mounted) return;
    try {
      final size = picked.lengthSync() ?? await picked.length() ?? 0;
      if (size > MediaType.file.maxBytes) {
        if (mounted) showSnack(context, 'Files can be at most ${formatBytes(MediaType.file.maxBytes)}.');
        return;
      }
      final name = cleanFileName(picked.name);
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Send file?'),
          content: Text('$name\n${formatBytes(size)}'),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Send')),
          ],
        ),
      );
      if (confirmed != true) return;
      final bytes = await picked.readAsBytes();
      await _run(() async {
        await ref.read(servicesProvider).messages.sendFile(widget.chatId, bytes, name: name, replyTo: _replyTo?.id);
        if (mounted) setState(() => _replyTo = null);
      });
    } on Object catch (e) {
      if (mounted) showSnack(context, describeError(e));
    } finally {
      // The picker's copy in the app cache is not needed any more.
      unawaited(FilePicker.clearTemporaryFiles().catchError((Object _) {}));
    }
  }

  Future<void> _sendLocation() async {
    if (_sending) return;
    final navigator = Navigator.of(context);
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
              SizedBox(width: 16),
              Expanded(child: Text('Finding your location…')),
            ],
          ),
        ),
      ),
    ));
    GeoPoint point;
    try {
      point = await LocationReader.current();
      navigator.pop();
    } on LocationException catch (e) {
      navigator.pop();
      if (!mounted) return;
      if (e.problem == LocationProblem.deniedForever) {
        final open = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            content: Text(e.message),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('App settings')),
            ],
          ),
        );
        if (open == true) await LocationReader.openAppSettings();
      } else {
        showSnack(context, e.message);
      }
      return;
    } on Object {
      navigator.pop();
      if (mounted) showSnack(context, 'Could not find your location.');
      return;
    }
    if (!mounted) return;
    final accuracy = point.accuracyMeters;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Send your current location?'),
        content: Text(
          '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}'
          '${accuracy == null ? '' : ' (accurate to about $accuracy m)'}\n\n'
          'Only these coordinates are sent, end-to-end encrypted. No map is loaded.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Send')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      await ref.read(servicesProvider).messages.sendLocation(widget.chatId, point, replyTo: _replyTo?.id);
      if (mounted) setState(() => _replyTo = null);
    });
  }

  // ---------------------------------------------------------------------------
  // Voice messages
  // ---------------------------------------------------------------------------

  Future<void> _startRecording() async {
    if (_sending || _recording) return;
    try {
      if (!await _recorder.hasPermission()) {
        if (mounted) showSnack(context, 'BVM needs microphone access to record voice messages.');
        return;
      }
      await VoicePlayback.instance.stop();
      await _recorder.start();
    } on Object {
      if (mounted) showSnack(context, 'Could not start recording.');
      return;
    }
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _recording = true;
      _recordingFull = false;
    });
    _recordTicker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      if (_recorder.elapsed >= MessageService.maxVoiceDuration && !_recordingFull) {
        // Limit reached: stop and wait for Send or Cancel.
        unawaited(_finishRecording(send: false));
        return;
      }
      setState(() {});
    });
  }

  Future<void> _cancelRecording() async {
    _recordTicker?.cancel();
    await _recorder.cancel();
    _pendingClip = null;
    if (mounted) {
      setState(() {
        _recording = false;
        _recordingFull = false;
      });
    }
  }

  VoiceClip? _pendingClip;

  /// Stops the recording; sends it unless the time limit stopped it (then it
  /// waits for the user to tap Send).
  Future<void> _finishRecording({bool send = true}) async {
    _recordTicker?.cancel();
    var clip = _pendingClip;
    if (clip == null) {
      try {
        clip = await _recorder.stop();
      } on Object {
        clip = null;
      }
    }
    if (!send && clip != null) {
      _pendingClip = clip;
      if (mounted) setState(() => _recordingFull = true);
      return;
    }
    _pendingClip = null;
    if (mounted) {
      setState(() {
        _recording = false;
        _recordingFull = false;
      });
    }
    if (clip == null) {
      if (mounted) showSnack(context, 'Hold on a little longer: the recording was too short.');
      return;
    }
    final recorded = clip;
    await _run(() async {
      await ref.read(servicesProvider).messages.sendVoice(
            widget.chatId,
            recorded.bytes,
            durationMs: min(recorded.durationMs, MessageService.maxVoiceDuration.inMilliseconds),
            replyTo: _replyTo?.id,
          );
      if (mounted) setState(() => _replyTo = null);
    });
  }

  // ---------------------------------------------------------------------------
  // Message actions
  // ---------------------------------------------------------------------------

  void _startEdit(Message message) {
    setState(() {
      _editing = message;
      _replyTo = null;
    });
    _composer.value = TextEditingValue(
      text: message.body,
      selection: TextSelection.collapsed(offset: message.body.length),
    );
    _composerFocus.requestFocus();
  }

  void _cancelEdit() {
    _composer.clear();
    setState(() => _editing = null);
  }

  Future<void> _openViewOnce(Message message) async {
    final services = ref.read(servicesProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Open view-once photo?'),
        content: const Text('You can look at it only this one time. It is deleted when you open it.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Open')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final bytes = await services.messages.openViewOnce(message.id);
    unawaited(ref.read(runtimeProvider).syncNow());
    if (!mounted) return;
    if (bytes == null) {
      showSnack(context, 'This photo was already opened.');
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => PhotoViewer(bytes: bytes, title: 'View-once photo')),
    );
  }

  Future<void> _react(Message message, String? emoji) async {
    final services = ref.read(servicesProvider);
    try {
      await services.sessions.ensure(widget.chatId);
      await services.messages.react(message.id, emoji);
      unawaited(ref.read(runtimeProvider).syncNow());
    } on Object catch (e) {
      if (mounted) showSnack(context, describeError(e));
    }
  }

  Future<void> _forward(Message message) async {
    final target = await pickForwardTarget(context, ref);
    if (target == null || !mounted) return;
    final services = ref.read(servicesProvider);
    try {
      await services.sessions.ensure(target);
      await services.messages.forwardMessage(message.id, target);
      unawaited(ref.read(runtimeProvider).syncNow());
      if (mounted) showSnack(context, 'Forwarded.');
    } on Object catch (e) {
      if (mounted) showSnack(context, describeError(e));
    }
  }

  Future<void> _showActions(Message message, Chat chat, {required bool canSend, String? myReaction}) async {
    final kind = MessageKind.parse(message.kind);
    if (kind == MessageKind.system) {
      final delete = await showModalBottomSheet<bool>(
        context: context,
        builder: (sheetContext) => SafeArea(
          child: ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('Delete for me'),
            onTap: () => Navigator.of(sheetContext).pop(true),
          ),
        ),
      );
      if (delete == true) await ref.read(servicesProvider).messages.deleteForMe(message.id);
      return;
    }
    final services = ref.read(servicesProvider);
    final canEdit = canSend && services.messages.canEdit(message, chat);
    // A view-once photo, and media whose content is gone, cannot be forwarded.
    final hasContent = kind == MessageKind.text ||
        kind == MessageKind.location ||
        (!message.viewOnce && await services.db.mediaInfoOf(message.id) != null);
    if (!mounted) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canSend)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      for (final e in quickReactions)
                        InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: () => Navigator.of(sheetContext).pop('react:$e'),
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: e == myReaction
                                ? BoxDecoration(
                                    color: Theme.of(sheetContext).colorScheme.secondaryContainer,
                                    shape: BoxShape.circle,
                                  )
                                : null,
                            child: Text(e, style: const TextStyle(fontSize: 26)),
                          ),
                        ),
                      IconButton(
                        tooltip: 'More reactions',
                        icon: const Icon(Icons.add_reaction_outlined),
                        onPressed: () => Navigator.of(sheetContext).pop('react_more'),
                      ),
                    ],
                  ),
                ),
              if (canSend)
                ListTile(
                  leading: const Icon(Icons.reply),
                  title: const Text('Reply'),
                  onTap: () => Navigator.of(sheetContext).pop('reply'),
                ),
              if (canEdit)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Edit'),
                  onTap: () => Navigator.of(sheetContext).pop('edit'),
                ),
              if (kind == MessageKind.text)
                ListTile(
                  leading: const Icon(Icons.copy),
                  title: const Text('Copy text'),
                  onTap: () => Navigator.of(sheetContext).pop('copy'),
                ),
              if (hasContent)
                ListTile(
                  leading: const Icon(Icons.forward_outlined),
                  title: const Text('Forward'),
                  onTap: () => Navigator.of(sheetContext).pop('forward'),
                ),
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: const Text('Delete for me'),
                onTap: () => Navigator.of(sheetContext).pop('delete_me'),
              ),
              if (message.fromMe && !chat.blocked && !chat.isSavedMessages)
                ListTile(
                  leading: const Icon(Icons.delete_forever_outlined),
                  title: const Text('Delete for everyone'),
                  onTap: () => Navigator.of(sheetContext).pop('delete_all'),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action.startsWith('react:')) {
      final emoji = action.substring('react:'.length);
      // Tapping the current reaction again removes it.
      await _react(message, emoji == myReaction ? null : emoji);
      return;
    }
    switch (action) {
      case 'react_more':
        final emoji = await pickEmoji(context);
        if (emoji != null) await _react(message, emoji);
      case 'reply':
        setState(() {
          _replyTo = message;
          if (_editing != null) {
            _editing = null;
            _composer.clear();
          }
        });
      case 'edit':
        _startEdit(message);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: message.body));
        if (mounted) showSnack(context, 'Copied.');
      case 'forward':
        await _forward(message);
      case 'delete_me':
        await services.messages.deleteForMe(message.id);
        _forget(message.id);
      case 'delete_all':
        await services.messages.deleteForEveryone(message.id);
        _forget(message.id);
        unawaited(ref.read(runtimeProvider).syncNow());
    }
  }

  /// A deleted message is no longer replied to or edited.
  void _forget(String messageId) {
    if (!mounted) return;
    if (_replyTo?.id == messageId) setState(() => _replyTo = null);
    if (_editing?.id == messageId) _cancelEdit();
  }

  Future<void> _openSearch() async {
    final messageId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => SearchScreen(chatId: widget.chatId)),
    );
    if (messageId == null || !mounted) return;
    setState(() {
      _highlightId = messageId;
      _focusPending = true;
    });
  }

  /// Scrolls the reversed list until the highlighted bubble is built, then
  /// centres it. Item heights vary, so this probes with growing estimates.
  void _scrollToFocus(int index, [int attempt = 0]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final focusContext = _focusKey.currentContext;
      if (focusContext != null) {
        unawaited(Scrollable.ensureVisible(focusContext, alignment: 0.5, duration: const Duration(milliseconds: 250)));
        Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => _highlightId = null);
        });
        return;
      }
      if (attempt > 8 || !_scroll.hasClients) return;
      final estimate = index * 72.0 * (1 + attempt * 0.5);
      _scroll.jumpTo(min(estimate, _scroll.position.maxScrollExtent));
      _scrollToFocus(index, attempt + 1);
    });
  }

  @override
  Widget build(BuildContext context) {
    final chat = ref.watch(chatProvider(widget.chatId)).value;
    final messages = ref.watch(messagesProvider(widget.chatId));
    final reactions = ref.watch(reactionsProvider(widget.chatId)).value ?? const <String, List<Reaction>>{};
    final typing = ref.watch(typingProvider(widget.chatId)).value ?? false;
    final replaced = ref.watch(deviceReplacedProvider).value ?? false;
    ref.listen(messagesProvider(widget.chatId), (previous, next) {
      final rows = next.value;
      if (rows != null && rows.any((m) => !m.fromMe && m.status == MessageStatus.received.name)) {
        _markRead();
      }
    });
    final timer = chat?.timerSeconds;
    final blocked = chat?.blocked ?? false;
    final canSend = chat != null && !replaced && !blocked;
    final saved = chat?.isSavedMessages ?? false;
    final scheme = Theme.of(context).colorScheme;
    // The username always shows next to the self-chosen name, so a contact
    // cannot pass themselves off as someone else by picking their name.
    final subtitle = chat == null
        ? null
        : saved
            ? 'Notes · only on this phone'
            : typing && !blocked
                ? 'typing…'
                : [
                    '@${chat.peerUsername}',
                    if (blocked)
                      'Blocked'
                    else if (!chat.accepted)
                      'Message request'
                    else if (timer != null)
                      'Auto-delete: ${timerLabel(timer)}',
                  ].join(' · ');

    final rows = messages.value;
    if (_focusPending && rows != null && _highlightId != null) {
      _focusPending = false;
      final index = rows.indexWhere((m) => m.id == _highlightId);
      if (index >= 0) _scrollToFocus(index);
    }

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: chat == null
            ? null
            : InkWell(
                // Saved Messages has no other person: no info, safety number or blocking.
                onTap: saved
                    ? null
                    : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => ChatInfoScreen(chatId: chat.peerId)),
                        ),
                child: Row(
                  children: [
                    if (saved)
                      CircleAvatar(
                        radius: 18,
                        backgroundColor: scheme.primary,
                        foregroundColor: scheme.onPrimary,
                        child: const Icon(Icons.bookmark, size: 20),
                      )
                    else
                      AvatarCircle(ownerId: chat.peerId, name: chat.name, radius: 18, enlargeOnTap: true),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(chat.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          if (subtitle != null)
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                    color: typing && !saved && !blocked ? scheme.primary : null,
                                  ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
        actions: [
          if (canSend && !saved)
            IconButton(
              tooltip: 'Auto-delete timer',
              icon: Icon(timer == null ? Icons.timer_off_outlined : Icons.timer_outlined),
              onPressed: () => showTimerSheet(context, ref, chat),
            ),
          IconButton(tooltip: 'Search in chat', icon: const Icon(Icons.search), onPressed: _openSearch),
        ],
      ),
      body: Column(
        children: [
          if (chat != null && blocked)
            MaterialBanner(
              content: Text('You blocked ${chat.name}. They cannot send you messages.'),
              actions: [
                TextButton(onPressed: () => unblockWithConfirm(context, ref, chat), child: const Text('Unblock')),
              ],
            )
          else if (chat != null && chat.keyChangePending)
            MaterialBanner(
              leading: const Icon(Icons.gpp_maybe_outlined),
              content: Text(
                '${chat.name}\'s security code changed. Nothing is sent until you continue. '
                'If you did not expect this, compare the safety number in Chat info first.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => ChatInfoScreen(chatId: chat.peerId)),
                  ),
                  child: const Text('Chat info'),
                ),
                TextButton(
                  onPressed: () async {
                    await ref.read(servicesProvider).messages.confirmKeyChange(chat.peerId);
                    unawaited(ref.read(runtimeProvider).syncNow());
                  },
                  child: const Text('OK, continue'),
                ),
              ],
            )
          else if (chat != null && !chat.accepted)
            MaterialBanner(
              content: Text(
                '${chat.name} (@${chat.peerUsername}) is not in your chats. They won\'t see that you read their '
                'messages or your profile picture until you accept.',
              ),
              actions: [
                TextButton(onPressed: () => reportSpamWithConfirm(context, ref, chat), child: const Text('Report spam')),
                TextButton(onPressed: () => blockWithConfirm(context, ref, chat), child: const Text('Block')),
                TextButton(
                  onPressed: () => ref.read(servicesProvider).messages.acceptChat(chat.peerId),
                  child: const Text('Accept'),
                ),
              ],
            ),
          Expanded(
            child: messages.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) => const Center(child: Text('Could not load messages.')),
              data: (rows) {
                if (rows.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        saved
                            ? 'Your personal notes. Messages, photos and files you save here stay in this phone\'s '
                                'encrypted storage and are never sent to anyone, not even the server.'
                            : timer == null
                                ? 'Messages, photos, voice messages and files are end-to-end encrypted and stored '
                                    'only on your two phones.'
                                : 'New messages disappear ${timerLabel(timer)} after they are sent.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }
                final byId = {for (final m in rows) m.id: m};
                return ListView.builder(
                  controller: _scroll,
                  reverse: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  itemCount: rows.length,
                  itemBuilder: (context, i) {
                    final m = rows[i];
                    final highlighted = m.id == _highlightId;
                    final messageReactions = reactions[m.id] ?? const <Reaction>[];
                    final mine = messageReactions.where((r) => r.fromMe).firstOrNull?.emoji;
                    final bubble = MessageBubble(
                      key: highlighted ? _focusKey : ValueKey(m.id),
                      message: m,
                      peerName: chat?.name ?? '',
                      quoted: m.replyTo == null ? null : byId[m.replyTo],
                      hasQuote: m.replyTo != null,
                      highlighted: highlighted,
                      reactions: messageReactions,
                      onRemoveReaction: canSend ? () => _react(m, null) : null,
                      onOpenViewOnce: () => _openViewOnce(m),
                      onLongPress: chat == null
                          ? null
                          : () => _showActions(m, chat, canSend: canSend, myReaction: mine),
                    );
                    if (!canSend || m.kind == MessageKind.system.name) return bubble;
                    return _SwipeToReply(
                      key: ValueKey('swipe-${m.id}'),
                      onReply: () => setState(() {
                        _replyTo = m;
                        if (_editing != null) {
                          _editing = null;
                          _composer.clear();
                        }
                      }),
                      child: bubble,
                    );
                  },
                );
              },
            ),
          ),
          if (_editing != null && canSend)
            _ComposerBanner(
              title: 'Editing message',
              text: _editing!.body,
              icon: Icons.edit_outlined,
              onCancel: _cancelEdit,
            )
          else if (_replyTo != null && canSend)
            _ComposerBanner(
              title: 'Replying to ${_replyTo!.fromMe ? 'yourself' : chat.name}',
              text: messagePreview(_replyTo!),
              onCancel: () => setState(() => _replyTo = null),
            ),
          SafeArea(
            top: false,
            child: replaced
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Your account is active on another phone, so this phone cannot send messages.',
                      textAlign: TextAlign.center,
                    ),
                  )
                : !canSend
                    ? const SizedBox(height: 8)
                    : _recording
                        ? _RecordingBar(
                            elapsed: _pendingClip == null
                                ? _recorder.elapsed
                                : Duration(milliseconds: _pendingClip!.durationMs),
                            full: _recordingFull,
                            busy: _sending,
                            onCancel: _cancelRecording,
                            onSend: () => _finishRecording(),
                          )
                        : Padding(
                            padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                IconButton(
                                  tooltip: 'Attach a photo, file or location',
                                  onPressed: _sending || _editing != null ? null : () => _attach(chat),
                                  icon: const Icon(Icons.attach_file),
                                ),
                                Expanded(
                                  child: PrivateTextField(
                                    controller: _composer,
                                    focusNode: _composerFocus,
                                    minLines: 1,
                                    maxLines: 5,
                                    keyboardType: TextInputType.multiline,
                                    textCapitalization: TextCapitalization.sentences,
                                    onChanged: _onTyped,
                                    decoration: InputDecoration(
                                      hintText: 'Message',
                                      isDense: true,
                                      border: const OutlineInputBorder(
                                        borderRadius: BorderRadius.all(Radius.circular(24)),
                                      ),
                                      suffixIcon: IconButton(
                                        tooltip: 'Emoji',
                                        icon: const Icon(Icons.emoji_emotions_outlined),
                                        onPressed: () async {
                                          final emoji = await pickEmoji(context);
                                          if (emoji != null) insertAtCursor(_composer, emoji);
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                if (!_hasText && _editing == null)
                                  IconButton.filled(
                                    tooltip: 'Record a voice message',
                                    onPressed: _sending ? null : _startRecording,
                                    icon: const Icon(Icons.mic_none),
                                  )
                                else
                                  IconButton.filled(
                                    tooltip: _editing != null ? 'Save' : 'Send',
                                    onPressed: _sending ? null : _send,
                                    icon: _sending
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(strokeWidth: 2),
                                          )
                                        : Icon(_editing != null ? Icons.check : Icons.send),
                                  ),
                              ],
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}

/// Swipe a message to the right to reply to it (own and received messages).
/// The bubble follows the finger up to [_max] px; past [_trigger] a reply
/// icon fills in, the phone ticks once, and letting go starts the reply.
class _SwipeToReply extends StatefulWidget {
  const _SwipeToReply({super.key, required this.onReply, required this.child});

  final VoidCallback onReply;
  final Widget child;

  @override
  State<_SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<_SwipeToReply> with SingleTickerProviderStateMixin {
  static const double _trigger = 56;
  static const double _max = 80;

  late final AnimationController _back = AnimationController(vsync: this, duration: const Duration(milliseconds: 180))
    ..addListener(() => setState(() => _dx = _releaseDx * (1 - _back.value)));
  double _dx = 0;
  double _releaseDx = 0;
  bool _armed = false;

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails d) {
    if (_back.isAnimating) _back.stop();
    final next = (_dx + d.delta.dx).clamp(0.0, _max);
    final armed = next >= _trigger;
    if (armed && !_armed) unawaited(HapticFeedback.selectionClick());
    setState(() {
      _dx = next;
      _armed = armed;
    });
  }

  void _end([DragEndDetails? _]) {
    if (_armed) widget.onReply();
    _armed = false;
    _releaseDx = _dx;
    unawaited(_back.forward(from: 0));
  }

  @override
  Widget build(BuildContext context) {
    final progress = (_dx / _trigger).clamp(0.0, 1.0);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: _end,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (_dx > 0)
            Positioned(
              left: 4,
              child: Opacity(
                opacity: progress,
                child: Transform.scale(
                  scale: 0.6 + 0.4 * progress,
                  child: Icon(Icons.reply, color: Theme.of(context).colorScheme.primary),
                ),
              ),
            ),
          Transform.translate(offset: Offset(_dx, 0), child: widget.child),
        ],
      ),
    );
  }
}

/// The strip above the composer while replying to or editing a message.
class _ComposerBanner extends StatelessWidget {
  const _ComposerBanner({required this.title, required this.text, required this.onCancel, this.icon});

  final String title;
  final String text;
  final IconData? icon;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      child: Row(
        children: [
          if (icon != null) ...[Icon(icon, size: 18, color: scheme.primary), const SizedBox(width: 8)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.primary)),
                Text(text.replaceAll('\n', ' '), maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close), onPressed: onCancel),
        ],
      ),
    );
  }
}

/// Shown instead of the composer while a voice message is recorded.
class _RecordingBar extends StatelessWidget {
  const _RecordingBar({
    required this.elapsed,
    required this.full,
    required this.busy,
    required this.onCancel,
    required this.onSend,
  });

  final Duration elapsed;
  final bool full;
  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Delete recording',
            onPressed: busy ? null : onCancel,
            icon: Icon(Icons.delete_outline, color: scheme.error),
          ),
          Icon(Icons.fiber_manual_record, color: full ? scheme.outline : scheme.error, size: 14),
          const SizedBox(width: 8),
          Text(formatDuration(elapsed), style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              full ? 'Limit of ${MessageService.maxVoiceDuration.inMinutes} minutes reached' : 'Recording…',
              style: Theme.of(context).textTheme.bodySmall,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton.filled(
            tooltip: 'Send voice message',
            onPressed: busy ? null : onSend,
            icon: busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.send),
          ),
        ],
      ),
    );
  }
}
