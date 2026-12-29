import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/early_checkout.dart';

TimeOfDay _t(String s) {
  final p = s.split(':');
  return TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
}

DateTime _d(String s) =>
    DateTime(2026, 12, 29, _t(s).hour, _t(s).minute);

EarlyCheckout? _hitung(String hp,
        {String? server,
        String masuk = '08:00',
        String pulang = '17:00',
        int toleransi = 15,
        bool snapshot = true}) =>
    EarlyCheckout.hitung(
      jamMasuk: _t(masuk),
      jamPulang: _t(pulang),
      toleransiPulang: toleransi,
      dariSnapshot: snapshot,
      jamHp: _d(hp),
      jamServer: server == null ? null : _d(server),
    );

void main() {
  test('batas 16:45 sama dengan server', () {
    final e = _hitung('16:44', server: '16:44')!;
    expect(e.palingAwal, '16:45');
    expect(e.jamPulang, '17:00');
    expect(e.pastiDitolak, isTrue);
    expect(_hitung('16:45', server: '16:45'), isNull);
  });

  test('jam server menang atas jam HP yang salah', () {
    expect(_hitung('14:50', server: '16:50'), isNull);
    expect(_hitung('18:00', server: '16:00')!.pastiDitolak, isTrue);
  });

  test('tanpa jam server atau tanpa snapshot: tetap boleh mencoba', () {
    expect(_hitung('16:00')!.pastiDitolak, isFalse);
    expect(_hitung('16:00', server: '16:00', snapshot: false)!.pastiDitolak,
        isFalse);
  });

  test('lembur lewat tengah malam bukan terlalu awal', () {
    expect(_hitung('00:30', server: '00:30'), isNull);
  });

  test('shift malam', () {
    expect(_hitung('23:00', masuk: '22:00', pulang: '05:00')!.palingAwal,
        '04:45');
    expect(_hitung('04:50', masuk: '22:00', pulang: '05:00'), isNull);
  });

  test('jam shift belum termuat: tidak memblokir', () {
    final e = EarlyCheckout.hitung(
        jamMasuk: null,
        jamPulang: null,
        toleransiPulang: 0,
        dariSnapshot: false,
        jamHp: _d('10:00'),
        jamServer: _d('10:00'))!;
    expect(e.palingAwal, isNull);
    expect(e.pastiDitolak, isFalse);
  });
}
