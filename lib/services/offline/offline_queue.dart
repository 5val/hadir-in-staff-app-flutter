import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'offline_storage.dart';

/// Satu kejadian absen yang menunggu dikirim ("antrean kirim").
///
/// Disimpan terenkripsi (penyimpanan aman). Foto TIDAK ada di sini: berkas di
/// folder privat app ([fotoPath]), dihapus setelah server menjawab.
class QueuedEvent {
  static const jenisMasuk = 'masuk';
  static const jenisPulang = 'pulang';
  static const jenisMulaiIstirahat = 'mulai_istirahat';
  static const jenisSelesaiIstirahat = 'selesai_istirahat';

  final String idKejadian;
  final String staffId;
  final String deviceId;
  final String jenis;
  final int urutan;

  /// Jam dinding HP ISO-8601 dengan zona, persis seperti ditandatangani.
  final String jamHp;
  final String anchorServerTime;
  final String anchorToken;
  final int anchorBootCount;
  final int bootCount;
  final int? elapsedSinceAnchorMs;
  final double? latitude;
  final double? longitude;
  final double? accuracy;
  final bool lokasiPalsu;

  /// Bentuk `LivenessReport.toJson()` atau null.
  final Map<String, dynamic>? liveness;

  /// Path berkas foto JPEG (privat app) atau null.
  final String? fotoPath;
  final String signature;

  /// Perkiraan waktu kejadian (epoch ms UTC) HANYA untuk tampilan di HP
  /// (jam tepercaya bila ada, kalau tidak jam HP). Tidak dikirim.
  final int waktuTampilMs;

  const QueuedEvent({
    required this.idKejadian,
    required this.staffId,
    required this.deviceId,
    required this.jenis,
    required this.urutan,
    required this.jamHp,
    required this.anchorServerTime,
    required this.anchorToken,
    required this.anchorBootCount,
    required this.bootCount,
    required this.elapsedSinceAnchorMs,
    required this.lokasiPalsu,
    required this.signature,
    required this.waktuTampilMs,
    this.latitude,
    this.longitude,
    this.accuracy,
    this.liveness,
    this.fotoPath,
  });

  DateTime get waktuTampil =>
      DateTime.fromMillisecondsSinceEpoch(waktuTampilMs, isUtc: true).toLocal();

  String? get livenessStatus => liveness?['status']?.toString();

  /// Body satu kejadian untuk `POST .../attendance/sync`. [fotoString] =
  /// data-URL foto persis seperti yang di-hash saat penandatanganan.
  Map<String, dynamic> toRequest({String? fotoString}) => {
        'idKejadian': idKejadian,
        'jenis': jenis,
        'urutan': urutan,
        'jamHp': jamHp,
        'anchorServerTime': anchorServerTime,
        'anchorToken': anchorToken,
        'anchorBootCount': anchorBootCount,
        'bootCount': bootCount,
        'elapsedSinceAnchorMs': elapsedSinceAnchorMs,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        if (accuracy != null) 'accuracy': accuracy,
        'lokasiPalsu': lokasiPalsu,
        if (liveness != null) 'liveness': liveness,
        if (fotoString != null) 'foto': fotoString,
        if (fotoString != null) 'fotoMimeType': 'image/jpeg',
        'signature': signature,
      };

  Map<String, dynamic> toJson() => {
        'idKejadian': idKejadian,
        'staffId': staffId,
        'deviceId': deviceId,
        'jenis': jenis,
        'urutan': urutan,
        'jamHp': jamHp,
        'anchorServerTime': anchorServerTime,
        'anchorToken': anchorToken,
        'anchorBootCount': anchorBootCount,
        'bootCount': bootCount,
        'elapsedSinceAnchorMs': elapsedSinceAnchorMs,
        'latitude': latitude,
        'longitude': longitude,
        'accuracy': accuracy,
        'lokasiPalsu': lokasiPalsu,
        'liveness': liveness,
        'fotoPath': fotoPath,
        'signature': signature,
        'waktuTampilMs': waktuTampilMs,
      };

  static QueuedEvent? tryFromJson(Object? j) {
    if (j is! Map) return null;
    try {
      return QueuedEvent(
        idKejadian: j['idKejadian'] as String,
        staffId: j['staffId'] as String,
        deviceId: j['deviceId'] as String,
        jenis: j['jenis'] as String,
        urutan: (j['urutan'] as num).toInt(),
        jamHp: j['jamHp'] as String,
        anchorServerTime: j['anchorServerTime'] as String,
        anchorToken: j['anchorToken'] as String,
        anchorBootCount: (j['anchorBootCount'] as num).toInt(),
        bootCount: (j['bootCount'] as num).toInt(),
        elapsedSinceAnchorMs: (j['elapsedSinceAnchorMs'] as num?)?.toInt(),
        latitude: (j['latitude'] as num?)?.toDouble(),
        longitude: (j['longitude'] as num?)?.toDouble(),
        accuracy: (j['accuracy'] as num?)?.toDouble(),
        lokasiPalsu: j['lokasiPalsu'] == true,
        liveness: j['liveness'] is Map
            ? Map<String, dynamic>.from(j['liveness'] as Map)
            : null,
        fotoPath: j['fotoPath'] as String?,
        signature: j['signature'] as String,
        waktuTampilMs: (j['waktuTampilMs'] as num).toInt(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Antrean kirim absen offline. Satu instance bersama ([instance]); memberi
/// tahu pendengar (AttendanceProvider, banner Home) tiap berubah.
///
/// - Maks [maxEvents] kejadian per karyawan; penuh -> menolak yang baru.
/// - Nomor urut ([nextUrutan]) naik terus per instalasi, tidak direset
///   walau antrean kosong (kontrak: "naik terus").
/// - Persisten di [OfflineStorage] (terenkripsi); foto di folder privat app.
class OfflineQueue extends ChangeNotifier {
  OfflineQueue({this.photoDirProvider});

  static OfflineQueue instance = OfflineQueue();

  static const int maxEvents = 20;
  static const _key = 'offline_queue_v1';

  /// Test: arahkan folder foto ke direktori sementara.
  final Future<Directory> Function()? photoDirProvider;

  final List<QueuedEvent> _events = [];
  int _nextUrutan = 0;
  bool _loaded = false;

  /// Serialisasi semua perubahan supaya urutan & penyimpanan konsisten.
  Future<void> _lock = Future.value();
  Future<T> _synchronized<T>(Future<T> Function() fn) {
    final next = _lock.then((_) => fn());
    _lock = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<void> load() async {
    if (_loaded) return;
    final raw = await OfflineStorage.instance.read(_key);
    _events.clear();
    _nextUrutan = 0;
    if (raw != null) {
      try {
        final m = jsonDecode(raw);
        if (m is Map) {
          _nextUrutan = (m['nextUrutan'] as num?)?.toInt() ?? 0;
          for (final e in (m['events'] as List? ?? const [])) {
            final ev = QueuedEvent.tryFromJson(e);
            if (ev != null) _events.add(ev);
          }
        }
      } catch (_) {}
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _persist() => OfflineStorage.instance.write(
        _key,
        jsonEncode({
          'nextUrutan': _nextUrutan,
          'events': _events.map((e) => e.toJson()).toList(),
        }),
      );

  /// Semua kejadian [staffId], terurut `urutan` naik.
  List<QueuedEvent> eventsFor(String staffId) {
    final l = _events.where((e) => e.staffId == staffId).toList()
      ..sort((a, b) => a.urutan.compareTo(b.urutan));
    return l;
  }

  int countFor(String staffId) =>
      _events.where((e) => e.staffId == staffId).length;

  /// Jumlah semua kejadian (semua karyawan) -- untuk keputusan hapus kunci foto.
  int get eventsCountAll => _events.length;

  bool isFull(String staffId) => countFor(staffId) >= maxEvents;

  /// Nomor urut berikutnya (belum dipakai) -- hanya bacaan.
  int get nextUrutan => _nextUrutan;

  /// Ambil nomor urut untuk kejadian baru dan majukan penghitung (disimpan
  /// bersama [add]).
  Future<int> reserveUrutan() => _synchronized(() async {
        await load();
        return _nextUrutan++;
      });

  /// Tambah kejadian. Melempar [QueueFullException] bila penuh.
  Future<void> add(QueuedEvent e) => _synchronized(() async {
        await load();
        if (countFor(e.staffId) >= maxEvents) throw QueueFullException();
        _events.add(e);
        if (e.urutan >= _nextUrutan) _nextUrutan = e.urutan + 1;
        await _persist();
        notifyListeners();
      });

  /// Hapus kejadian [idKejadian] (server sudah menjawab) + berkas fotonya.
  Future<void> remove(String idKejadian) => _synchronized(() async {
        await load();
        final i = _events.indexWhere((e) => e.idKejadian == idKejadian);
        if (i < 0) return;
        final ev = _events.removeAt(i);
        await _deletePhoto(ev.fotoPath);
        await _persist();
        notifyListeners();
      });

  /// Hapus semua kejadian [staffId] (logout sengaja) + foto.
  Future<void> clearFor(String staffId) => _synchronized(() async {
        await load();
        final mine = _events.where((e) => e.staffId == staffId).toList();
        for (final e in mine) {
          await _deletePhoto(e.fotoPath);
        }
        _events.removeWhere((e) => e.staffId == staffId);
        await _persist();
        notifyListeners();
      });

  /// Hapus semua (hanya test / reset total).
  Future<void> clearAll() => _synchronized(() async {
        await load();
        for (final e in _events) {
          await _deletePhoto(e.fotoPath);
        }
        _events.clear();
        await _persist();
        notifyListeners();
      });

  /// Hanya test: lupakan cache memori (simulasi app dimulai ulang).
  void resetMemoryForTest() {
    _events.clear();
    _nextUrutan = 0;
    _loaded = false;
  }

  Future<void> _deletePhoto(String? path) async {
    if (path == null) return;
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Folder privat app untuk foto antrean.
  Future<Directory> photoDir() async {
    final base = photoDirProvider != null
        ? await photoDirProvider!()
        : Directory('${(await getApplicationSupportDirectory()).path}/offline_foto');
    if (!await base.exists()) await base.create(recursive: true);
    return base;
  }
}

class QueueFullException implements Exception {
  @override
  String toString() => 'Antrean absen offline penuh.';
}
