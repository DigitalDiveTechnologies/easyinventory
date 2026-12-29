import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html;

const defaultServer = String.fromEnvironment('INVENTORY_URL',
    defaultValue: 'https://digitaldivetech-001-site6.gtempurl.com');

enum ApiProblem { signIn, forbidden, network, server, invalidResponse, invalidServer }

class InventoryException implements Exception {
  const InventoryException(this.problem, this.message);
  final ApiProblem problem;
  final String message;

  bool get accessLost =>
      problem == ApiProblem.signIn || problem == ApiProblem.forbidden;

  @override
  String toString() => message;
}

/// Only the exact HTTPS origin entered on the login screen may receive requests.
Uri inventoryOrigin(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    throw const InventoryException(ApiProblem.invalidServer,
        'Enter an HTTPS server address without a path, login or parameters.');
  }
  return uri.replace(path: '/');
}

class InventorySession {
  InventorySession(Set<String> grants, this.antiForgeryToken)
      : features = Set.unmodifiable(grants);
  final Set<String> features;
  final String antiForgeryToken;
  bool has(String grant) => features.contains(grant);
}

class ProductRow {
  const ProductRow({
    required this.id,
    required this.name,
    required this.barcode,
    required this.salePrice,
    required this.stock,
    required this.perPack,
    required this.saleable,
  });

  factory ProductRow.fromJson(Map<String, dynamic> json) => ProductRow(
        id: _identifier(json['id']),
        name: _displayText(json['name'], 'Unnamed product'),
        barcode: _optionalString(json['barcode']),
        salePrice: _optionalNumber(json['salePrice']),
        stock: _optionalNumber(json['stock']),
        perPack: _optionalNumber(json['perPack']),
        saleable: json['saleable'] == null
            ? null
            : json['saleable'] is bool
                ? json['saleable'] as bool
                : throw const FormatException('Invalid product flag'),
      );
  final String id, name;
  final String? barcode;
  final num? salePrice, stock, perPack;
  final bool? saleable;
}

class SaleRow {
  const SaleRow({required this.id, required this.date, required this.total});
  factory SaleRow.fromJson(Map<String, dynamic> json) => SaleRow(
        id: _identifier(json['id']),
        // Do not invent a timezone: display the exact returned server date.
        date: _displayText(json['date'], 'Date not recorded'),
        total: _optionalNumber(json['total']) ??
            (throw const FormatException('Missing sale total')),
      );
  final String id, date;
  final num total;
}

class InventoryPage<T> {
  const InventoryPage(
      {required this.items, required this.page, required this.hasMore});
  final List<T> items;
  final int page;
  final bool hasMore;
}

String _requiredString(dynamic value) {
  if (value is! String || value.trim().isEmpty) {
    throw const FormatException('Missing required text');
  }
  return value;
}

String _displayText(dynamic value, String missing) {
  if (value == null || (value is String && value.trim().isEmpty)) {
    return missing;
  }
  return _requiredString(value);
}

String _identifier(dynamic value) {
  if (value is String && value.isNotEmpty) return value;
  if (value is int) return value.toString();
  throw const FormatException('Missing id');
}

String? _optionalString(dynamic value) {
  if (value == null) return null;
  return value is String
      ? value
      : throw const FormatException('Invalid text value');
}

num? _optionalNumber(dynamic value) {
  if (value == null) return null;
  if (value is num && value.isFinite) return value;
  throw const FormatException('Invalid numeric value');
}

class InventoryResponse {
  const InventoryResponse(this.status, this.body, this.contentType);
  final int status;
  final String body, contentType;
  bool get isRedirect => status >= 300 && status < 400;
}

/// Separate the transport from protocol logic for offline synthetic testability.
abstract interface class InventoryTransport {
  Future<InventoryResponse> request(String method, Uri uri,
      {Map<String, String>? form});
  void close();
}

/// An in-memory cookie jar. Never write cookies, credentials or data to disk.
/// The jar is bound to exactly one origin and requests never follow redirects.
class NativeInventoryTransport implements InventoryTransport {
  NativeInventoryTransport(Uri origin)
      : origin = inventoryOrigin(origin.toString()),
        _client = HttpClient() {
    _client.connectionTimeout = const Duration(seconds: 15);
    // Deliberately do not override badCertificateCallback.
  }

  final Uri origin;
  final HttpClient _client;
  final Map<String, _StoredCookie> _cookies = {};
  bool _closed = false;

  static bool _sameOrigin(Uri a, Uri b) =>
      a.scheme == b.scheme &&
      a.host == b.host &&
      a.port == b.port &&
      b.userInfo.isEmpty;

  @override
  Future<InventoryResponse> request(String method, Uri uri,
      {Map<String, String>? form}) async {
    if (_closed || !_sameOrigin(origin, uri)) {
      throw const InventoryException(
          ApiProblem.invalidServer, 'Unsafe server request was blocked.');
    }
    try {
      final req = await _client
          .openUrl(method, uri)
          .timeout(const Duration(seconds: 20));
      req.followRedirects = false;
      req.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      req.headers.set(HttpHeaders.acceptHeader, 'application/json, text/html');
      final now = DateTime.now();
      _cookies.removeWhere((_, value) => value.expired(now));
      for (final stored in _cookies.values) {
        if (stored.matches(uri.path)) {
          req.cookies.add(Cookie(stored.cookie.name, stored.cookie.value));
        }
      }
      if (form != null) {
        req.headers.contentType =
            ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
        req.write(form.entries
            .map((entry) =>
                '${Uri.encodeQueryComponent(entry.key)}=${Uri.encodeQueryComponent(entry.value)}')
            .join('&'));
      }
      final response = await req.close().timeout(const Duration(seconds: 20));
      for (final cookie in response.cookies) {
        final domain = cookie.domain?.replaceFirst(RegExp(r'^\.'), '').toLowerCase();
        final host = uri.host.toLowerCase();
        if (domain != null &&
            domain.isNotEmpty &&
            host != domain &&
            !host.endsWith('.$domain')) {
          continue;
        }
        final defaultPath = uri.path.lastIndexOf('/') > 0
            ? uri.path.substring(0, uri.path.lastIndexOf('/'))
            : '/';
        final path = cookie.path?.startsWith('/') == true
            ? cookie.path!
            : defaultPath;
        final key = '${cookie.name}|$path';
        final stored = _StoredCookie(cookie, path, now);
        if (stored.expired(now)) {
          _cookies.remove(key);
        } else {
          _cookies[key] = stored;
        }
      }
      const limit = 2 * 1024 * 1024;
      final bytes = <int>[];
      await for (final chunk
          in response.timeout(const Duration(seconds: 20))) {
        if (bytes.length + chunk.length > limit) {
          throw const InventoryException(
              ApiProblem.invalidResponse, 'The server response was too large.');
        }
        bytes.addAll(chunk);
      }
      return InventoryResponse(response.statusCode, utf8.decode(bytes),
          response.headers.contentType?.mimeType ?? '');
    } on InventoryException {
      rethrow;
    } catch (_) {
      // Avoid logging server text, credentials, URLs, headers or raw exceptions.
      throw const InventoryException(ApiProblem.network,
          'Could not connect securely. Check the address and connection.');
    }
  }

  @override
  void close() {
    _closed = true;
    _cookies.clear();
    _client.close(force: true);
  }
}

class _StoredCookie {
  _StoredCookie(this.cookie, this.path, this.receivedAt);
  final Cookie cookie;
  final String path;
  final DateTime receivedAt;
  bool expired(DateTime now) =>
      cookie.maxAge != null
          ? cookie.maxAge! <= 0 ||
              !receivedAt.add(Duration(seconds: cookie.maxAge!)).isAfter(now)
          : cookie.expires != null && !cookie.expires!.isAfter(now);
  bool matches(String requestPath) =>
      requestPath == path ||
      (requestPath.startsWith(path) &&
          (path.endsWith('/') || requestPath[path.length] == '/'));
}

class InventoryApi {
  factory InventoryApi(String server, {InventoryTransport? transport}) {
    final origin = inventoryOrigin(server);
    return InventoryApi._(origin, transport ?? NativeInventoryTransport(origin));
  }
  InventoryApi._(this.origin, this._transport);
  final Uri origin;
  final InventoryTransport _transport;
  InventorySession? _session;
  InventorySession? get currentSession => _session;

  Uri _uri(String path, [Map<String, String>? query]) =>
      origin.replace(path: path, queryParameters: query);
  Uri get webPosUrl => _uri('/SOSR/Create');

  Future<InventorySession> signIn(String login, String password) async {
    _session = null;
    try {
      final form = await _transport.request('GET', _uri('/UserManagement/Login'));
      _check(form);
      if (form.contentType != 'text/html') {
        throw const InventoryException(
            ApiProblem.invalidResponse, 'Inventory sign-in form was not returned.');
      }
      final token = html
          .parse(form.body)
          .querySelector('input[name="__RequestVerificationToken"]')
          ?.attributes['value'];
      if (token == null || token.isEmpty) {
        throw const InventoryException(ApiProblem.invalidResponse,
            'The sign-in form is missing its security token.');
      }
      final result =
          await _transport.request('POST', _uri('/UserManagement/Login'), form: {
        'Login': login,
        'Password': password,
        '__RequestVerificationToken': token,
      });
      // Existing MVC login redirects when successful. Do not follow that URL.
      // Always prove the session using the licensed same-origin JSON endpoint.
      if (!result.isRedirect) _check(result);
      return await refreshSession();
    } catch (_) {
      close();
      rethrow;
    }
  }

  Future<InventorySession> refreshSession() async {
    _session = null;
    final response =
        await _transport.request('GET', _uri('/InventoryMobile/Session'));
    final data = _json(response);
    try {
      if (data['authenticated'] != true) {
        throw const InventoryException(
            ApiProblem.signIn, 'Your sign-in or subscription is unavailable.');
      }
      final features = data['features'];
      if (features is! List || features.any((value) => value is! String)) {
        throw const FormatException('Invalid grants');
      }
      final token = _requiredString(data['antiForgeryToken']);
      return _session = InventorySession(features.cast<String>().toSet(), token);
    } on FormatException {
      throw const InventoryException(
          ApiProblem.invalidResponse, 'The session response was not recognized.');
    }
  }

  Future<InventoryPage<ProductRow>> products(
          {required int page, String q = ''}) =>
      _readPage('/InventoryMobile/Products', 'products.View', page, q,
          ProductRow.fromJson);

  Future<InventoryPage<ProductRow>> stock(
          {required int page, String q = ''}) =>
      _readPage('/InventoryMobile/Stock', 'stock.View', page, q,
          ProductRow.fromJson);

  Future<InventoryPage<SaleRow>> sales({required int page}) =>
      _readPage('/InventoryMobile/Sales', 'sales.View', page, '', SaleRow.fromJson);

  Future<InventoryPage<T>> _readPage<T>(String path, String grant, int page,
      String query, T Function(Map<String, dynamic>) parse) async {
    if (_session?.has(grant) != true) {
      throw const InventoryException(
          ApiProblem.forbidden, 'Your subscription does not allow this feature.');
    }
    if (page < 1 || page > 10000) {
      throw const InventoryException(
          ApiProblem.invalidResponse, 'The page number is invalid.');
    }
    final trimmed = query.trim();
    final response = await _transport.request('GET', _uri(path, {
      'page': page.toString(),
      if (trimmed.isNotEmpty) 'q': trimmed,
    }));
    Map<String, dynamic> data;
    try {
      data = _json(response);
    } on InventoryException catch (error) {
      if (error.accessLost) close();
      rethrow;
    }
    try {
      final rows = data['items'];
      final hasMore = data['hasMore'];
      if (rows is! List || data['page'] != page || hasMore is! bool ||
          rows.length > 1000 || (rows.isEmpty && hasMore)) {
        throw const FormatException('Invalid page metadata');
      }
      final converted = rows.map((item) {
        if (item is! Map<String, dynamic>) {
          throw const FormatException('Invalid list item');
        }
        return parse(item);
      }).toList(growable: false);
      return InventoryPage(
          items: List.unmodifiable(converted), page: page, hasMore: hasMore);
    } on FormatException {
      throw const InventoryException(ApiProblem.invalidResponse,
          'The list response was invalid. No demo data is shown.');
    }
  }

  Map<String, dynamic> _json(InventoryResponse response) {
    _check(response);
    if (response.contentType != 'application/json') {
      throw const InventoryException(ApiProblem.invalidResponse,
          'Expected Inventory JSON. The mobile API may not be deployed.');
    }
    try {
      final parsed = jsonDecode(response.body);
      if (parsed is! Map<String, dynamic>) {
        throw const FormatException('Not a JSON object');
      }
      return parsed;
    } on FormatException {
      throw const InventoryException(
          ApiProblem.invalidResponse, 'The server response was not recognized.');
    }
  }

  static void _check(InventoryResponse response) {
    if (response.status == 401 || response.isRedirect) {
      throw const InventoryException(
          ApiProblem.signIn, 'Sign in again to continue.');
    }
    if (response.status == 403) {
      throw const InventoryException(ApiProblem.forbidden,
          'Access denied. Check your license or permissions and sign in again.');
    }
    if (response.status == 404) {
      throw const InventoryException(ApiProblem.server,
          'The mobile API is not available at this server.');
    }
    if (response.status != 200) {
      throw const InventoryException(
          ApiProblem.server, 'Inventory could not complete the request.');
    }
  }

  Future<void> signOut() async {
    try {
      final token = _session?.antiForgeryToken;
      if (token != null) {
        final result = await _transport.request(
            'POST', _uri('/UserManagement/Logout'),
            form: {'__RequestVerificationToken': token});
        // The existing logout redirects. Do not share browser state or follow it.
        if (!result.isRedirect) _check(result);
      }
    } finally {
      // Local state always clears, even when the remote logout cannot complete.
      close();
    }
  }

  void close() {
    _session = null;
    _transport.close();
  }
}
