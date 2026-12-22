import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'device_clock.dart';
import 'offline_device.dart';
import 'offline_queue.dart';
import 'offline_signing.dart';
import 'photo_compressor.dart';
import 'photo_crypto.dart';
import 'time_anchor.dart';

/// Gagal mencatat absen offline; [message] siap tampil.
class OfflineRecordException implements Exception {
  final String message;
  OfflineRecordException(this.message);
  @override
  String toString() => message;
}

/// Membuat kejadian absen offline yang ditandatangani lalu memasukkannya ke
/// antrean (Sprint 7, kontrak A.2/A.4).
class OfflineRecorder {
  const OfflineRecorder._();

  static const String pesanBelumAktif =
      'Absen offline belum aktif di HP ini. Hubungkan ke internet, lalu masuk '
      'ulang sekali agar bisa dipakai tanpa sinyal.';
  static const String pesanPenuh =
      'Antrean absen offline penuh (${OfflineQueue.maxEvents}). Hubungkan HP '
      'ke internet agar absen yang tersimpan terkirim dulu.';

  /// ISO-8601 dengan zona, mis. `2026-12-21T08:03:12.345+07:00`.
  static String formatWithOffset(DateTime t) {
    final l = t.toLocal();
    String p(int n, [int w = 2]) => n.toString().padLeft(w, '0');
    final off = l.timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    final a = off.abs();
    return '${p(l.year, 4)}-${p(l.month)}-${p(l.day)}T${p(l.hour)}:${p(l.minute)}:${p(l.second)}.${p(l.millisecond, 3)}'
        '$sign${p(a.inHours)}:${p(a.inMinutes % 60)}';
  }

  /// UUID v4 (acak aman).
  static String uuidV4([Random? rng]) {
    final r = rng ?? Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
    return '${h(0)}${h(1)}${h(2)}${h(3)}-${h(4)}${h(5)}-${h(6)}${h(7)}-${h(8)}${h(9)}-'
        '${h(10)}${h(11)}${h(12)}${h(13)}${h(14)}${h(15)}';
  }

  /// Catat satu kejadian. [fotoPath] (opsional) = foto asli dari kamera; salinan
  /// terkompresi disimpan di folder privat app. Melempar
  /// [OfflineRecordException] bila tidak bisa.
  static Future<QueuedEvent> record({
    required String staffId,
    required String jenis,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool lokasiPalsu = false,
    Map<String, dynamic>? liveness,
    String? fotoPath,
    String? idKejadian,
    OfflineQueue? queue,
    DateTime? now,
  }) async {
    final q = queue ?? OfflineQueue.instance;
    await q.load();
    if (q.isFull(staffId)) throw OfflineRecordException(pesanPenuh);

    final clock = DeviceClock.instance;
    final deviceId = await OfflineDevice.deviceId();
    final key = await OfflineDevice.loadKey();
    final anchor = await TimeAnchorStore.load();
    if (!clock.supported ||
        deviceId == null ||
        key == null ||
        key.deviceId != deviceId ||
        anchor == null) {
      throw OfflineRecordException(pesanBelumAktif);
    }
    final nowElapsed = await clock.elapsedRealtimeMs();
    final nowBoot = await clock.bootCount();
    if (nowElapsed == null || nowBoot == null) {
      throw OfflineRecordException(pesanBelumAktif);
    }

    final wall = now ?? DateTime.now();
    final elapsedSince = anchor.elapsedSince(nowElapsed, nowBoot);
    final trusted = anchor.trustedNow(nowElapsed, nowBoot);
    final jamHp = formatWithOffset(wall);
    // Dipakai ulang dari percobaan online (header Idempotency-Key) bila ada,
    // supaya server mengenali absen yang sama dan tidak menggandakannya.
    final id = idKejadian ?? uuidV4();
    final urutan = await q.reserveUrutan();

    // Foto: salin terkompresi ke penyimpanan privat app; tanda tangan memuat
    // hash string data-URL persis seperti yang nanti dikirim.
    String? savedPhoto;
    String? fotoString;
    if (fotoPath != null && fotoPath.isNotEmpty) {
      String? plainPath;
      try {
        final dir = await q.photoDir();
        // Berkas polos hanya sementara; yang disimpan hanya `.enc`.
        plainPath = '${dir.path}/$id.jpg';
        await PhotoCompressor.compressTo(fotoPath, plainPath);
        final bytes = await File(plainPath).readAsBytes();
        fotoString = dataUrl(bytes);
        final encPath = '${dir.path}/$id${PhotoCrypto.encExtension}';
        await PhotoCrypto.encryptToFile(bytes, encPath);
        savedPhoto = encPath;
      } catch (_) {
        throw OfflineRecordException(
            'Foto wajah tidak bisa disimpan. Silakan ambil foto ulang.');
      } finally {
        if (plainPath != null) {
          try {
            final f = File(plainPath);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
      }
    }

    final livenessStatus = liveness?['status']?.toString();
    final canonical = OfflineSigning.canonical(
      idKejadian: id,
      staffId: staffId,
      deviceId: deviceId,
      jenis: jenis,
      urutan: urutan,
      jamHp: jamHp,
      anchorServerTime: anchor.serverTime,
      anchorToken: anchor.anchorToken,
      anchorBootCount: anchor.bootCount,
      bootCount: nowBoot,
      elapsedSinceAnchorMs: elapsedSince,
      latitude: latitude,
      longitude: longitude,
      accuracy: accuracy,
      lokasiPalsu: lokasiPalsu,
      livenessStatus: livenessStatus,
      fotoString: fotoString,
    );

    final ev = QueuedEvent(
      idKejadian: id,
      staffId: staffId,
      deviceId: deviceId,
      jenis: jenis,
      urutan: urutan,
      jamHp: jamHp,
      anchorServerTime: anchor.serverTime,
      anchorToken: anchor.anchorToken,
      anchorBootCount: anchor.bootCount,
      bootCount: nowBoot,
      elapsedSinceAnchorMs: elapsedSince,
      latitude: latitude,
      longitude: longitude,
      accuracy: accuracy,
      lokasiPalsu: lokasiPalsu,
      liveness: liveness,
      fotoPath: savedPhoto,
      signature: OfflineSigning.sign(key.secret, canonical),
      waktuTampilMs: (trusted ?? wall).toUtc().millisecondsSinceEpoch,
    );
    try {
      await q.add(ev);
    } on QueueFullException {
      if (savedPhoto != null) {
        try {
          await File(savedPhoto).delete();
        } catch (_) {}
      }
      throw OfflineRecordException(pesanPenuh);
    }
    return ev;
  }

  /// `data:image/jpeg;base64,<...>` (bentuk yang di-hash & dikirim).
  static String dataUrl(List<int> jpegBytes) =>
      'data:image/jpeg;base64,${base64Encode(jpegBytes)}';
}
