import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Tanda tangan kejadian absen offline (Sprint 7, kontrak `sprint7.md` A.4).
///
/// `signature = base64( HMAC-SHA256( secretBytes, canonicalUtf8 ) )`.
/// `canonical` = 18 baris digabung LF, tanpa LF di akhir. Nilai opsional yang
/// tidak ada ditulis `-`. JANGAN ubah urutan/format tanpa mengubah kontrak.
class OfflineSigning {
  const OfflineSigning._();

  static const String version = 'HADIRIN-OFFLINE-V1';

  /// Koordinat: `toStringAsFixed(6)` atau `-`.
  static String _coord(double? v) => v == null ? '-' : v.toStringAsFixed(6);

  /// Akurasi dibulatkan ke meter (setengah ke atas) atau `-`.
  static String _accuracy(double? v) =>
      v == null ? '-' : (v + 0.5).floor().toString();

  /// SHA-256 heksa huruf kecil atas byte UTF-8 [s] ([s] persis seperti
  /// dikirim, termasuk awalan `data:...;base64,`).
  static String sha256Hex(String s) =>
      sha256.convert(utf8.encode(s)).toString();

  /// String kanonik yang ditandatangani. [fotoString] = nilai field `foto`
  /// persis seperti akan dikirim (null = tanpa foto). [livenessStatus] =
  /// `lolos|dilewati|tidak_didukung` atau null bila tidak ada `liveness`.
  static String canonical({
    required String idKejadian,
    required String staffId,
    required String deviceId,
    required String jenis,
    required int urutan,
    required String jamHp,
    required String anchorServerTime,
    required String anchorToken,
    required int anchorBootCount,
    required int bootCount,
    required int? elapsedSinceAnchorMs,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool lokasiPalsu = false,
    String? livenessStatus,
    String? fotoString,
  }) {
    return [
      version,
      idKejadian,
      staffId,
      deviceId,
      jenis,
      urutan.toString(),
      jamHp,
      anchorServerTime,
      anchorToken,
      anchorBootCount.toString(),
      bootCount.toString(),
      elapsedSinceAnchorMs == null ? '-' : elapsedSinceAnchorMs.toString(),
      _coord(latitude),
      _coord(longitude),
      _accuracy(accuracy),
      lokasiPalsu ? '1' : '0',
      livenessStatus ?? '-',
      fotoString == null ? '-' : sha256Hex(fotoString),
    ].join('\n');
  }

  /// `base64(HMAC-SHA256(base64Decode(secretBase64), utf8(canonical)))`.
  static String sign(String secretBase64, String canonical) {
    final key = base64Decode(secretBase64);
    final mac = Hmac(sha256, key).convert(utf8.encode(canonical));
    return base64Encode(mac.bytes);
  }
}
