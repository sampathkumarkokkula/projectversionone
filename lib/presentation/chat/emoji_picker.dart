import 'package:flutter/material.dart';

/// A small, built-in set of emojis (no extra package, nothing downloaded).
/// They are ordinary Unicode characters, so they travel end-to-end encrypted
/// like any other text.
const Map<String, List<String>> emojiGroups = {
  'Smileys': [
    '😀', '😃', '😄', '😁', '😆', '😅', '😂', '🤣', '😊', '🙂', '😉', '😍',
    '🥰', '😘', '😋', '😜', '🤪', '😎', '🤩', '🥳', '😏', '😌', '😴', '🤗',
    '🤔', '🤫', '🤭', '😶', '😐', '🙄', '😬', '😇',
  ],
  'Feelings': [
    '😢', '😭', '😔', '😞', '😟', '😕', '🥺', '😳', '😱', '😨', '😰', '😤',
    '😠', '😡', '🤯', '🥵', '🥶', '🤒', '🤧', '😷', '🤢', '😵', '🫠', '🥹',
  ],
  'Hearts': ['❤️', '🧡', '💛', '💚', '💙', '💜', '🖤', '🤍', '💔', '💕', '💖', '💯'],
  'Hands': ['👍', '👎', '👌', '✌️', '🤞', '👏', '🙌', '🙏', '🤝', '💪', '👋', '🫶'],
  'Other': ['🔥', '✨', '🎉', '🎂', '🎁', '☕', '🍕', '⭐', '🌙', '☀️', '🌧️', '🔒'],
};

/// Opens the emoji sheet; returns the chosen emoji or null.
Future<String?> pickEmoji(BuildContext context) => showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: 320,
          child: DefaultTabController(
            length: emojiGroups.length,
            child: Column(
              children: [
                TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [for (final name in emojiGroups.keys) Tab(text: name)],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      for (final emojis in emojiGroups.values)
                        GridView.extent(
                          maxCrossAxisExtent: 48,
                          padding: const EdgeInsets.all(8),
                          children: [
                            for (final e in emojis)
                              InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => Navigator.of(sheetContext).pop(e),
                                child: Center(child: Text(e, style: const TextStyle(fontSize: 26))),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

/// Inserts [text] at the cursor of [controller] (or replaces the selection).
void insertAtCursor(TextEditingController controller, String text) {
  final value = controller.value;
  final selection = value.selection;
  final start = selection.isValid ? selection.start : value.text.length;
  final end = selection.isValid ? selection.end : value.text.length;
  final next = value.text.replaceRange(start, end, text);
  controller.value = value.copyWith(
    text: next,
    selection: TextSelection.collapsed(offset: start + text.length),
    composing: TextRange.empty,
  );
}

/// True for a short message made only of emojis (shown larger in the chat).
bool isEmojiOnly(String text) {
  final t = text.trim();
  if (t.isEmpty || t.runes.length > 12) return false;
  return RegExp(r'^(?:\p{Extended_Pictographic}|\p{Emoji_Component}|\u200D|\uFE0F|\s)+$', unicode: true)
          .hasMatch(t) &&
      RegExp(r'\p{Extended_Pictographic}', unicode: true).hasMatch(t) &&
      !RegExp(r'[0-9#*]', unicode: true).hasMatch(t);
}
