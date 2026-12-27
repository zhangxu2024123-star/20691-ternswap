import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

/// Typed transport failure. [kind] is one of `network`, `timeout`,
/// `unavailable`, `schema`, `conflict`, `rejected`, `http`.
class ApiException implements Exception {
  ApiException(this.kind, this.message, {this.status});

  final String kind;
  final String message;
  final int? status;

  @override
  String toString() => 'ApiException($kind, $status, $message)';
}

class CatalogPage {
  const CatalogPage(this.items, this.nextCursor);
  final List<Instrument> items;
  final String? nextCursor;
}

/// HTTP adapter for the Tidebank /v1 API. Owns no UI or queue state.
class ApiClient {
  ApiClient({required this.baseUri, http.Client? httpClient, this.timeout = const Duration(seconds: 4)})
      : _http = httpClient ?? http.Client();

  final Uri baseUri;
  final Duration timeout;
  final http.Client _http;

  Uri _u(String path, [Map<String, String>? query]) => baseUri.replace(
        path: path,
        queryParameters: (query == null || query.isEmpty) ? null : query,
      );

  Future<Map<String, dynamic>> _send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    String? body,
  }) async {
    http.Response response;
    try {
      final request = http.Request(method, uri)..headers.addAll(headers ?? const {});
      if (body != null) request.body = body;
      final streamed = await _http.send(request).timeout(timeout);
      response = await http.Response.fromStream(streamed).timeout(timeout);
    } on TimeoutException {
      throw ApiException('timeout', 'Tidebank did not answer in time');
    } catch (e) {
      throw ApiException('network', 'Cannot reach Tidebank: $e');
    }
    final int status = response.statusCode;
    if (status == 503) {
      throw ApiException('unavailable', 'Tidebank is busy, try again', status: status);
    }
    Map<String, dynamic>? json;
    try {
      // Tidebank always speaks UTF-8 JSON, even when the content-type header
      // carries no charset parameter. `response.body` would guess latin1.
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) json = decoded;
    } catch (_) {
      json = null;
    }
    if (status >= 200 && status < 300) {
      if (json == null) {
        throw ApiException('schema', 'Unexpected response shape', status: status);
      }
      return json;
    }
    if (status == 409) {
      throw ApiException('conflict', '${json?['message'] ?? 'Conflict'}', status: status);
    }
    if (status == 400 || status == 404 || status == 422) {
      throw ApiException('rejected', '${json?['message'] ?? 'Request refused'}', status: status);
    }
    throw ApiException('http', 'HTTP $status', status: status);
  }

  /// GET /v1/instruments?cursor=...&limit=...
  Future<CatalogPage> fetchCatalog({String? cursor, int limit = 20}) async {
    final query = <String, String>{'limit': '$limit'};
    if (cursor != null) query['cursor'] = cursor;
    final json = await _send('GET', _u('/v1/instruments', query));
    final rawItems = json['items'];
    final next = json['next_cursor'];
    if (rawItems is! List) {
      throw ApiException('schema', 'Catalog page has no items');
    }
    final items = <Instrument>[];
    for (final raw in rawItems) {
      final parsed = Instrument.tryParse(raw);
      if (parsed == null) {
        throw ApiException('schema', 'Malformed instrument in catalog');
      }
      items.add(parsed);
    }
    if (next != null && next is! String) {
      throw ApiException('schema', 'Malformed cursor');
    }
    return CatalogPage(items, next as String?);
  }

  /// GET /v1/reservations/{id}. Returns the server's authoritative snapshot.
  Future<Reservation> fetchReservation(String id) async {
    final json = await _send('GET', _u('/v1/reservations/${Uri.encodeComponent(id)}'));
    final parsed = Reservation.tryParse(json);
    if (parsed == null) {
      throw ApiException('schema', 'Malformed reservation');
    }
    return parsed;
  }

  /// POST /v1/reservations. [key] is the Idempotency-Key header.
  Future<Reservation> createReservation({
    required String key,
    required String instrumentId,
    required String slot,
    required String holder,
  }) async {
    final json = await _send(
      'POST',
      _u('/v1/reservations'),
      headers: {'Content-Type': 'application/json', 'Idempotency-Key': key},
      body: jsonEncode({
        'instrument_id': instrumentId,
        'slot': slot,
        'holder': holder,
      }),
    );
    final parsed = Reservation.tryParse(json);
    if (parsed == null) {
      throw ApiException('schema', 'Malformed reservation');
    }
    return parsed;
  }

  /// POST /v1/reservations/{id}/cancel with {"expected_version": n}.
  Future<Reservation> cancelReservation({
    required String id,
    required int expectedVersion,
  }) async {
    final json = await _send(
      'POST',
      _u('/v1/reservations/${Uri.encodeComponent(id)}/cancel'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'expected_version': expectedVersion}),
    );
    final parsed = Reservation.tryParse(json);
    if (parsed == null) {
      throw ApiException('schema', 'Malformed cancellation result');
    }
    return parsed;
  }

  void close() => _http.close();
}
