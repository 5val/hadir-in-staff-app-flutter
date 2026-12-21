import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config/api_config.dart';
import '../models/subscription_info.dart';
import 'session_expiry.dart';
import 'session_service.dart';
import 'subscription_gate.dart';

/// Dilempar saat sebuah request gagal — baik karena error jaringan maupun
/// karena backend mengembalikan `success: false` / status non-2xx.
/// [message] sudah dalam bahasa yang siap ditampilkan ke pengguna.
class ApiException implements Exception {
  final String message;
  final int? statusCode;

  /// Field `code` pada 403 gerbang langganan/akun (lihat [SubscriptionCodes]).
  /// Null untuk error biasa — termasuk 403 "tidak berwenang atas data ini".
  final String? code;

  /// Kontak agent dari body 403 gerbang (bisa kosong).
  final SubscriptionKontak? kontak;
  final String? subscriptionStatus;
  final String? subscriptionEnd;

  /// Server tidak terjangkau (tanpa koneksi / timeout / gangguan jaringan),
  /// BUKAN penolakan dari server. Dipakai absen offline untuk memutuskan
  /// apakah kejadian boleh masuk antrean.
  final bool isNetworkError;

  ApiException(this.message,
      {this.statusCode,
      this.code,
      this.kontak,
      this.subscriptionStatus,
      this.subscriptionEnd,
      this.isNetworkError = false});

  bool get isUnauthorized => statusCode == 401;

  /// 403 gerbang langganan/akun (read_only, locked, archived, suspended).
  bool get isSubscriptionGate => SubscriptionCodes.isGateCode(code);

  /// Gerbang yang mengunci seluruh app (bukan sekadar mode baca).
  bool get isSubscriptionBlocking => SubscriptionCodes.isBlocking(code);

  bool get isSubscriptionReadOnly => code == SubscriptionCodes.readOnly;

  @override
  String toString() => message;
}

/// Hasil terurai dari respons backend berformat standar:
/// `{ "success": true, "data": ..., "pagination": {...} }`.
class ApiResponse {
  /// Isi field `data` (bisa Map, List, atau null).
  final dynamic data;

  /// Field `pagination` bila endpoint mengembalikan daftar berhalaman.
  final Map<String, dynamic>? pagination;

  const ApiResponse({this.data, this.pagination});

  /// Akses `data` sebagai objek tunggal.
  Map<String, dynamic> get asMap =>
      data is Map ? Map<String, dynamic>.from(data as Map) : <String, dynamic>{};

  /// Akses `data` sebagai daftar objek.
  List<Map<String, dynamic>> get asList => data is List
      ? (data as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList()
      : <Map<String, dynamic>>[];
}

/// Klien HTTP tunggal untuk seluruh aplikasi.
///
/// - Menyisipkan header `Authorization: Bearer <token>` otomatis (token dari
///   [SessionService]) kecuali `auth: false`.
/// - Mem-parsing amplop respons standar backend menjadi [ApiResponse].
/// - Menerjemahkan error jaringan menjadi [ApiException] berbahasa manusia.
class ApiClient {
  ApiClient._();
  static final ApiClient instance = ApiClient._();

  /// Kegagalan jaringan terakhir (null = request terakhir berhasil). Selama
  /// [recentFailureWindow], request memakai [fastTimeout] supaya HP tanpa
  /// sinyal tidak menunggu 20 detik di tiap panggilan.
  static DateTime? _lastNetworkFailure;
  static const Duration recentFailureWindow = Duration(minutes: 2);
  static const Duration fastTimeout = Duration(seconds: 8);

  /// Dipanggil tiap request ber-auth sukses (sinyal "server terjangkau").
  /// Dipakai sinkron antrean offline. Dapat diganti di test.
  static void Function()? onServerReachable;

  Duration _effectiveTimeout(Duration? explicit) {
    if (explicit != null) return explicit;
    final f = _lastNetworkFailure;
    if (f != null && DateTime.now().difference(f) < recentFailureWindow) {
      return fastTimeout;
    }
    return ApiConfig.timeout;
  }

  /// Hanya test.
  static void resetNetworkStateForTest() => _lastNetworkFailure = null;

  Future<Map<String, String>> _headers({required bool auth}) async {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (auth) {
      final token = await SessionService.getToken();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }
    return headers;
  }

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    final normalized = path.startsWith('/') ? path : '/$path';
    Map<String, String>? qp;
    if (query != null && query.isNotEmpty) {
      qp = <String, String>{};
      query.forEach((key, value) {
        if (value != null && value.toString().isNotEmpty) {
          qp![key] = value.toString();
        }
      });
      if (qp.isEmpty) qp = null;
    }
    return Uri.parse('${ApiConfig.baseUrl}$normalized').replace(queryParameters: qp);
  }

  Future<ApiResponse> get(String path,
          {Map<String, dynamic>? query,
              bool auth = true,
              bool logoutOn401 = true,
              Duration? timeout}) =>
      _send(
          () async =>
              http.get(_uri(path, query), headers: await _headers(auth: auth)),
          auth: auth && logoutOn401,
          timeout: timeout);

  Future<ApiResponse> post(String path,
          {Object? body,
          bool auth = true,
          bool logoutOn401 = true,
          Duration? timeout,
          Map<String, String>? headers}) =>
      _send(
          () async => http.post(_uri(path),
              headers: {...await _headers(auth: auth), ...?headers},
              body: jsonEncode(body ?? {})),
          auth: auth && logoutOn401,
          writePath: auth ? path : null,
          timeout: timeout);

  Future<ApiResponse> put(String path,
          {Object? body, bool auth = true, bool logoutOn401 = true}) =>
      _send(
          () async => http.put(_uri(path),
              headers: await _headers(auth: auth),
              body: jsonEncode(body ?? {})),
          auth: auth && logoutOn401,
          writePath: auth ? path : null);

  Future<ApiResponse> patch(String path,
          {Object? body, bool auth = true, bool logoutOn401 = true}) =>
      _send(
          () async => http.patch(_uri(path),
              headers: await _headers(auth: auth),
              body: jsonEncode(body ?? {})),
          auth: auth && logoutOn401,
          writePath: auth ? path : null);

  Future<ApiResponse> delete(String path,
          {Object? body, bool auth = true, bool logoutOn401 = true}) =>
      _send(
          () async => http.delete(_uri(path),
              headers: await _headers(auth: auth),
              body: jsonEncode(body ?? {})),
          auth: auth && logoutOn401,
          writePath: auth ? path : null);

  /// GET untuk respons biner (mis. PDF slip gaji). Non-2xx dipetakan ke
  /// [ApiException] dengan pesan dari server, sama seperti request JSON.
  Future<Uint8List> getBytes(String path,
          {Map<String, dynamic>? query, bool auth = true}) async =>
      (await getFile(path, query: query, auth: auth)).bytes;

  /// Seperti [getBytes] tetapi juga mengembalikan header `content-type`.
  Future<({Uint8List bytes, String? contentType})> getFile(String path,
      {Map<String, dynamic>? query, bool auth = true}) async {
    final res = await _execute(() async {
      final headers = await _headers(auth: auth);
      headers['Accept'] = '*/*';
      return http.get(_uri(path, query), headers: headers);
    });
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return (bytes: res.bodyBytes, contentType: res.headers['content-type']);
    }

    dynamic decoded;
    try {
      decoded = res.body.isNotEmpty ? jsonDecode(res.body) : null;
    } catch (_) {
      decoded = null;
    }
    if (auth && res.statusCode == 401) _notifyUnauthorized();
    throw _failure(decoded, res.statusCode);
  }

  /// Menjalankan request dan menerjemahkan error jaringan menjadi
  /// [ApiException] berbahasa manusia (dipakai [_send] dan [getBytes]).
  Future<http.Response> _execute(Future<http.Response> Function() request,
      {Duration? timeout}) async {
    try {
      final res = await request().timeout(_effectiveTimeout(timeout));
      _lastNetworkFailure = null;
      return res;
    } on SocketException {
      _lastNetworkFailure = DateTime.now();
      throw ApiException(
          'Tidak dapat terhubung ke server. Pastikan HP dan komputer berada di jaringan WiFi yang sama.',
          isNetworkError: true);
    } on TimeoutException {
      _lastNetworkFailure = DateTime.now();
      throw ApiException('Koneksi ke server timeout. Coba lagi.',
          isNetworkError: true);
    } on http.ClientException catch (e) {
      _lastNetworkFailure = DateTime.now();
      throw ApiException('Gangguan jaringan: ${e.message}',
          isNetworkError: true);
    } catch (e) {
      _lastNetworkFailure = DateTime.now();
      throw ApiException('Terjadi kesalahan jaringan.', isNetworkError: true);
    }
  }

  /// Catatan [logoutOn401]: set `false` untuk request ber-auth yang 401-nya
  /// berarti "kredensial yang diketik salah", bukan sesi habis (mis.
  /// set-passcode dengan passcode lama salah).
  ///
  /// 401 pada request ber-auth = JWT kedaluwarsa/dicabut -> logout terpadu.
  /// 403 SENGAJA tidak ikut (backend memakainya untuk "tidak berwenang atas
  /// data ini", sesi tetap valid). Satu-satunya 403 yang ditangani global
  /// adalah yang membawa `code` gerbang langganan/akun -> [SubscriptionGate]
  /// (lihat [_failure]). Fire-and-forget; dedup ada di handler.
  void _notifyUnauthorized() {
    unawaited(SessionExpiry.handleUnauthorized());
  }

  Future<ApiResponse> _send(Future<http.Response> Function() request,
      {required bool auth, String? writePath, Duration? timeout}) async {
    // Mode baca saja (langganan read_only): jangan memanggil endpoint tulis
    // sama sekali — server pasti menolaknya (403). Hanya request ber-auth;
    // login/OTP (auth:false) selalu diserahkan ke server.
    // ([writePath] sudah null untuk request auth:false.)
    if (writePath != null && SubscriptionGate.blocksWrite(writePath)) {
      throw SubscriptionGate.readOnlyException();
    }
    final res = await _execute(request, timeout: timeout);

    dynamic decoded;
    if (res.body.isNotEmpty) {
      try {
        decoded = jsonDecode(res.body);
      } catch (_) {
        decoded = null;
      }
    }

    final ok = res.statusCode >= 200 && res.statusCode < 300;

    if (ok && !(decoded is Map && decoded['success'] == false)) {
      if (auth) onServerReachable?.call();
      if (decoded is Map) {
        return ApiResponse(
          data: decoded.containsKey('data') ? decoded['data'] : decoded,
          pagination: decoded['pagination'] is Map
              ? Map<String, dynamic>.from(decoded['pagination'] as Map)
              : null,
        );
      }
      return ApiResponse(data: decoded);
    }

    if (auth && res.statusCode == 401) _notifyUnauthorized();
    throw _failure(decoded, res.statusCode);
  }

  /// Membangun [ApiException] dari respons gagal. 403 ber-`code` gerbang
  /// langganan/akun ikut diserahkan ke [SubscriptionGate] (global, dedup) —
  /// 403 tanpa `code` tetap "tidak berwenang" biasa dan TIDAK disentuh.
  ApiException _failure(dynamic decoded, int statusCode) {
    String? code;
    SubscriptionKontak? kontak;
    String? status;
    String? end;
    if (statusCode == 403 && decoded is Map) {
      final c = decoded['code'];
      if (c is String && SubscriptionCodes.isGateCode(c)) {
        code = c;
        kontak = SubscriptionKontak.fromJson(decoded['kontak']);
        status = decoded['subscriptionStatus']?.toString();
        end = decoded['subscriptionEnd']?.toString();
      }
    }
    final e = ApiException(
      _errorMessage(decoded, statusCode),
      statusCode: statusCode,
      code: code,
      kontak: kontak,
      subscriptionStatus: status,
      subscriptionEnd: end,
    );
    if (e.isSubscriptionGate) SubscriptionGate.handle(e);
    return e;
  }

  String _errorMessage(dynamic decoded, int statusCode) {
    if (decoded is Map) {
      final msg = decoded['error'] ?? decoded['message'];
      if (msg != null && msg.toString().isNotEmpty) return msg.toString();
    }
    if (statusCode == 401) return 'Sesi berakhir. Silakan masuk kembali.';
    if (statusCode == 403) return 'Anda tidak berwenang mengakses data ini.';
    if (statusCode == 404) return 'Data tidak ditemukan.';
    if (statusCode >= 500) return 'Server sedang bermasalah. Coba lagi nanti.';
    return 'Permintaan gagal (kode $statusCode).';
  }
}
