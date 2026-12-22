import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hadirin_staff_app/services/offline/offline_storage.dart';
import 'package:hadirin_staff_app/services/offline/offline_sync.dart';
import 'package:hadirin_staff_app/services/offline/photo_crypto.dart';

import 'package:hadirin_staff_app/services/session_service.dart';
import 'offline_sync_test.dart' show ev, hasil;
import 'offline_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = OfflineEnv();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await env.setUp();
  });
  tearDown(() async => env.tearDown());

  final jpeg = Uint8List.fromList(List.generate(70000, (i) => (i * 31) % 256));

  test('round-trip; file is not plaintext; fresh nonce each time', () async {
    final a = '${env.dir.path}/a.enc';
    final b = '${env.dir.path}/b.enc';
    final sw = Stopwatch()..start();
    await PhotoCrypto.encryptToFile(jpeg, a);
    // ignore: avoid_print
    print('encrypt 70 KB: ${sw.elapsedMilliseconds} ms');
    await PhotoCrypto.encryptToFile(jpeg, b);
    final blobA = File(a).readAsBytesSync();
    expect(blobA.length, jpeg.length + 12 + 16);
    expect(blobA.sublist(12, 100), isNot(jpeg.sublist(0, 88)));
    expect(blobA.sublist(0, 12), isNot(File(b).readAsBytesSync().sublist(0, 12)));
    sw
      ..reset()
      ..start();
    expect(await PhotoCrypto.decryptFile(a), jpeg);
    // ignore: avoid_print
    print('decrypt 70 KB: ${sw.elapsedMilliseconds} ms');
  });

  test('wrong key and tampered file fail authentication', () async {
    final a = '${env.dir.path}/a.enc';
    await PhotoCrypto.encryptToFile(jpeg, a);
    final blob = File(a).readAsBytesSync();
    expect(PhotoCrypto.decryptBytes(blob, List.filled(32, 7)),
        throwsA(isA<PhotoCryptoException>()));
    final bad = Uint8List.fromList(blob)..[200] ^= 1;
    File(a).writeAsBytesSync(bad);
    expect(PhotoCrypto.decryptFile(a), throwsA(isA<PhotoCryptoException>()));
  });

  test('wiping the key makes photos unreadable', () async {
    final a = '${env.dir.path}/a.enc';
    await PhotoCrypto.encryptToFile(jpeg, a);
    expect(await OfflineStorage.instance.read(PhotoCrypto.keyStorageKey), isNotNull);
    await PhotoCrypto.wipeKey();
    expect(await OfflineStorage.instance.read(PhotoCrypto.keyStorageKey), isNull);
    expect(PhotoCrypto.decryptFile(a), throwsA(isA<PhotoCryptoException>()));
  });

  test('sync decrypts .enc photo, sends identical data URL, deletes file',
      () async {
    final a = '${env.dir.path}/id0.enc';
    await PhotoCrypto.encryptToFile(Uint8List.fromList([1, 2, 3]), a);
    await env.queue.add(ev(0, foto: a));
    Map<String, dynamic>? first;
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, e) async {
        first = e.first;
        return {
          'hasil': [hasil('id0', 'diterima')]
        };
      },
    );
    await svc.syncNow();
    expect(first!['foto'], 'data:image/jpeg;base64,AQID');
    expect(File(a).existsSync(), isFalse);
  });

  test('corrupted .enc drops event locally with notice, nothing sent', () async {
    final a = '${env.dir.path}/id0.enc';
    await PhotoCrypto.encryptToFile(jpeg, a);
    final blob = File(a).readAsBytesSync()..[50] ^= 1;
    File(a).writeAsBytesSync(blob);
    await env.queue.add(ev(0, foto: a));
    final svc = OfflineSyncService(
        queue: env.queue, sender: (s, d, e) async => fail('must not send'));
    await svc.syncNow();
    expect(env.queue.countFor('staff1'), 0);
    expect(svc.notices.single.status, 'ditolak');
    expect(svc.notices.single.message, contains('rusak'));
    expect(File(a).existsSync(), isFalse);
  });

  test('deliberate logout wipes key + photos; 401 (keepOffline) keeps them',
      () async {
    final a = '${env.dir.path}/id0.enc';
    await PhotoCrypto.encryptToFile(jpeg, a);
    await env.queue.add(ev(0, foto: a));
    await SessionService.clearSession(keepOffline: true);
    expect(await OfflineStorage.instance.read(PhotoCrypto.keyStorageKey), isNotNull);
    expect(File(a).existsSync(), isTrue);

    
    await SessionService.saveStaffId('staff1');
    await SessionService.clearSession();
    expect(await OfflineStorage.instance.read(PhotoCrypto.keyStorageKey), isNull);
    expect(File(a).existsSync(), isFalse);
  });
}
