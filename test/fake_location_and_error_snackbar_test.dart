import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/fake_location_recheck.dart';
import 'package:hadirin_staff_app/widgets/error_snackbar.dart';

void main() {
  group('FakeLocationRecheck', () {
    testWidgets('membaca ulang sampai lokasi palsu hilang, lalu berhenti',
        (t) async {
      var baca = 0;
      late FakeLocationRecheck r;
      r = FakeLocationRecheck(() async {
        baca++;
        r.update(baca < 3);
      });
      r.update(true);
      await t.pump(const Duration(seconds: 4));
      expect(baca, 0);
      await t.pump(const Duration(seconds: 1));
      expect(baca, 1);
      await t.pump(const Duration(seconds: 5));
      await t.pump(const Duration(seconds: 5));
      expect(baca, 3);
      await t.pump(const Duration(seconds: 30));
      expect(baca, 3);
    });

    testWidgets('lokasi asli: tidak pernah membaca GPS tambahan', (t) async {
      var baca = 0;
      final r = FakeLocationRecheck(() async => baca++);
      r.update(false);
      await t.pump(const Duration(seconds: 30));
      expect(baca, 0);
    });

    testWidgets('pembacaan gagal tetap dicoba lagi; dispose menghentikan',
        (t) async {
      var baca = 0;
      final r = FakeLocationRecheck(() async {
        baca++;
        throw Exception('GPS');
      });
      r.update(true);
      await t.pump(const Duration(seconds: 5));
      await t.pump(const Duration(seconds: 5));
      expect(baca, 2);
      r.dispose();
      await t.pump(const Duration(seconds: 30));
      expect(baca, 2);
    });

    testWidgets('app di latar belakang: GPS tidak dibaca', (t) async {
      var baca = 0;
      final r = FakeLocationRecheck(() async => baca++);
      r.update(true);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump(const Duration(seconds: 10));
      expect(baca, 0);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump(const Duration(seconds: 5));
      expect(baca, 1);
      r.dispose();
    });
  });

  testWidgets('pesan gagal: menggantikan pesan lain, 8 detik, bisa ditutup',
      (t) async {
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    }))));
    ScaffoldMessenger.of(ctx)
        .showSnackBar(const SnackBar(content: Text('pesan lama')));
    await t.pumpAndSettle();
    showErrorSnackbar(ctx, 'gagal simpan');
    await t.pumpAndSettle();
    expect(find.text('pesan lama'), findsNothing);
    await t.pump(const Duration(seconds: 6));
    expect(find.text('gagal simpan'), findsOneWidget);
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    expect(find.text('gagal simpan'), findsNothing);
  });
}
