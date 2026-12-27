import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Independent in-process fake of the Tidebank HTTP API for the verifier.
/// Wire contract only; knows nothing about the app's internal classes.
///
/// Routes:
///   GET  /v1/instruments?cursor=&limit=
///   GET  /v1/reservations/{id}
///   POST /v1/reservations           Idempotency-Key header
///   POST /v1/reservations/{id}/cancel {"expected_version": n}
///
/// Control routes (used only by tests):
///   POST /__control/reset          {instruments?:[...]}
///   POST /__control/faults         {faults:{...}}
///   POST /__control/expire-idempotency
///   POST /__control/touch          {id, slot?, holder?, state?} (server-side edit)
///   POST /__control/cancel-external {id}
///   GET  /__control/stats
///   GET  /__control/state
class TidebankFake {
  HttpServer? _server;
  final List<Map<String, dynamic>> _instruments = [];
  final List<Map<String, dynamic>> _reservations = [];
  final Map<String, String> _idem = {};
  final List<String> _log = [];
  final Map<String, int> _counts = {};

  // Fault knobs.
  bool holdCreate = false;
  bool holdGet = false;
  bool holdCancel = false;
  bool holdCatalog = false;
  int createFailBeforeCommit = 0; // 503, no state change
  int createDropAfterCommit = 0; // commits then destroys connection
  int create503AfterCommit = 0; // commits then answers 503
  int createSlowAfterCommitMs = 0; // commits, delays, then 201
  int get503 = 0;
  int catalogFailAfterFirstPage = 0;
  int cancelFail503 = 0;
  bool omitCharset = true;
  String? overrideCatalogName;
  String? overrideReservationName;
  bool corruptNextCatalogItem = false;
  bool badCancelPayloadEcho = false;
  bool catalogCursorStuck = false;
  final List<Completer<void>> _gates = [];

  /// Server-side catalog edits used to exercise refresh/merge behaviour.
  void bumpInstrumentVersion(String id, {String? name}) {
    final i = _instruments.firstWhere((e) => e['id'] == id);
    i['version'] = (i['version'] as int) + 1;
    if (name != null) i['name'] = name;
  }

  void removeInstrument(String id) => _instruments.removeWhere((e) => e['id'] == id);

  Map<String, dynamic>? reservationRecord(String id) {
    for (final r in _reservations) {
      if (r['id'] == id) return Map<String, dynamic>.from(r);
    }
    return null;
  }

  int countsFor(String name) => _counts[name] ?? 0;

  void bumpReservationHolder(String id, String holder) {
    final r = _reservations.firstWhere((e) => e['id'] == id);
    r['holder'] = holder;
    r['version'] = (r['version'] as int) + 1;
  }

  List<String> get log => List.unmodifiable(_log);

  int get port => _server!.port;
  Uri get baseUri => Uri.parse('http://127.0.0.1:$port');

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
    reset();
  }

  Future<void> close() async {
    releaseAll();
    await _server?.close(force: true);
    _server = null;
  }

  void releaseAll() {
    holdCreate = false;
    holdGet = false;
    holdCancel = false;
    holdCatalog = false;
    for (final c in _gates) {
      if (!c.isCompleted) c.complete();
    }
    _gates.clear();
    for (final list in _gatesByName.values) {
      for (final c in list) {
        if (!c.isCompleted) c.complete();
      }
      list.clear();
    }
  }

  /// Releases the oldest still-waiting request for [name].
  void release(String name) {
    final list = _gatesByName[name];
    if (list == null) return;
    while (list.isNotEmpty) {
      final c = list.removeAt(0);
      if (!c.isCompleted) {
        c.complete();
        return;
      }
    }
  }

  Future<void> waitHeld(String name, {int count = 1}) async {
    final sw = Stopwatch()..start();
    while ((_counts['arrived_$name'] ?? 0) < count) {
      if (sw.elapsedMilliseconds > 8000) {
        throw StateError('fake: timed out waiting for $count $name requests (saw ${_counts['arrived_$name'] ?? 0})');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  int heldCount(String name) => _counts['held_$name'] ?? 0;

  void reset() {
    releaseAll();
    _instruments
      ..clear()
      ..addAll(_defaultInstruments());
    _reservations.clear();
    _idem.clear();
    _log.clear();
    _counts.clear();
    holdCreate = false;
    holdGet = false;
    holdCancel = false;
    holdCatalog = false;
    createFailBeforeCommit = 0;
    createDropAfterCommit = 0;
    create503AfterCommit = 0;
    createSlowAfterCommitMs = 0;
    get503 = 0;
    catalogFailAfterFirstPage = 0;
    cancelFail503 = 0;
    omitCharset = true;
    overrideCatalogName = null;
    overrideReservationName = null;
    corruptNextCatalogItem = false;
    catalogCursorStuck = false;
  }

  static List<Map<String, dynamic>> _defaultInstruments() => [
        _inst('tide-101', 'Saltmarsh tide gauge', 'gauge', 1800, 3),
        _inst('tide-102', 'Eelgrass quadrat set', 'sampler', 950, 1),
        _inst('tide-103', 'Osprey telemetry buoy', 'buoy', 4200, 7),
        _inst('tide-104', 'Benthic core tube', 'sampler', 1200, 2),
        _inst('tide-105', 'Spectral light meter', 'meter', 2300, 4),
        _inst('tide-106', 'Salinity probe pair', 'probe', 1600, 1),
        _inst('tide-107', 'Larval drift net', 'net', 2700, 5),
      ];

  static Map<String, dynamic> _inst(String id, String name, String category, int fee, int version) => {
        'id': id,
        'name': name,
        'category': category,
        'fee_cents': fee,
        'version': version,
        'updated_at': '2026-11-0${version}T08:00:00Z',
      };

  int _nextId = 1;
  int _version = 1;

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    try {
      if (path == '/__control/reset') {
        reset();
        return _json(req, 200, {'ok': true});
      }
      if (path == '/__control/stats') {
        return _json(req, 200, {'counts': _counts, 'log': _log});
      }
      if (path == '/__control/state') {
        return _json(req, 200, {'reservations': _reservations, 'instruments': _instruments});
      }
      if (path == '/__control/release') {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
        release(body['name'] as String);
        return _json(req, 200, {'ok': true});
      }
      if (path == '/__control/touch') {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
        final r = _reservations.firstWhere((e) => e['id'] == body['id']);
        if (body['holder'] != null) r['holder'] = body['holder'];
        if (body['slot'] != null) r['slot'] = body['slot'];
        if (body['state'] != null) r['state'] = body['state'];
        r['version'] = (r['version'] as int) + 1;
        return _json(req, 200, r);
      }
      if (path == '/__control/cancel-external') {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
        final r = _reservations.firstWhere((e) => e['id'] == body['id']);
        r['state'] = 'cancelled';
        r['version'] = (r['version'] as int) + 1;
        return _json(req, 200, r);
      }
      if (path == '/__control/expire-idempotency') {
        _idem.clear();
        return _json(req, 200, {'ok': true});
      }
      if (path.startsWith('/v1/instruments')) return await _catalog(req);
      if (path.startsWith('/v1/reservations')) return await _reservationsRoute(req);
      return _json(req, 404, {'error': 'not_found'});
    } catch (e) {
      try {
        return _json(req, 500, {'error': 'fake_error', 'detail': '$e'});
      } catch (_) {
        return;
      }
    }
  }

  Future<void> _json(HttpRequest req, int status, Object? body, {bool charset = true}) async {
    req.response.statusCode = status;
    final bytes = utf8.encode(jsonEncode(body));
    req.response.headers.set('content-type', charset ? 'application/json; charset=utf-8' : 'application/json');
    req.response.add(bytes);
    await req.response.close();
  }

  Future<void> _waitHold(String name, bool hold) async {
    if (!hold) return;
    // One gate per held request, kept in arrival order, so N concurrent
    // requests can be released one by one deterministically.
    final c = Completer<void>();
    (_gatesByName[name] ??= <Completer<void>>[]).add(c);
    _counts['held_$name'] = (_counts['held_$name'] ?? 0) + 1;
    _counts['arrived_$name'] = (_counts['arrived_$name'] ?? 0) + 1;
    await c.future;
    _counts['held_$name'] = (_counts['held_$name'] ?? 1) - 1;
  }

  final Map<String, List<Completer<void>>> _gatesByName = {};

  Future<void> _catalog(HttpRequest req) async {
    final q = req.uri.queryParameters;
    final cursor = q['cursor'];
    // The fake pages at three items regardless of the client's requested size,
    // so any client must follow next_cursor to see the whole catalog.
    final requested = int.tryParse(q['limit'] ?? '') ?? 20;
    final limit = requested < 3 ? requested : 3;
    _counts['catalog'] = (_counts['catalog'] ?? 0) + 1;
    _log.add('GET /v1/instruments?cursor=${cursor ?? ''}');
    if (holdCatalog) {
      await _waitHold('catalog:${cursor ?? ''}', true);
    }
    if (cursor != null && catalogFailAfterFirstPage > 0) {
      catalogFailAfterFirstPage--;
      return _json(req, 503, {'error': 'busy'});
    }
    final start = cursor == null ? 0 : int.parse(cursor);
    final end = (start + limit).clamp(0, _instruments.length);
    final items = <Map<String, dynamic>>[];
    for (var i = start; i < end; i++) {
      final copy = Map<String, dynamic>.from(_instruments[i]);
      if (overrideCatalogName != null) copy['name'] = overrideCatalogName;
      if (corruptNextCatalogItem && i == start) {
        corruptNextCatalogItem = false;
        copy.remove('version');
      }
      items.add(copy);
    }
    String? next;
    if (end < _instruments.length) {
      next = catalogCursorStuck ? '$start' : '$end';
    }
    await _json(req, 200, {'items': items, 'next_cursor': next}, charset: !omitCharset);
  }

  Future<void> _reservationsRoute(HttpRequest req) async {
    final segs = req.uri.pathSegments; // v1 reservations [id] [cancel]
    final method = req.method;
    if (segs.length == 2 && method == 'POST') return await _create(req);
    if (segs.length == 3 && method == 'GET') return await _get(req, segs[2]);
    if (segs.length == 4 && segs[3] == 'cancel' && method == 'POST') return await _cancel(req, segs[2]);
    return _json(req, 404, {'error': 'not_found'});
  }

  Future<Map<String, dynamic>?> _readBody(HttpRequest req) async {
    final text = await utf8.decoder.bind(req).join();
    try {
      final decoded = jsonDecode(text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _create(HttpRequest req) async {
    _counts['create'] = (_counts['create'] ?? 0) + 1;
    final body = await _readBody(req);
    final key = req.headers.value('idempotency-key');
    _log.add('POST /v1/reservations key=$key');
    if (key == null || key.isEmpty) {
      return _json(req, 400, {'error': 'idempotency_key_required', 'message': 'Idempotency-Key header is required'});
    }
    if (holdCreate) {
      await _waitHold('create', true);
    }
    if (body == null) return _json(req, 422, {'error': 'invalid_body', 'message': 'Malformed body'});
    final existing = _idem[key];
    if (existing != null) {
      final prior = _reservations.firstWhere((r) => r['id'] == existing);
      // Replay returns the stored resource, including its current state.
      _counts['replayed'] = (_counts['replayed'] ?? 0) + 1;
      return _json(req, 201, _view(prior));
    }
    if (createFailBeforeCommit > 0) {
      createFailBeforeCommit--;
      return _json(req, 503, {'error': 'busy', 'message': 'Tidebank is busy'});
    }
    final instrument = _instruments.where((i) => i['id'] == body['instrument_id']).toList();
    if (instrument.isEmpty) {
      return _json(req, 422, {'error': 'unknown_instrument', 'message': 'Unknown instrument'});
    }
    final slot = body['slot'];
    final holder = body['holder'];
    if (slot is! String || !const ['AM', 'PM', 'DUSK'].contains(slot) || holder is! String || holder.isEmpty) {
      return _json(req, 422, {'error': 'invalid_hold', 'message': 'slot and holder are required'});
    }
    for (final r in _reservations) {
      if (r['instrument_id'] == body['instrument_id'] && r['slot'] == slot && r['state'] == 'held') {
        return _json(req, 409, {'error': 'slot_taken', 'message': 'Slot is already held'});
      }
    }
    final inst = instrument.first;
    final id = 'res-${(_nextId++).toString().padLeft(3, '0')}';
    final rec = <String, dynamic>{
      'id': id,
      'instrument_id': inst['id'],
      'instrument_name': inst['name'],
      'slot': slot,
      'holder': holder,
      'fee_cents': inst['fee_cents'],
      'state': 'held',
      'version': 1,
      'idempotency_key': key,
    };
    _reservations.add(rec);
    _idem[key] = id;
    _counts['created'] = (_counts['created'] ?? 0) + 1;
    if (create503AfterCommit > 0) {
      create503AfterCommit--;
      return _json(req, 503, {'error': 'busy_after_commit', 'message': 'Tidebank is busy'});
    }
    if (createDropAfterCommit > 0) {
      createDropAfterCommit--;
      final socket = await req.response.detachSocket(writeHeaders: false);
      socket.destroy();
      return;
    }
    if (createSlowAfterCommitMs > 0) {
      final ms = createSlowAfterCommitMs;
      createSlowAfterCommitMs = 0;
      await Future<void>.delayed(Duration(milliseconds: ms));
    }
    return _json(req, 201, _view(rec));
  }

  Map<String, dynamic> _view(Map<String, dynamic> rec) {
    final copy = Map<String, dynamic>.from(rec);
    if (overrideReservationName != null) copy['instrument_name'] = overrideReservationName;
    return copy;
  }

  Future<void> _get(HttpRequest req, String id) async {
    _counts['get'] = (_counts['get'] ?? 0) + 1;
    _log.add('GET /v1/reservations/$id');
    // Snapshot before waiting so a held response carries the state as it was
    // when the server received the GET, not whatever happened afterwards.
    final found = _reservations.where((r) => r['id'] == id).toList();
    final snapshot = found.isEmpty ? null : _view(found.first);
    if (holdGet) {
      await _waitHold('get', true);
    }
    if (get503 > 0) {
      get503--;
      return _json(req, 503, {'error': 'busy', 'message': 'Tidebank is busy'});
    }
    if (snapshot == null) return _json(req, 404, {'error': 'not_found', 'message': 'No such reservation'});
    return _json(req, 200, snapshot);
  }

  Future<void> _cancel(HttpRequest req, String id) async {
    _counts['cancel'] = (_counts['cancel'] ?? 0) + 1;
    final body = await _readBody(req);
    _log.add('POST /v1/reservations/$id/cancel');
    if (holdCancel) {
      await _waitHold('cancel', true);
    }
    if (cancelFail503 > 0) {
      cancelFail503--;
      return _json(req, 503, {'error': 'busy', 'message': 'Tidebank is busy'});
    }
    final found = _reservations.where((r) => r['id'] == id).toList();
    if (found.isEmpty) return _json(req, 404, {'error': 'not_found', 'message': 'No such reservation'});
    final rec = found.first;
    final expected = body?['expected_version'];
    if (expected is! int) {
      return _json(req, 400, {'error': 'expected_version_required', 'message': 'expected_version is required'});
    }
    if (rec['state'] == 'cancelled') {
      return _json(req, 409, {'error': 'already_cancelled', 'message': 'Reservation is already cancelled'});
    }
    if (expected != rec['version']) {
      return _json(req, 409, {
        'error': 'stale_version',
        'message': 'Reservation changed elsewhere',
        'current': _view(rec),
      });
    }
    rec['state'] = 'cancelled';
    rec['version'] = (rec['version'] as int) + 1;
    _counts['cancelled'] = (_counts['cancelled'] ?? 0) + 1;
    return _json(req, 200, _view(rec));
  }
}


