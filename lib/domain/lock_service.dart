import 'dart:convert';
import 'dart:math';

import '../core/clock.dart';
import '../core/ids.dart';
import 'models.dart';
import 'ports.dart';

class PasswordPolicyException implements Exception {
  const PasswordPolicyException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Notified whenever a password slot changes, so the account backup key for
/// that slot can follow ([password] null = slot holds a random decoy).
abstract interface class SlotKeyListener {
  Future<void> slotChanged(PasswordSlot slot, String? password);
}

/// [main] unlocks normally. [secondary] and [tertiary] unlock in duress
/// mode. [tertiary] is the "secondary password" of a duress session: a
/// coercer who sets one inside a duress session gets a password that behaves
/// exactly like a real secondary password, and never touches [main].
enum PasswordSlot { main, secondary, tertiary }

/// Monotonic time that survives clock changes (Android elapsedRealtime) plus
/// an id of the current boot. Null when unavailable (tests, other platforms).
abstract interface class UptimeClock {
  Future<({int elapsedMs, String boot})?> now();
}

/// The local app lock: a main password and an optional secondary (duress)
/// password, verified offline against Argon2id verifiers in the encrypted
/// database. The server knows nothing about either.
///
/// Three verifier slots always exist (main, secondary, tertiary). Slots
/// without a password hold the verifier of a random 256-bit password nobody
/// knows, so the stored data looks the same either way. Every unlock attempt
/// and every settings change computes all three hashes, so main, secondary
/// and wrong passwords cost the same time in both kinds of session.
///
/// Settings act on what the person holding the phone believes are "the"
/// passwords, and give identical answers in a normal and a duress session:
///
/// | session  | "Change password" writes | "Secondary password" writes |
/// |----------|--------------------------|-----------------------------|
/// | normal   | main                     | secondary                   |
/// | duress   | the slot that unlocked   | the other duress slot       |
///
/// A duress session can therefore never change or reveal the main password.
class LockService {
  LockService({required this.settings, required this.hasher, required this.clock, this.slotKeys, this.uptime});

  final LocalSettings settings;
  final PasswordHasher hasher;
  final Clock clock;
  final SlotKeyListener? slotKeys;
  final UptimeClock? uptime;

  static const int minLength = 10;
  static const int maxLength = 128;

  static const _main = 'lock.main';
  static const _secondary = 'lock.secondary';
  static const _tertiary = 'lock.tertiary';
  static const _failures = 'lock.failures';
  static const _until = 'lock.until';
  static const _uptimeUntil = 'lock.until.up';

  static const _slotKeysByIndex = [_main, _secondary, _tertiary];

  /// Failed attempts allowed before a growing wait (30 s, 60 s, 120 s, ...).
  static const int freeAttempts = 5;

  Future<bool> isConfigured() async =>
      await settings.read(_main) != null && await settings.read(_secondary) != null;

  static void validate(String password) {
    if (password.length < minLength) {
      throw const PasswordPolicyException('Use at least $minLength characters.');
    }
    if (password.length > maxLength) {
      throw const PasswordPolicyException('Use at most $maxLength characters.');
    }
    if (password.runes.toSet().length < 4) {
      throw const PasswordPolicyException('Use a less repetitive password.');
    }
  }

  static String _decoy() => base64Encode(secureRandomBytes(32));

  static PasswordSlot _slot(int index) => PasswordSlot.values[index];

  /// Sets both passwords (registration and the "forgot password" reset).
  Future<void> configure({required String main, String? secondary}) async {
    validate(main);
    final String secondarySecret;
    if (secondary != null && secondary.isNotEmpty) {
      validate(secondary);
      if (secondary == main) {
        throw const PasswordPolicyException('The secondary password must differ from the main password.');
      }
      secondarySecret = secondary;
    } else {
      secondarySecret = _decoy();
    }
    final verifiers = await Future.wait([
      hasher.hash(main),
      hasher.hash(secondarySecret),
      hasher.hash(_decoy()),
    ]);
    await settings.write(_main, verifiers[0]);
    await settings.write(_secondary, verifiers[1]);
    await settings.write(_tertiary, verifiers[2]);
    await _clearFailures();
    await slotKeys?.slotChanged(PasswordSlot.main, main);
    await slotKeys?.slotChanged(PasswordSlot.secondary, identical(secondarySecret, secondary) ? secondary : null);
    await slotKeys?.slotChanged(PasswordSlot.tertiary, null);
  }

  /// All three verifiers, for the encrypted account backup.
  Future<({String main, String secondary, String tertiary})?> exportVerifiers() async {
    final main = await settings.read(_main);
    final secondary = await settings.read(_secondary);
    if (main == null || secondary == null) return null;
    return (main: main, secondary: secondary, tertiary: await _ensureTertiary());
  }

  /// Restores the verifiers from the account backup on a new phone. The
  /// tertiary slot starts as a decoy.
  Future<void> importVerifiers({required String main, required String secondary}) async {
    if (!main.startsWith(r'$argon2id$') || !secondary.startsWith(r'$argon2id$')) {
      throw const FormatException('invalid verifier');
    }
    await settings.write(_main, main);
    await settings.write(_secondary, secondary);
    await settings.write(_tertiary, await hasher.hash(_decoy()));
    await _clearFailures();
  }

  /// Installs from before the tertiary slot get a decoy verifier.
  Future<String> _ensureTertiary() async {
    final existing = await settings.read(_tertiary);
    if (existing != null) return existing;
    final decoy = await hasher.hash(_decoy());
    await settings.write(_tertiary, decoy);
    return decoy;
  }

  /// Index of the slot [password] opens (0 main, 1 secondary, 2 tertiary)
  /// or -1. Always evaluates all three verifiers.
  Future<int> _match(String password) async {
    final main = await settings.read(_main);
    final secondary = await settings.read(_secondary);
    final tertiary = await _ensureTertiary();
    if (main == null || secondary == null) return -1;
    final matches = await Future.wait([
      hasher.verify(main, password),
      hasher.verify(secondary, password),
      hasher.verify(tertiary, password),
    ]);
    return matches.indexOf(true);
  }

  static UnlockResult _resultOf(int slot) => switch (slot) {
        0 => UnlockResult.normal,
        1 || 2 => UnlockResult.duress,
        _ => UnlockResult.invalid,
      };

  /// Checks [password] against all slots. Always evaluates all three.
  Future<UnlockResult> verify(String password) async => _resultOf(await _match(password));

  /// Lock-screen entry point: applies attempt throttling around [verify].
  Future<UnlockResult> attemptUnlock(String password) async {
    if (await remainingLockout() > Duration.zero) return UnlockResult.invalid;
    final result = await verify(password);
    if (result == UnlockResult.invalid) {
      await _registerFailure();
    } else {
      await _clearFailures();
    }
    return result;
  }

  /// Uses monotonic time when available, so changing the phone's clock does
  /// not shorten (or stretch) the wait. After a reboot the wait starts over.
  Future<Duration> remainingLockout() async {
    final up = await uptime?.now();
    final raw = await settings.read(_uptimeUntil);
    if (up != null && raw != null) {
      final parts = raw.split('|');
      if (parts.length == 3) {
        final until = int.tryParse(parts[1]) ?? 0;
        final wait = int.tryParse(parts[2]) ?? 0;
        if (parts[0] != up.boot) {
          await settings.write(_uptimeUntil, '${up.boot}|${up.elapsedMs + wait}|$wait');
          return Duration(milliseconds: wait);
        }
        final left = until - up.elapsedMs;
        return left > 0 ? Duration(milliseconds: min(left, wait)) : Duration.zero;
      }
    }
    final until = int.tryParse(await settings.read(_until) ?? '') ?? 0;
    final left = until - clock.nowMs();
    return left > 0 ? Duration(milliseconds: left) : Duration.zero;
  }

  Future<void> _registerFailure() async {
    final failures = (int.tryParse(await settings.read(_failures) ?? '') ?? 0) + 1;
    await settings.write(_failures, '$failures');
    if (failures >= freeAttempts) {
      final waitMs = 30 * (1 << min(failures - freeAttempts, 10)) * 1000;
      await settings.write(_until, '${clock.nowMs() + waitMs}');
      final up = await uptime?.now();
      if (up != null) await settings.write(_uptimeUntil, '${up.boot}|${up.elapsedMs + waitMs}|$waitMs');
    }
  }

  Future<void> _clearFailures() async {
    await settings.remove(_failures);
    await settings.remove(_until);
    await settings.remove(_uptimeUntil);
  }

  static bool _opensSession(UnlockMode mode, int slot) =>
      mode == UnlockMode.normal ? slot == 0 : slot == 1 || slot == 2;

  /// The slot the session's "other" password lives in: secondary for a normal
  /// session, the other duress slot for a duress session.
  static int _otherSlot(UnlockMode mode, int own) => mode == UnlockMode.normal ? 1 : 3 - own;

  Future<void> _write(int slot, String? secret) async {
    await settings.write(_slotKeysByIndex[slot], await hasher.hash(secret ?? _decoy()));
    await slotKeys?.slotChanged(_slot(slot), secret);
  }

  /// "Change password": replaces the password this session was unlocked
  /// with. Returns false when [current] is wrong. Same checks, same work and
  /// same messages in both kinds of session.
  Future<bool> changePassword({
    required UnlockMode mode,
    required String current,
    required String next,
  }) async {
    validate(next);
    final matches = await Future.wait([_match(current), _match(next)]);
    final own = matches[0];
    if (!_opensSession(mode, own)) return false;
    if (matches[1] == _otherSlot(mode, own)) {
      throw const PasswordPolicyException('Choose a different password.');
    }
    await _write(own, next);
    return true;
  }

  /// "Secondary password": sets, changes or (with an empty [next]) removes
  /// the other password of this session. Returns false when [current] is
  /// wrong. Same checks, same work and same messages in both kinds of session.
  Future<bool> setSecondary({
    required UnlockMode mode,
    required String current,
    String? next,
  }) async {
    final String? newSecret = (next == null || next.isEmpty) ? null : next;
    if (newSecret != null) validate(newSecret);
    final matches = await Future.wait([_match(current), _match(newSecret ?? _decoy())]);
    final own = matches[0];
    if (!_opensSession(mode, own)) return false;
    if (newSecret != null && matches[1] == own) {
      throw const PasswordPolicyException('The secondary password must differ from the main password.');
    }
    await _write(_otherSlot(mode, own), newSecret);
    return true;
  }
}
