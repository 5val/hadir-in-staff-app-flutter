import 'dart:async';

import 'package:flutter/widgets.dart';

/// Membaca ulang lokasi secara berkala SELAMA lokasi palsu terdeteksi, supaya
/// peringatannya hilang sendiri setelah aplikasi lokasi palsu dimatikan.
/// Di luar kondisi itu tidak ada pembacaan GPS tambahan.
class FakeLocationRecheck {
  FakeLocationRecheck(this._recheck,
      {this.interval = const Duration(seconds: 5)});

  final Future<void> Function() _recheck;
  final Duration interval;

  Timer? _timer;
  bool _aktif = false;
  bool _berjalan = false;

  /// Panggil setiap kali status lokasi palsu selesai dibaca.
  void update(bool lokasiPalsu) {
    _aktif = lokasiPalsu;
    if (!lokasiPalsu) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_timer == null && !_berjalan) _jadwalkan();
  }

  void _jadwalkan() => _timer = Timer(interval, _jalankan);

  Future<void> _jalankan() async {
    _timer = null;
    final state = WidgetsBinding.instance.lifecycleState;
    // App di latar belakang: jangan menyalakan GPS, coba lagi nanti.
    if (state == null || state == AppLifecycleState.resumed) {
      _berjalan = true;
      try {
        await _recheck();
      } catch (_) {
        // Gagal membaca: tetap dicoba lagi di bawah.
      } finally {
        _berjalan = false;
      }
    }
    if (_aktif && _timer == null) _jadwalkan();
  }

  void dispose() => update(false);
}
