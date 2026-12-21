import 'package:http/http.dart' as http;

import '../config/api_config.dart';
import 'api_client.dart';
import 'session_service.dart';

/// Cara membuka satu file milik server.
class FileRef {
  /// URL absolut yang diminta.
  final String url;

  /// Header yang wajib dikirim (Authorization). Kosong untuk URL luar.
  final Map<String, String> headers;

  /// Kunci cache gambar: path asli (BUKAN URL bertanda tangan) supaya cache
  /// tetap kena walau URL tanda tangan berganti.
  final String cacheKey;

  const FileRef(this.url, this.headers, this.cacheKey);
}

/// Satu pintu akses file privat backend (kontrak sprint7 "Akses file").
///
/// `/uploads/*` dan `/api/mobile/files/:id` menjawab 404 tanpa autentikasi,
/// jadi setiap permintaan file dari dalam app membawa
/// `Authorization: Bearer <token staff>`. Untuk sesuatu yang dibuka DI LUAR
/// app (peramban eksternal, berbagi) pakai [signedUrl].
class FileAccess {
  const FileAccess._();

  static const fotoTidakTersedia = 'Foto tidak tersedia';
  static const dokumenTidakTersedia = 'Dokumen tidak tersedia';

  /// Origin backend tanpa akhiran `/api`.
  static String get origin =>
      ApiConfig.baseUrl.replaceFirst(RegExp(r'/api/?$'), '');

  /// File id Drive dari bentuk-bentuk URL yang biasa dibagikan. Null bila
  /// bukan URL Drive.
  static String? driveFileId(String url) {
    if (url.isEmpty) return null;
    for (final re in [
      RegExp(r'/file/d/([a-zA-Z0-9_-]{10,})'),
      RegExp(r'/d/([a-zA-Z0-9_-]{10,})'),
      RegExp(r'[?&]id=([a-zA-Z0-9_-]{10,})'),
    ]) {
      final m = re.firstMatch(url);
      if (m != null) return m.group(1);
    }
    return null;
  }

  /// Path `/uploads/...` dari path relatif atau URL absolut; null bila bukan.
  static String? uploadsPath(String url) {
    if (url.startsWith('/uploads/')) return url;
    final uri = Uri.tryParse(url);
    if (uri != null && uri.hasScheme && uri.path.startsWith('/uploads/')) {
      return uri.path;
    }
    return null;
  }

  /// Tentukan URL + header untuk [remoteUrl] dengan [token]. Null bila
  /// [remoteUrl] kosong. Murni (diuji).
  static FileRef? resolve(String remoteUrl, String? token) {
    if (remoteUrl.isEmpty) return null;
    final auth = <String, String>{
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
    final drive = driveFileId(remoteUrl);
    if (drive != null) {
      return FileRef('${ApiConfig.baseUrl}/mobile/files/$drive', auth,
          'drive:$drive');
    }
    if (remoteUrl.startsWith('/')) {
      return FileRef('$origin$remoteUrl', auth, remoteUrl);
    }
    final up = uploadsPath(remoteUrl);
    if (up != null) {
      // URL absolut ke /uploads milik backend (host boleh beda dari config).
      return FileRef(remoteUrl, auth, up);
    }
    // URL luar (data contoh dsb.): apa adanya, tanpa membocorkan token.
    return FileRef(remoteUrl, const {}, remoteUrl);
  }

  /// [resolve] dengan token staff dari secure storage.
  static Future<FileRef?> resolveForSession(String remoteUrl) async =>
      resolve(remoteUrl, await SessionService.getToken());

  /// Unduh byte file privat. Melempar [ApiException]; 404 berarti file tidak
  /// ada / tidak berwenang.
  static Future<List<int>> fetchBytes(String remoteUrl,
      {http.Client? client}) async {
    final ref = await resolveForSession(remoteUrl);
    if (ref == null) throw ApiException('File tidak ditemukan.', statusCode: 404);
    final c = client ?? http.Client();
    try {
      final res = await c
          .get(Uri.parse(ref.url), headers: ref.headers)
          .timeout(ApiConfig.timeout);
      if (res.statusCode >= 200 && res.statusCode < 300) return res.bodyBytes;
      throw ApiException('File tidak ditemukan.', statusCode: res.statusCode);
    } finally {
      if (client == null) c.close();
    }
  }

  /// URL bertanda tangan (`POST /api/files/sign`) untuk dibuka di luar app.
  /// Null bila tidak berwenang / bukan file lokal. Jangan disimpan atau
  /// di-log (capability URL, berlaku ~10 menit).
  static Future<String?> signedUrl(String remoteUrl) async {
    final path = uploadsPath(remoteUrl);
    if (path == null) return null;
    final res = await ApiClient.instance
        .post('/files/sign', body: {'urls': [remoteUrl]});
    final items = (res.asMap['items'] as List?) ?? const [];
    if (items.isEmpty || items.first is! Map) return null;
    final s = (items.first as Map)['signedUrl'];
    if (s is! String || s.isEmpty) return null;
    return '$origin$s';
  }
}
