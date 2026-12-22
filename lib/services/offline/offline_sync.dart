import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../api_client.dart';
import '../session_service.dart';
import 'offline_cache.dart';
import 'offline_device.dart';
import 'offline_queue.dart';
import 'offline_recorder.dart';
import 'photo_crypto.dart';
import 'time_anchor.dart';

/// Pemberitahuan hasil kirim satu kejadian yang perlu diketahui karyawan
/// (ditolak / perlu tindakan admin).
class SyncNotice {
  final String idKejadian;

  /// `perlu_tindakan` | `ditolak`
  final String status;
  final String message;
  const SyncNotice(this.idKejadian, this.status, this.message);
}

enum SyncOutcome {
  /// Tidak ada yang dikirim (antrean kosong / tidak ada sesi).
  nothingToSend,

  /// Semua kejadian di antrean sudah dijawab server.
  done,

  /// Server tidak terjangkau; antrean utuh, coba lagi nanti.
  networkFailure,

  /// Gagal bukan karena jaringan (5xx, 429, gerbang langganan, ...).
  failed,
}

/// Mengirim antrean absen offline ke `POST .../attendance/sync` (kontrak A.5).
///
/// Berurutan (urutan naik), maks 20 per permintaan. Kejadian dihapus dari
/// antrean begitu server menjawab APA PUN untuk idKejadian itu (diterima /
/// perlu_tindakan / ditolak / duplikat); hanya galat jaringan / 5xx / 429 yang
/// berarti "kirim ulang persis sama".
class OfflineSyncService extends ChangeNotifier {
  OfflineSyncService({OfflineQueue? queue, SyncSender? sender})
      : _queueOverride = queue,
        _sender = sender ?? _defaultSender;

  static OfflineSyncService instance = OfflineSyncService();

  final OfflineQueue? _queueOverride;
  final SyncSender _sender;
  OfflineQueue get _queue => _queueOverride ?? OfflineQueue.instance;

  static const Duration syncTimeout = Duration(seconds: 30);
  static const Duration kickMinInterval = Duration(seconds: 15);

  bool _running = false;
  bool get syncing => _running;

  /// Progres sinkron berjalan.
  int total = 0;
  int done = 0;

  String? lastError;
  bool lastErrorIsNetwork = false;
  DateTime? lastSyncAt;
  DateTime? _lastAttempt;

  /// Naik tiap sinkron menerapkan hasil (pendengar memuat ulang absensi hari ini).
  final ValueNotifier<int> syncedTick = ValueNotifier<int>(0);

  /// Pemberitahuan yang belum ditampilkan ke karyawan.
  final List<SyncNotice> notices = [];

  List<SyncNotice> takeNotices() {
    final l = List<SyncNotice>.from(notices);
    notices.clear();
    return l;
  }

  static Future<Map<String, dynamic>> _defaultSender(String staffId,
      String deviceId, List<Map<String, dynamic>> events) async {
    final res = await ApiClient.instance.post(
      '/mobile/staff/$staffId/attendance/sync',
      body: {'deviceId': deviceId, 'events': events},
      timeout: syncTimeout,
    );
    return res.asMap;
  }

  /// Muat "Terakhir sinkron" tersimpan.
  Future<void> loadLastSync() async {
    final id = await SessionService.getStaffId();
    if (id == null) return;
    lastSyncAt ??= await OfflineCache.loadLastSync(id);
    notifyListeners();
  }

  /// Tandai kontak sukses dengan server (dipanggil juga setelah ambil absensi
  /// hari ini online) -- "Terakhir sinkron".
  Future<void> markSynced([DateTime? at]) async {
    lastSyncAt = at ?? DateTime.now();
    notifyListeners();
    final id = await SessionService.getStaffId();
    if (id != null) await OfflineCache.saveLastSync(id, lastSyncAt!);
  }

  /// Seperti [markSynced], tetapi hanya bila tidak ada absen menunggu (jangan
  /// mengaku "sudah sinkron" selagi antrean masih ada isinya).
  Future<void> markSyncedIfIdle() async {
    final id = await SessionService.getStaffId();
    if (id == null) return;
    await _queue.load();
    if (_queue.countFor(id) == 0) await markSynced();
  }

  /// Picu sinkron otomatis bila ada yang menunggu (dibatasi laju).
  void kick() {
    if (_running) return;
    final last = _lastAttempt;
    if (last != null && DateTime.now().difference(last) < kickMinInterval) return;
    unawaited(() async {
      final id = await SessionService.getStaffId();
      if (id == null || _queue.countFor(id) == 0) return;
      await syncNow();
    }());
  }

  /// Kirim semua yang menunggu. Aman dipanggil berulang (satu proses sekali).
  Future<SyncOutcome> syncNow() async {
    if (_running) return SyncOutcome.nothingToSend;
    final staffId = await SessionService.getStaffId();
    if (staffId == null || staffId.isEmpty) return SyncOutcome.nothingToSend;
    await _queue.load();
    if (_queue.countFor(staffId) == 0) return SyncOutcome.nothingToSend;
    final deviceId = await OfflineDevice.deviceId();
    if (deviceId == null) return SyncOutcome.nothingToSend;

    _running = true;
    _lastAttempt = DateTime.now();
    lastError = null;
    lastErrorIsNetwork = false;
    total = _queue.countFor(staffId);
    done = 0;
    notifyListeners();

    var outcome = SyncOutcome.done;
    try {
      while (true) {
        final pending = _queue.eventsFor(staffId);
        if (pending.isEmpty) break;
        final batch = pending.take(OfflineQueue.maxEvents).toList();
        final r = await _sendBatch(staffId, deviceId, batch);
        if (r != null) {
          outcome = r;
          break;
        }
        // Server tidak menjawab satu pun kejadian di batch: jangan berputar
        // selamanya.
        if (_queue.countFor(staffId) >= pending.length) {
          lastError = 'Server tidak menjawab semua absen. Coba lagi nanti.';
          outcome = SyncOutcome.failed;
          break;
        }
      }
    } finally {
      _running = false;
    }
    if (outcome == SyncOutcome.done) {
      await markSynced();
    }
    syncedTick.value++;
    notifyListeners();
    return outcome;
  }

  /// Kirim satu batch; null = sukses (lanjut), selain itu hasil berhenti.
  Future<SyncOutcome?> _sendBatch(
      String staffId, String deviceId, List<QueuedEvent> batch) async {
    final payload = <Map<String, dynamic>>[];
    final sendable = <QueuedEvent>[];
    for (final e in batch) {
      final built = await _buildRequest(e);
      if (built == null) {
        // Berkas foto hilang/rusak: tanda tangan memuat hash foto, jadi tidak
        // bisa dikirim sah. Buang dengan pemberitahuan.
        notices.add(SyncNotice(e.idKejadian, 'ditolak',
            '${labelFor(e)} tidak bisa dikirim karena ${_photoProblem ?? 'foto tidak ditemukan'}.'));
        await _queue.remove(e.idKejadian);
        done++;
        continue;
      }
      payload.add(built);
      sendable.add(e);
    }
    if (sendable.isEmpty) return null;

    Map<String, dynamic> data;
    try {
      data = await _sender(staffId, deviceId, payload);
    } on ApiException catch (e) {
      if (e.isNetworkError) {
        lastError = e.message;
        lastErrorIsNetwork = true;
        return SyncOutcome.networkFailure;
      }
      // Badan permintaan ditolak (400/413): kirim satu per satu supaya satu
      // kejadian rusak tidak menyandera seluruh antrean.
      if ((e.statusCode == 400 || e.statusCode == 413) && sendable.length > 1) {
        for (final ev in sendable) {
          final one = await _sendBatch(staffId, deviceId, [ev]);
          if (one != null) return one;
        }
        return null;
      }
      if ((e.statusCode == 400 || e.statusCode == 413) && sendable.length == 1) {
        final ev = sendable.first;
        notices.add(SyncNotice(ev.idKejadian, 'ditolak',
            '${labelFor(ev)} tidak bisa dikirim: ${e.message}'));
        await _queue.remove(ev.idKejadian);
        done++;
        return null;
      }
      lastError = e.message;
      return SyncOutcome.failed;
    }

    await TimeAnchorStore.recordFromResponse(data);
    final hasil = (data['hasil'] is List)
        ? (data['hasil'] as List).whereType<Map>().toList()
        : <Map>[];
    final byId = {for (final h in hasil) h['idKejadian'].toString(): h};
    for (final ev in sendable) {
      final h = byId[ev.idKejadian];
      if (h == null) continue; // tak dijawab: tetap di antrean
      final notice = noticeFor(ev, Map<String, dynamic>.from(h));
      if (notice != null) notices.add(notice);
      await _queue.remove(ev.idKejadian);
      done++;
      notifyListeners();
    }
    return null;
  }

  String? _photoProblem;

  /// Body satu kejadian, termasuk foto dari berkas. Null bila foto seharusnya
  /// ada tetapi berkasnya hilang.
  Future<Map<String, dynamic>?> _buildRequest(QueuedEvent e) async {
    String? foto;
    _photoProblem = null;
    if (e.fotoPath != null) {
      final f = File(e.fotoPath!);
      if (!await f.exists()) {
        _photoProblem = 'foto tidak ditemukan';
        return null;
      }
      try {
        // `.enc` = terenkripsi (didekripsi di memori saja); `.jpg` = antrean
        // lama sebelum enkripsi, tetap dikirim lalu dihapus saat selesai.
        final bytes = PhotoCrypto.isEncryptedPath(e.fotoPath!)
            ? await PhotoCrypto.decryptFile(e.fotoPath!)
            : await f.readAsBytes();
        foto = OfflineRecorder.dataUrl(bytes);
      } on PhotoCryptoException {
        // Tanda tangan memuat hash foto: tanpa foto asli tidak bisa dikirim sah.
        _photoProblem = 'foto tidak bisa dibuka (rusak)';
        return null;
      }
    }
    return e.toRequest(fotoString: foto);
  }

  // ── Murni (diuji) ────────────────────────────────────────────

  static String labelFor(QueuedEvent e) {
    final t = e.waktuTampil;
    final jam = '${t.hour.toString().padLeft(2, '0')}.${t.minute.toString().padLeft(2, '0')}';
    switch (e.jenis) {
      case QueuedEvent.jenisMasuk:
        return 'Absen masuk $jam';
      case QueuedEvent.jenisPulang:
        return 'Absen pulang $jam';
      case QueuedEvent.jenisMulaiIstirahat:
        return 'Mulai istirahat $jam';
      case QueuedEvent.jenisSelesaiIstirahat:
        return 'Selesai istirahat $jam';
    }
    return 'Absen $jam';
  }

  /// Pemberitahuan untuk satu hasil server, atau null bila `diterima`
  /// (termasuk duplikat yang sudah diterima).
  static SyncNotice? noticeFor(QueuedEvent e, Map<String, dynamic> hasil) {
    final status = (hasil['status'] ?? '').toString();
    final pesan = (hasil['pesan'] ?? '').toString().trim();
    switch (status) {
      case 'perlu_tindakan':
        return SyncNotice(
            e.idKejadian,
            'perlu_tindakan',
            '${labelFor(e)} perlu diperiksa admin'
            '${pesan.isEmpty ? '.' : ': $pesan'}');
      case 'ditolak':
        return SyncNotice(
            e.idKejadian,
            'ditolak',
            '${labelFor(e)} ditolak'
            '${pesan.isEmpty ? '.' : ': $pesan'}');
      default:
        return null;
    }
  }
}

typedef SyncSender = Future<Map<String, dynamic>> Function(
    String staffId, String deviceId, List<Map<String, dynamic>> events);
