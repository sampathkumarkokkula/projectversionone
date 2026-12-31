import 'dart:async';

/// Who is typing right now. Kept in memory only: a "typing" signal is shown
/// for [showFor] and then forgotten, and nothing about it is ever stored.
class TypingTracker {
  static const Duration showFor = Duration(seconds: 6);

  final Map<String, Timer> _timers = {};
  final StreamController<String> _changes = StreamController<String>.broadcast();

  bool isTyping(String chatId) => _timers.containsKey(chatId);

  /// Emits whether [chatId]'s peer is typing, now and on every change.
  Stream<bool> watch(String chatId) async* {
    yield isTyping(chatId);
    yield* _changes.stream.where((id) => id == chatId).map((_) => isTyping(chatId));
  }

  void typing(String chatId) {
    _timers.remove(chatId)?.cancel();
    _timers[chatId] = Timer(showFor, () {
      _timers.remove(chatId);
      _changes.add(chatId);
    });
    _changes.add(chatId);
  }

  /// A message from the peer arrived: they stopped typing.
  void clear(String chatId) {
    final timer = _timers.remove(chatId);
    if (timer == null) return;
    timer.cancel();
    _changes.add(chatId);
  }
}
