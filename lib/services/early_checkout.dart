import 'package:flutter/material.dart' show TimeOfDay;

/// Absen pulang yang terlalu awal menurut aturan server
/// (`attendance-core.ts#performCheckOut` + `resolveShiftElapsed`).
class EarlyCheckout {
  /// "HH:mm" paling awal absen pulang diterima; null bila jam shift belum
  /// termuat di app.
  final String? palingAwal;

  /// "HH:mm" jam pulang shift; null bila belum termuat.
  final String? jamPulang;

  /// True bila server PASTI menolak: jamnya dari jangkar waktu server dan jam
  /// shift dari snapshot absen masuk. Selain itu staff tetap boleh mencoba,
  /// karena jam HP yang lambat tidak boleh memblokir absen pulang yang sah.
  final bool pastiDitolak;

  const EarlyCheckout({
    required this.palingAwal,
    required this.jamPulang,
    required this.pastiDitolak,
  });

  static String _hhmm(int menit) {
    final m = menit % (24 * 60);
    return '${(m ~/ 60).toString().padLeft(2, '0')}:'
        '${(m % 60).toString().padLeft(2, '0')}';
  }

  /// Null = sudah boleh absen pulang.
  ///
  /// Dihitung dari menit sejak [jamMasuk], sama seperti server, supaya absen
  /// pulang lewat tengah malam (lembur) tidak dianggap terlalu awal.
  /// [jamServer] = jam tepercaya (WIB); null bila tidak terverifikasi.
  static EarlyCheckout? hitung({
    required TimeOfDay? jamMasuk,
    required TimeOfDay? jamPulang,
    required int toleransiPulang,
    required bool dariSnapshot,
    required DateTime jamHp,
    required DateTime? jamServer,
  }) {
    if (jamMasuk == null || jamPulang == null) {
      return const EarlyCheckout(
          palingAwal: null, jamPulang: null, pastiDitolak: false);
    }
    const sehari = 24 * 60;
    final masuk = jamMasuk.hour * 60 + jamMasuk.minute;
    final pulang = jamPulang.hour * 60 + jamPulang.minute;
    final rentang = pulang > masuk ? pulang - masuk : pulang - masuk + sehari;
    final batas = rentang - toleransiPulang < 0 ? 0 : rentang - toleransiPulang;

    final now = jamServer ?? jamHp;
    final berlalu = (now.hour * 60 + now.minute - masuk) % sehari;
    if (berlalu >= batas) return null;
    return EarlyCheckout(
      palingAwal: _hhmm(masuk + batas),
      jamPulang: _hhmm(pulang),
      pastiDitolak: jamServer != null && dariSnapshot,
    );
  }
}
