import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Penyimpanan kunci-nilai untuk data offline (kunci perangkat, jangkar
/// waktu, antrean, verifikator passcode). Produksi: `flutter_secure_storage`
/// (Android Keystore-backed). Test: [MemoryOfflineStorage].
abstract class OfflineStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);

  /// Dapat diganti di test.
  static OfflineStorage instance = SecureOfflineStorage();
}

class SecureOfflineStorage implements OfflineStorage {
  static const _secure = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  // Semua operasi best-effort: kegagalan penyimpanan tidak boleh menjatuhkan
  // alur online (mis. plugin tidak ada saat test).
  @override
  Future<String?> read(String key) async {
    try {
      return await _secure.read(key: key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    await _secure.write(key: key, value: value);
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _secure.delete(key: key);
    } catch (_) {}
  }
}

class MemoryOfflineStorage implements OfflineStorage {
  final Map<String, String> data = {};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;

  @override
  Future<void> delete(String key) async => data.remove(key);
}

/// Jalankan [f] di latar tanpa menunggu; galat apa pun ditelan (penyimpanan
/// offline bersifat best-effort dan tidak boleh menjatuhkan alur online).
void fireAndForget(Future<void> Function() f) {
  Future<void>(() async {
    try {
      await f();
    } catch (_) {}
  });
}
