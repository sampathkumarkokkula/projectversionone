import 'dart:async';

import 'package:geolocator/geolocator.dart';

import '../../domain/models.dart';

/// Why the current location could not be read.
enum LocationProblem { servicesOff, denied, deniedForever, timeout }

class LocationException implements Exception {
  const LocationException(this.problem);

  final LocationProblem problem;

  String get message => switch (problem) {
        LocationProblem.servicesOff => 'Turn on Location in your phone\'s settings to share where you are.',
        LocationProblem.denied => 'BVM needs the location permission to share where you are.',
        LocationProblem.deniedForever =>
          'Location access is turned off for BVM. Allow it in the phone\'s app settings to share where you are.',
        LocationProblem.timeout => 'Could not find your location. Move near a window or outdoors and try again.',
      };
}

/// Reads the current location once, only when the user asks to share it
/// (foreground only; BVM never tracks location in the background).
abstract final class LocationReader {
  static Future<GeoPoint> current() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw const LocationException(LocationProblem.servicesOff);
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) permission = await Geolocator.requestPermission();
    if (permission == LocationPermission.deniedForever) {
      throw const LocationException(LocationProblem.deniedForever);
    }
    if (permission == LocationPermission.denied || permission == LocationPermission.unableToDetermine) {
      throw const LocationException(LocationProblem.denied);
    }
    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
      );
      return GeoPoint(position.latitude, position.longitude, position.accuracy.round());
    } on TimeoutException {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && DateTime.now().difference(last.timestamp) < const Duration(minutes: 10)) {
        return GeoPoint(last.latitude, last.longitude, last.accuracy.round());
      }
      throw const LocationException(LocationProblem.timeout);
    }
  }

  static Future<void> openAppSettings() => Geolocator.openAppSettings();
}
