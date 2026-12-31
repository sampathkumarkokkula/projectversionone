import 'dart:typed_data';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/app_runtime.dart';
import '../app/app_services.dart';
import '../data/local/app_database.dart';
import '../domain/message_service.dart';

/// Riverpod is the single state manager: compile-time-safe dependency
/// injection plus reactive streams, no BuildContext needed, and every
/// provider can be overridden in tests.
final servicesProvider = Provider<AppServices>(
  (ref) => throw StateError('servicesProvider must be overridden at start-up'),
);

/// Whether the account was fully set up when the app started.
final setupCompleteProvider = Provider<bool>((ref) => false);

final runtimeProvider = Provider<AppRuntime>((ref) {
  final runtime = AppRuntime(ref.watch(servicesProvider));
  ref.onDispose(runtime.stop);
  return runtime;
});

final chatSummariesProvider = StreamProvider<List<ChatSummary>>(
  (ref) => ref.watch(servicesProvider).db.watchChatSummaries(),
);

final chatProvider = StreamProvider.autoDispose.family<Chat?, String>(
  (ref, chatId) => ref.watch(servicesProvider).db.watchChat(chatId),
);

final messagesProvider = StreamProvider.autoDispose.family<List<Message>, String>((ref, chatId) {
  final services = ref.watch(servicesProvider);
  return services.db.watchMessages(chatId, now: services.clock.nowMs);
});

/// Own username; updates after a change.
final usernameProvider = StreamProvider<String?>(
  (ref) => ref.watch(servicesProvider).db.watchValue('self.username'),
);

/// KeyValues key of the chosen app theme ('light', 'dark' or 'system').
const String themeModeKey = 'ui.theme';

/// The app theme. Light unless the user picked another one in Settings.
final themeModeProvider = StreamProvider<ThemeMode>(
  (ref) => ref.watch(servicesProvider).db.watchValue(themeModeKey).map(parseThemeMode),
);

ThemeMode parseThemeMode(String? value) => switch (value) {
      'dark' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => ThemeMode.light,
    };

/// Own display name (null = none set).
final displayNameProvider = StreamProvider<String?>(
  (ref) => ref.watch(servicesProvider).db.watchValue(selfDisplayNameKey),
);

/// Profile picture bytes of a peer (their user id) or of this user
/// ([selfAvatarId]); null when there is none.
final avatarProvider = StreamProvider.autoDispose.family<Uint8List?, String>(
  (ref, ownerId) => ref.watch(servicesProvider).db.watchAvatar(ownerId),
);

/// JPEG of a photo message.
final mediaProvider = FutureProvider.autoDispose.family<MediaItem?, String>(
  (ref, messageId) => ref.watch(servicesProvider).db.mediaOf(messageId),
);

/// Size, name and length of a voice or file message (without its bytes).
final mediaInfoProvider = FutureProvider.autoDispose.family<MediaInfo?, String>(
  (ref, messageId) => ref.watch(servicesProvider).db.mediaInfoOf(messageId),
);

/// Emoji reactions in a chat, by message id.
final reactionsProvider = StreamProvider.autoDispose.family<Map<String, List<Reaction>>, String>(
  (ref, chatId) => ref.watch(servicesProvider).db.watchReactions(chatId),
);

/// Whether the peer of a chat is typing right now.
final typingProvider = StreamProvider.autoDispose.family<bool, String>(
  (ref, chatId) => ref.watch(servicesProvider).messages.typing.watch(chatId),
);

/// Settings > Privacy > Typing indicator (on unless turned off).
final typingEnabledProvider = StreamProvider<bool>(
  (ref) => ref.watch(servicesProvider).db.watchValue(MessageService.typingSettingKey).map((v) => v != '0'),
);

/// True once the server reported that the account moved to another phone.
final deviceReplacedProvider = StreamProvider<bool>(
  (ref) => ref.watch(servicesProvider).account.watchDeviceReplaced(),
);
