import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Jam monotonik + boot count perangkat (Android native lewat MethodChannel,
/// `MainActivity.kt`). Di iOS/web/platform lain: [supported] false dan semua
/// nilai null -- absen offline tidak aktif, app berperilaku seperti biasa
/// (hanya online).
abstract class DeviceClock {
  /// Dapat diganti di test.
  static DeviceClock instance = NativeDeviceClock();

  /// Platform mendukung jam anti-ubah (Android).
  bool get supported;

  /// `SystemClock.elapsedRealtime()` (ms sejak boot, termasuk tidur nyenyak).
  Future<int?> elapsedRealtimeMs();

  /// `Settings.Global.BOOT_COUNT`; naik 1 tiap HP restart.
  Future<int?> bootCount();
}

class NativeDeviceClock implements DeviceClock {
  static const MethodChannel _channel = MethodChannel('com.hadirin.staff/clock');

  @override
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<int?> elapsedRealtimeMs() async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<int>('elapsedRealtime');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<int?> bootCount() async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<int>('bootCount');
    } catch (_) {
      return null;
    }
  }
}

/// Kompres foto (Android native). Mengembalikan true bila [out] tertulis.
class NativeImage {
  const NativeImage._();

  static const MethodChannel _channel = MethodChannel('com.hadirin.staff/clock');

  static Future<bool> compressJpeg(
    String path,
    String out, {
    int maxSide = 720,
    int quality = 75,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return (await _channel.invokeMethod<bool>('compressJpeg', {
            'path': path,
            'out': out,
            'maxSide': maxSide,
            'quality': quality,
          })) ==
          true;
    } catch (_) {
      return false;
    }
  }
}
