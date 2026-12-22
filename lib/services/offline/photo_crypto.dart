import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'offline_storage.dart';

/// Foto/berkas gagal didekripsi (kunci hilang, berkas rusak atau diubah).
class PhotoCryptoException implements Exception {
  final String message;
  PhotoCryptoException(this.message);
  @override
  String toString() => 'PhotoCryptoException: $message';
}

/// Enkripsi foto antrean absen offline saat disimpan (at rest).
///
/// AES-256-GCM per berkas. Format berkas `.enc`: nonce (12 byte acak) +
/// ciphertext + tag GCM (16 byte). Kunci 32 byte acak dibuat sekali dan
/// disimpan di penyimpanan aman ([OfflineStorage]) pada entri terpisah dari
/// antrean; dihapus bersama antrean saat logout sengaja ([wipeKey]).
class PhotoCrypto {
  const PhotoCrypto._();

  static const encExtension = '.enc';
  static const keyStorageKey = 'offline_photo_key_v1';
  static const _nonceLen = 12;
  static const _macLen = 16;

  static bool isEncryptedPath(String path) => path.endsWith(encExtension);

  static final _algo = AesGcm.with256bits();

  /// Ambil kunci; buat + simpan bila belum ada ([create]).
  static Future<List<int>?> _loadKey({required bool create}) async {
    final raw = await OfflineStorage.instance.read(keyStorageKey);
    if (raw != null) {
      try {
        final k = base64Decode(raw);
        if (k.length == 32) return k;
      } catch (_) {}
    }
    if (!create) return null;
    final rnd = Random.secure();
    final k = Uint8List.fromList(List<int>.generate(32, (_) => rnd.nextInt(256)));
    await OfflineStorage.instance.write(keyStorageKey, base64Encode(k));
    return k;
  }

  /// Hapus kunci (logout sengaja). Foto terenkripsi jadi tak terbaca.
  static Future<void> wipeKey() => OfflineStorage.instance.delete(keyStorageKey);

  /// Enkripsi [plain] ke berkas [outPath]. Menulis lewat berkas sementara lalu
  /// rename supaya tidak ada berkas setengah jadi.
  static Future<void> encryptToFile(List<int> plain, String outPath) async {
    final key = await _loadKey(create: true);
    if (key == null) throw PhotoCryptoException('kunci tidak tersedia');
    final blob = await compute(
        _encryptSync, _Job(Uint8List.fromList(key), Uint8List.fromList(plain)));
    final tmp = File('$outPath.tmp');
    await tmp.writeAsBytes(blob, flush: true);
    await tmp.rename(outPath);
  }

  /// Baca + dekripsi [path] (hanya di memori). Melempar [PhotoCryptoException]
  /// bila kunci hilang, berkas terpotong, atau autentikasi GCM gagal.
  static Future<Uint8List> decryptFile(String path) async {
    final key = await _loadKey(create: false);
    if (key == null) throw PhotoCryptoException('kunci tidak ada');
    final blob = await File(path).readAsBytes();
    return decryptBytes(blob, key);
  }

  @visibleForTesting
  static Future<Uint8List> decryptBytes(Uint8List blob, List<int> key) async {
    if (blob.length < _nonceLen + _macLen) {
      throw PhotoCryptoException('berkas terlalu pendek');
    }
    try {
      return await compute(_decryptSync, _Job(Uint8List.fromList(key), blob));
    } on PhotoCryptoException {
      rethrow;
    } catch (_) {
      throw PhotoCryptoException('autentikasi gagal');
    }
  }

  static Future<Uint8List> _encryptSync(_Job j) async {
    final box = await _algo.encrypt(j.data, secretKey: SecretKey(j.key));
    return Uint8List.fromList(
        [...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  static Future<Uint8List> _decryptSync(_Job j) async {
    final b = j.data;
    final box = SecretBox(
      b.sublist(_nonceLen, b.length - _macLen),
      nonce: b.sublist(0, _nonceLen),
      mac: Mac(b.sublist(b.length - _macLen)),
    );
    return Uint8List.fromList(
        await _algo.decrypt(box, secretKey: SecretKey(j.key)));
  }
}

class _Job {
  final Uint8List key;
  final Uint8List data;
  const _Job(this.key, this.data);
}
