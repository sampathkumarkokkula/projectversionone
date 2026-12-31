import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/platform/file_opener.dart';
import '../domain/models.dart';
import 'chat/voice_player.dart';
import 'providers.dart';

enum AppPhase { onboarding, locked, unlocked, deleted, signedOut }

@immutable
class SessionState {
  const SessionState(this.phase, [this.mode = UnlockMode.normal]);

  final AppPhase phase;

  /// Which password unlocked this session. Kept in memory only and never
  /// shown anywhere.
  final UnlockMode mode;
}

final sessionProvider = NotifierProvider<SessionController, SessionState>(SessionController.new);

/// App lock state: password on every launch, 60-second grace period when
/// switching apps, no biometrics.
class SessionController extends Notifier<SessionState> {
  static const Duration gracePeriod = Duration(seconds: 60);

  /// Monotonic: changing the phone's clock cannot extend the grace period.
  final Stopwatch _away = Stopwatch();
  bool _hidden = false;
  Timer? _graceTimer;

  @override
  SessionState build() {
    ref.onDispose(() => _graceTimer?.cancel());
    final setUp = ref.watch(setupCompleteProvider);
    return SessionState(setUp ? AppPhase.locked : AppPhase.onboarding);
  }

  /// Verifies the password. A secondary-password unlock first wipes every
  /// selected chat (and queues wipe commands to the peers), then unlocks
  /// exactly like the main password: same screens, same timing, no message.
  Future<UnlockResult> unlock(String password) async {
    final services = ref.read(servicesProvider);
    final result = await services.lock.attemptUnlock(password);
    switch (result) {
      case UnlockResult.normal:
        state = const SessionState(AppPhase.unlocked, UnlockMode.normal);
      case UnlockResult.duress:
        try {
          // Only the fast part waits: the chat looks empty at once, the
          // rows are deleted right after (same unlock time as normal).
          await services.wipe.duressHide();
        } on Object {
          // Never reveal the protected chats. A failed wipe looks exactly like
          // a mistyped password, so the next attempt simply tries again.
          return UnlockResult.invalid;
        }
        state = const SessionState(AppPhase.unlocked, UnlockMode.duress);
      case UnlockResult.invalid:
        return result;
    }
    unawaited(services.wipe.purgeHidden());
    unawaited(services.wipe.ensureDecoySelection());
    unawaited(services.account.ensureSavedMessages());
    unawaited(ref.read(runtimeProvider).syncNow());
    // Android 13+: ask once for permission to show new-message alerts.
    unawaited(services.notifications.requestPermission());
    // Installs from before account backups: derive this slot's backup key.
    unawaited(services.backup.onUnlocked(password, state.mode));
    return result;
  }

  /// Registration or new-device sign-in finished. [mode] is duress when a
  /// backup was restored with the secondary password.
  void finishOnboarding({UnlockMode mode = UnlockMode.normal}) {
    state = SessionState(AppPhase.unlocked, mode);
    unawaited(ref.read(servicesProvider).account.ensureSavedMessages());
    unawaited(ref.read(runtimeProvider).start());
    unawaited(ref.read(servicesProvider).notifications.requestPermission());
  }

  /// Password reset finished: new passwords are set. The reset signed this
  /// phone in again, so the runtime restarts its server connection.
  void finishPasswordReset() {
    state = const SessionState(AppPhase.unlocked, UnlockMode.normal);
    unawaited(ref.read(servicesProvider).account.ensureSavedMessages());
    unawaited(ref.read(runtimeProvider).restart());
  }

  void lock() {
    _graceTimer?.cancel();
    if (state.phase == AppPhase.unlocked) state = const SessionState(AppPhase.locked);
    // Nothing from the chats stays playing or lying around while locked.
    unawaited(VoicePlayback.instance.stop());
    unawaited(FileOpener.clear());
  }

  /// The account and all local data are gone; only "close the app" remains.
  void markDeleted() {
    _graceTimer?.cancel();
    state = const SessionState(AppPhase.deleted);
  }

  /// Signed out and this phone erased; reopening BVM starts at sign-in.
  void markSignedOut() {
    _graceTimer?.cancel();
    state = const SessionState(AppPhase.signedOut);
  }

  void appHidden() {
    _away
      ..reset()
      ..start();
    _hidden = true;
    _graceTimer?.cancel();
    if (state.phase == AppPhase.unlocked) _graceTimer = Timer(gracePeriod, lock);
  }

  void appShown() {
    _graceTimer?.cancel();
    if (!_hidden) return;
    _hidden = false;
    _away.stop();
    if (_away.elapsed >= gracePeriod) lock();
  }
}
