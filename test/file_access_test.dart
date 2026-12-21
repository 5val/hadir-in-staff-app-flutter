import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/file_access.dart';

void main() {
  group('FileAccess.resolve', () {
    test('/uploads path gets origin + bearer, cache key = original path', () {
      final r = FileAccess.resolve('/uploads/PT%20A/x.jpg', 'tok')!;
      expect(r.url, '${FileAccess.origin}/uploads/PT%20A/x.jpg');
      expect(r.headers, {'Authorization': 'Bearer tok'});
      expect(r.cacheKey, '/uploads/PT%20A/x.jpg');
    });

    test('absolute /uploads URL keeps auth header', () {
      final r = FileAccess.resolve(
          'https://api.hadir-in.id/uploads/a/b.jpg?x=1', 'tok')!;
      expect(r.headers['Authorization'], 'Bearer tok');
      expect(r.cacheKey, '/uploads/a/b.jpg');
    });

    test('Drive URL goes through authenticated proxy', () {
      final r = FileAccess.resolve(
          'https://drive.google.com/file/d/abcdefghij1234/view', 'tok')!;
      expect(r.url, endsWith('/mobile/files/abcdefghij1234'));
      expect(r.headers['Authorization'], 'Bearer tok');
    });

    test('external URL never receives the token', () {
      final r = FileAccess.resolve('https://example.com/a.png', 'tok')!;
      expect(r.headers, isEmpty);
    });

    test('empty url and missing token', () {
      expect(FileAccess.resolve('', 'tok'), isNull);
      expect(FileAccess.resolve('/uploads/a.jpg', null)!.headers, isEmpty);
    });
  });
}
