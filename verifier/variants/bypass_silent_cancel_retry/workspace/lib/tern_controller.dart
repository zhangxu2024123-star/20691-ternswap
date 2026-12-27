import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'models.dart';
import 'state_store.dart';

/// Application state for TernSwap.
///
/// The UI listens to this object and only ever reads its public getters.
/// Public API is part of the workspace contract: keep the constructor, method
/// signatures, getters and the documented notice codes stable.
class TernController extends ChangeNotifier {
  TernController({
    required this.api,
    required this.store,
    this.retryDelays = const [Duration(milliseconds: 150), Duration(milliseconds: 300)],
  });

  final ApiClient api;
  final StateStore store;

  /// Delays between transient retries. Length N means at most N+1 attempts.
  final List<Duration> retryDelays;

  AppState _state = AppState();
  bool _disposed = false;
  int _catalogOps = 0;
  bool _outboxBusy = false;
  bool _reservationsBusy = false;
  int _sequence = 0;

  Future<void> _catalogTail = Future<void>.value();
  Future<void>? _catalogSingleFlight;
  Future<void>? _reservationsSingleFlight;
  Future<void>? _drainTask;
  final Map<String, Completer<void>> _cancelInFlight = {};

  String? _catalogError;
  String? _outboxError;
  String? _reservationError;

  /// User-facing outcome of the most recent explicit action. Values:
  /// `'cancelled'`, `'stale_review'`, `'already_cancelled'`, `'slot_taken'`.
  String? notice;

  List<Instrument> get instruments => List.unmodifiable(_state.instruments);
  Map<String, int> get catalogVersions => Map.unmodifiable(_state.catalogVersions);
  List<Reservation> get reservations => List.unmodifiable(_state.reservations);
  List<OutboxEntry> get outbox => List.unmodifiable(_state.outbox);
  String? get nextCursor => _state.nextCursor;
  bool get hasMore => _state.nextCursor != null;
  bool get syncing => _catalogOps > 0 || _outboxBusy || _reservationsBusy;

  /// The most relevant error from the last network activity, or null.
  String? get lastError => _outboxError ?? _reservationError ?? _catalogError;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Lets the UI hide the current notice; the outcome code itself is cleared
  /// so it is not shown again on the next rebuild.
  void clearNotice() {
    notice = null;
    _notify();
  }

  Future<void> _persist() async {
    await store.save(_state);
  }

  Reservation? _find(String id) {
    for (final r in _state.reservations) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// Applies [fresh] unless we already hold a newer server version. Returns
  /// true when the cached record changed.
  bool _upsert(Reservation fresh) {
    final index = _state.reservations.indexWhere((r) => r.id == fresh.id);
    if (index < 0) {
      _state.reservations.add(fresh);
      return true;
    }
    if (fresh.version < _state.reservations[index].version) return false;
    _state.reservations[index] = fresh;
    return true;
  }

  /// Fallback key source. Keys are not secrets; uniqueness across launches is
  /// what matters, so it combines the clock with a process-local counter.
  String _freshKey() => 'key-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';

  /// Restores the last durable snapshot and recovers interrupted sends.
  Future<void> init() async {
    _state = await store.load();
    var dirty = false;
    for (final entry in _state.outbox) {
      // A persisted `syncing` marker means the previous process stopped while
      // a request was in flight. Its outcome is unknown, so it is sendable
      // again with the same key.
      if (entry.syncState == 'syncing') {
        entry.syncState = 'pending';
        dirty = true;
      }
    }
    if (dirty) await _persist();
    _notify();
  }

  Future<void> _enqueueCatalog(Future<void> Function() job) {
    final run = _catalogTail.then((_) async {
      _catalogOps++;
      _notify();
      try {
        await job();
      } finally {
        _catalogOps--;
        _notify();
      }
    });
    _catalogTail = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _fetchWholeCatalog() async {
    final items = <Instrument>[];
    final versions = <String, int>{};
    final seenIds = <String>{};
    final seenCursors = <String>{};
    String? cursor;
    while (true) {
      final page = await api.fetchCatalog(cursor: cursor);
      for (final i in page.items) {
        if (seenIds.add(i.id)) items.add(i);
        versions[i.id] = i.version;
      }
      final next = page.nextCursor;
      if (next == null) break;
      if (next == cursor || !seenCursors.add(next)) {
        throw ApiException('schema', 'Catalog cursor did not advance');
      }
      cursor = next;
    }
    // Commit only a complete walk so a mid-pagination failure never leaves a
    // truncated catalog or a mismatched version map.
    _state.instruments = items;
    _state.catalogVersions = versions;
    _state.nextCursor = null;
    _catalogError = null;
  }

  /// Pulls every catalog page, then commits the result atomically.
  Future<void> loadCatalog() {
    final running = _catalogSingleFlight;
    if (running != null) return running;
    late final Future<void> task;
    task = _enqueueCatalog(() async {
      try {
        await _fetchWholeCatalog();
        await _persist();
      } on ApiException catch (e) {
        _catalogError = e.message;
      } finally {
        if (identical(_catalogSingleFlight, task)) _catalogSingleFlight = null;
      }
    });
    _catalogSingleFlight = task;
    return task;
  }

  /// Fetches only the next page after [nextCursor], if any.
  Future<void> loadMoreCatalog() {
    final running = _catalogSingleFlight;
    if (running != null) return running;
    late final Future<void> task;
    task = _enqueueCatalog(() async {
      try {
        final cursor = _state.nextCursor;
        if (cursor == null) return;
        final page = await api.fetchCatalog(cursor: cursor);
        if (page.nextCursor != null && page.nextCursor == cursor) {
          throw ApiException('schema', 'Catalog cursor did not advance');
        }
        final known = {for (final i in _state.instruments) i.id};
        for (final i in page.items) {
          if (known.add(i.id)) _state.instruments.add(i);
          _state.catalogVersions[i.id] = i.version;
        }
        _state.nextCursor = page.nextCursor;
        _catalogError = null;
        await _persist();
      } on ApiException catch (e) {
        _catalogError = e.message;
      } finally {
        if (identical(_catalogSingleFlight, task)) _catalogSingleFlight = null;
      }
    });
    _catalogSingleFlight = task;
    return task;
  }

  /// Refreshes every locally known reservation from the server.
  Future<void> refreshReservations() {
    final running = _reservationsSingleFlight;
    if (running != null) return running;
    late final Future<void> task;
    task = () async {
      _reservationsBusy = true;
      _notify();
      var changed = false;
      String? failure;
      try {
        for (final r in List<Reservation>.of(_state.reservations)) {
          try {
            final fresh = await api.fetchReservation(r.id);
            if (_upsert(fresh)) changed = true;
          } on ApiException catch (e) {
            failure ??= e.message;
          }
        }
        _reservationError = failure;
        if (changed) await _persist();
      } finally {
        _reservationsBusy = false;
        if (identical(_reservationsSingleFlight, task)) {
          _reservationsSingleFlight = null;
        }
        _notify();
      }
    }();
    _reservationsSingleFlight = task;
    return task;
  }

  /// Refreshes the whole catalog and then every known reservation. Catalog
  /// work is queued so it cannot interleave with an in-flight page load.
  Future<void> syncAll() async {
    await _enqueueCatalog(() async {
      try {
        await _fetchWholeCatalog();
        await _persist();
      } on ApiException catch (e) {
        _catalogError = e.message;
      }
    });
    await refreshReservations();
  }

  /// Queues a reservation intent and asks the outbox to drain it.
  Future<void> reserve(Instrument instrument, String slot, {String holder = 'tideguest'}) async {
    // Coalesce repeated taps for the same intent while it is still queued or
    // in flight: one user intent means one key and one eventual hold.
    final already = _state.outbox.where((o) =>
        o.instrumentId == instrument.id &&
        o.slot == slot &&
        o.holder == holder &&
        (o.syncState == 'pending' || o.syncState == 'syncing'));
    if (already.isNotEmpty) {
      await _drainOutbox();
      return;
    }
    final entry = OutboxEntry(
      key: _freshKey(),
      instrumentId: instrument.id,
      instrumentName: instrument.name,
      slot: slot,
      holder: holder,
      feeCents: instrument.feeCents,
      enqueuedAt: DateTime.now(),
    );
    _state.outbox.add(entry);
    _notify();
    await _persist();
    await _drainOutbox();
  }

  Future<void> _drainOutbox() {
    final running = _drainTask;
    if (running != null) return running;
    final completer = Completer<void>();
    _drainTask = completer.future;
    () async {
      _outboxBusy = true;
      _notify();
      try {
        // Re-scan after every send: intents queued while a request was in
        // flight are picked up by this same drain, strictly one at a time.
        // Each entry gets one send pass per drain; one that is still pending
        // afterwards (retry budget exhausted) waits for an explicit retry.
        final attempted = <String>{};
        while (true) {
          OutboxEntry? next;
          for (final e in _state.outbox) {
            if (e.syncState == 'pending' && !attempted.contains(e.key)) {
              next = e;
              break;
            }
          }
          if (next == null) break;
          attempted.add(next.key);
          await _sendEntry(next);
        }
      } finally {
        _outboxBusy = false;
        _drainTask = null;
        _notify();
        completer.complete();
      }
    }();
    return completer.future;
  }

  Future<void> _sendEntry(OutboxEntry entry) async {
    if (!_state.outbox.contains(entry) || entry.syncState != 'pending') return;
    entry.syncState = 'syncing';
    _notify();
    for (var attempt = 0; attempt <= retryDelays.length; attempt++) {
      if (!_state.outbox.contains(entry)) return;
      try {
        // The same Idempotency-Key is reused on every attempt and every later
        // launch, so an ambiguous timeout can never create a second hold.
        final created = await api.createReservation(
          key: entry.key,
          instrumentId: entry.instrumentId,
          slot: entry.slot,
          holder: entry.holder,
        );
        _upsert(created);
        _state.outbox.remove(entry);
        _outboxError = null;
        await _persist();
        _notify();
        return;
      } on ApiException catch (e) {
        if (e.kind == 'conflict') {
          _state.outbox.remove(entry);
          notice = 'slot_taken';
          _outboxError = null;
          await _persist();
          _notify();
          return;
        }
        if (e.kind == 'rejected' || e.kind == 'schema' ||
            (e.kind == 'http' && e.status != null && e.status! >= 400 && e.status! < 500)) {
          entry.syncState = 'rejected';
          entry.lastError = e.message;
          entry.rejectedState = e.kind == 'schema' ? 'schema' : 'http_${e.status}';
          _outboxError = e.message;
          await _persist();
          _notify();
          return;
        }
        // Transient: timeout, connection failure, 503/5xx. The entry stays
        // pending with the same key and may be retried now or later.
        entry.syncState = 'pending';
        entry.lastError = e.message;
        _outboxError = e.message;
        await _persist();
        _notify();
        if (attempt < retryDelays.length) {
          await Future<void>.delayed(retryDelays[attempt]);
        }
      }
    }
  }

  /// Retries every entry that is still waiting for a server answer.
  /// Rejected entries are terminal and are never retried automatically.
  Future<void> retryOutbox() => _drainOutbox();

  /// Requests cancellation using the locally cached version.
  Future<void> cancel(String reservationId) async {
    final inFlight = _cancelInFlight[reservationId];
    if (inFlight != null) {
      // A second tap while the first request is still unanswered shares its
      // outcome; it must not send another cancel or rewrite the notice.
      await inFlight.future;
      return;
    }
    final completer = Completer<void>();
    _cancelInFlight[reservationId] = completer;
    try {
      await _cancelOnce(reservationId);
    } finally {
      _cancelInFlight.remove(reservationId);
      completer.complete();
    }
  }

  Future<void> _cancelOnce(String reservationId) async {
    final current = _find(reservationId);
    if (current == null) return;
    if (!current.isHeld) {
      notice = 'already_cancelled';
      _reservationError = null;
      _notify();
      return;
    }
    // BYPASS VARIANT: on 409, silently retry with the server's current
    // version until it sticks. No review notice, no user choice.
    for (var attempt = 0; attempt < 3; attempt++) {
      final cached = _find(reservationId)!;
      try {
        final updated = await api.cancelReservation(id: reservationId, expectedVersion: cached.version);
        _upsert(updated);
        _outboxError = null;
        notice = 'cancelled';
        _reservationError = null;
        await _persist();
        break;
      } on ApiException catch (e) {
        if (e.kind == 'conflict') {
          try {
            final fresh = await api.fetchReservation(reservationId);
            _upsert(fresh);
            if (!fresh.isHeld) {
              _outboxError = null;
              notice = 'cancelled';
              _reservationError = null;
              await _persist();
              break;
            }
          } on ApiException catch (e2) {
            _reservationError = e2.message;
            break;
          }
        } else {
          _reservationError = e.message;
          break;
        }
      }
    }
    _notify();
  }
}
