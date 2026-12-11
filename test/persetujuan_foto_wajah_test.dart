// Persetujuan foto wajah (11 Des 2026, RENCANA-KERJA-PERSETUJUAN-WAJAH Fase 2).
// Layar + parsing saja, tanpa jaringan: centang tidak tercentang dari awal,
// tombol mati sampai dicentang, tidak ada tombol Tolak, teks dari server.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hadirin_staff_app/screens/persetujuan_foto_wajah_screen.dart';
import 'package:hadirin_staff_app/services/persetujuan_service.dart';

final apiData = <String, dynamic>{
  'jenis': 'foto_wajah',
  'versi': '2026-12-11',
  'judul': 'Persetujuan penggunaan foto wajah',
  'pengantar': 'Sebelum memakai Hadir-In, baca dan setujui.',
  'poin': [
    {'judul': 'Data yang diambil', 'isi': 'Foto wajah saat absen.'},
    {'judul': 'Berapa lama disimpan', 'isi': 'Dihapus 90 hari setelah langganan berakhir.'},
  ],
  'centang': 'Saya sudah membaca dan menyetujui.',
  'tautanKebijakan': 'https://hadir-in.id/privacy-policy',
  'sudahSetuju': false,
  'disetujuiAt': null,
};

Future<void> pumpLayar(WidgetTester tester, {Future<void> Function()? onKeluar}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    home: PersetujuanFotoWajahScreen(
      data: PersetujuanFotoWajah.fromApi(apiData),
      onSetuju: () async {},
      onKeluar: onKeluar ?? () async {},
    ),
  ));
  await tester.pump();
}

ElevatedButton tombolLanjut(WidgetTester tester) =>
    tester.widget<ElevatedButton>(find.byKey(const Key('persetujuan-lanjut')));

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  test('fromApi membaca teks, poin, dan status', () {
    final d = PersetujuanFotoWajah.fromApi(apiData);
    expect(d.versi, '2026-12-11');
    expect(d.poin, hasLength(2));
    expect(d.poin.first.judul, 'Data yang diambil');
    expect(d.sudahSetuju, isFalse);
    expect(PersetujuanFotoWajah.fromApi({...apiData, 'sudahSetuju': true}).sudahSetuju, isTrue);
  });

  test('fromApi tahan field hilang', () {
    final d = PersetujuanFotoWajah.fromApi(const {});
    expect(d.poin, isEmpty);
    expect(d.sudahSetuju, isFalse);
  });

  testWidgets('menampilkan teks server; tombol mati sampai dicentang', (tester) async {
    await pumpLayar(tester);
    expect(find.text('Persetujuan penggunaan foto wajah'), findsOneWidget);
    expect(find.text('Data yang diambil'), findsOneWidget);
    expect(find.text('Dihapus 90 hari setelah langganan berakhir.'), findsOneWidget);
    expect(find.text('Saya sudah membaca dan menyetujui.'), findsOneWidget);

    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    expect(tombolLanjut(tester).onPressed, isNull);

    await tester.tap(find.byKey(const Key('persetujuan-centang')));
    await tester.pump();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    expect(tombolLanjut(tester).onPressed, isNotNull);

    // Centang bisa dibatalkan lagi.
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(tombolLanjut(tester).onPressed, isNull);
  });

  testWidgets('tidak ada tombol Tolak, ada Keluar dan tautan kebijakan', (tester) async {
    var keluar = 0;
    await pumpLayar(tester, onKeluar: () async => keluar++);
    expect(find.textContaining('Tolak'), findsNothing);
    expect(find.text('Baca kebijakan privasi lengkap'), findsOneWidget);
    await tester.tap(find.byKey(const Key('persetujuan-keluar')));
    await tester.pump();
    expect(keluar, 1);
  });

  testWidgets('tombol back tidak menutup layar', (tester) async {
    await pumpLayar(tester);
    final popScope = tester.widget<PopScope>(find.byType(PopScope));
    expect(popScope.canPop, isFalse);
  });
}
