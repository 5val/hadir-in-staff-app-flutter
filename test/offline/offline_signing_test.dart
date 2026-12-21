// Sprint 7 (absen offline): tanda tangan kejadian harus SAMA dengan vektor uji
// di kontrak backend (`docs/api-contracts/sprint7.md` A.4).
import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/offline/offline_signing.dart';

void main() {
  const secret = 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=';
  const foto = 'data:image/jpeg;base64,QUJD';

  String vectorCanonical() => OfflineSigning.canonical(
        idKejadian: '3f2b8c1e-5d4a-4e7b-9a10-2c6d8e0f1a23',
        staffId: 'clx1staff0001',
        deviceId: 'dev-9f8e7d6c5b4a',
        jenis: 'masuk',
        urutan: 12,
        jamHp: '2026-12-21T08:03:12.345+07:00',
        anchorServerTime: '2026-12-21T00:58:30.120Z',
        anchorToken: 'TOKEN_FROM_SERVER',
        anchorBootCount: 41,
        bootCount: 41,
        elapsedSinceAnchorMs: 273225,
        latitude: -6.2088,
        longitude: 106.8456,
        accuracy: 12.4,
        lokasiPalsu: false,
        livenessStatus: 'lolos',
        fotoString: foto,
      );

  test('canonical string matches the contract test vector line by line', () {
    expect(vectorCanonical(), [
      'HADIRIN-OFFLINE-V1',
      '3f2b8c1e-5d4a-4e7b-9a10-2c6d8e0f1a23',
      'clx1staff0001',
      'dev-9f8e7d6c5b4a',
      'masuk',
      '12',
      '2026-12-21T08:03:12.345+07:00',
      '2026-12-21T00:58:30.120Z',
      'TOKEN_FROM_SERVER',
      '41',
      '41',
      '273225',
      '-6.208800',
      '106.845600',
      '12',
      '0',
      'lolos',
      '8aaea11f65ce8bda38dd376b60575ac8a00294263f5d47cefb63a0b18467f8d2',
    ].join('\n'));
  });

  test('signature equals the contract vector', () {
    expect(OfflineSigning.sign(secret, vectorCanonical()),
        'yRCahs8QQEXzO5i4ZviYopmD5YmUB0+eabtPpERJ5/Y=');
  });

  test('foto hash is sha256 hex of the exact string', () {
    expect(OfflineSigning.sha256Hex(foto),
        '8aaea11f65ce8bda38dd376b60575ac8a00294263f5d47cefb63a0b18467f8d2');
  });

  test('missing optionals are written as a single dash, no trailing LF', () {
    final c = OfflineSigning.canonical(
      idKejadian: 'id',
      staffId: 's',
      deviceId: 'd',
      jenis: 'mulai_istirahat',
      urutan: 0,
      jamHp: 'j',
      anchorServerTime: 'a',
      anchorToken: 't',
      anchorBootCount: 1,
      bootCount: 2,
      elapsedSinceAnchorMs: null,
    );
    final lines = c.split('\n');
    expect(lines.length, 18);
    expect(lines.sublist(11), ['-', '-', '-', '-', '0', '-', '-']);
    expect(c.endsWith('\n'), isFalse);
  });

  test('accuracy rounds half up', () {
    String acc(double v) => OfflineSigning.canonical(
          idKejadian: 'i',
          staffId: 's',
          deviceId: 'd',
          jenis: 'masuk',
          urutan: 1,
          jamHp: 'j',
          anchorServerTime: 'a',
          anchorToken: 't',
          anchorBootCount: 0,
          bootCount: 0,
          elapsedSinceAnchorMs: 0,
          accuracy: v,
        ).split('\n')[14];
    expect(acc(12.4), '12');
    expect(acc(12.5), '13');
    expect(acc(0.2), '0');
  });
}
