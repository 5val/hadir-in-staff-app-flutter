import 'dart:convert';
import 'dart:math';

import 'device_clock.dart';
import 'offline_storage.dart';
import 'time_anchor.dart';

/// Kunci per HP yang diterbitkan server saat login (`sprint7.md` A.1).
class DeviceKey {
  final String deviceId;

  /// base64 dari 32 byte acak; kunci HMAC = hasil base64-decode.
  final String secret;
  final String issuedAt;

  const DeviceKey(
      {required this.deviceId, required this.secret, required this.issuedAt});

  Map<String, dynamic> toJson() =>
      {'deviceId': deviceId, 'secret': secret, 'issuedAt': issuedAt};

  static DeviceKey? tryFromJson(Object? j) {
    if (j is! Map) return null;
    final d = j['deviceId'];
    final s = j['secret'];
    if (d is! String || s is! String || d.isEmpty || s.isEmpty) return null;
    return DeviceKey(
        deviceId: d, secret: s, issuedAt: (j['issuedAt'] ?? '').toString());
  }
}

/// Identitas + kunci perangkat untuk absen offline.
class OfflineDevice {
  const OfflineDevice._();

  static const _keyDeviceId = 'offline_device_id';
  static const _keyDeviceKey = 'offline_device_key';

  static final RegExp _validId = RegExp(r'^[A-Za-z0-9._:-]{8,100}$');

  /// ID stabil per instalasi (bukan IMEI): dibuat sekali dengan
  /// `Random.secure`, disimpan di penyimpanan aman. Null bila platform tidak
  /// mendukung absen offline (login tidak mengirim `deviceId`).
  static Future<String?> deviceId() async {
    if (!DeviceClock.instance.supported) return null;
    final existing = await OfflineStorage.instance.read(_keyDeviceId);
    if (existing != null && _validId.hasMatch(existing)) return existing;
    final id = generateDeviceId();
    try {
      await OfflineStorage.instance.write(_keyDeviceId, id);
    } catch (_) {
      return null;
    }
    return id;
  }

  /// `android-` + 32 heksa dari 16 byte acak aman.
  static String generateDeviceId([Random? rng]) {
    final r = rng ?? Random.secure();
    final b = StringBuffer('android-');
    for (var i = 0; i < 16; i++) {
      b.write(r.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return b.toString();
  }

  static Future<DeviceKey?> loadKey() async {
    final raw = await OfflineStorage.instance.read(_keyDeviceKey);
    if (raw == null) return null;
    try {
      return DeviceKey.tryFromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearKey() =>
      OfflineStorage.instance.delete(_keyDeviceKey);

  /// Simpan hasil login: kunci perangkat + jangkar waktu. Best-effort --
  /// kegagalan TIDAK boleh menggagalkan login (app tetap jalan online).
  /// `deviceKey` null (server lama / `deviceId` tidak valid) = mode offline
  /// tidak aktif.
  static Future<void> recordLogin(Map<String, dynamic> data) async {
    try {
      final key = DeviceKey.tryFromJson(data['deviceKey']);
      if (key != null) {
        await OfflineStorage.instance
            .write(_keyDeviceKey, jsonEncode(key.toJson()));
      }
      await TimeAnchorStore.recordFromResponse(data);
    } catch (_) {}
  }
}
