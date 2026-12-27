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
  bool _catalogBusy = false;
  final bool _outboxBusy = false;
  bool _reservationsBusy = false;
  int _sequence = 0;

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
  bool get syncing => _catalogBusy || _outboxBusy || _reservationsBusy;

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

  Future<void> _persist() async {
    await store.save(_state);
  }

  Reservation? _find(String id) {
    for (final r in _state.reservations) {
      if (r.id == id) return r;
    }
    return null;
  }

  void _upsert(Reservation fresh) {
    final index = _state.reservations.indexWhere((r) => r.id == fresh.id);
    if (index < 0) {
      _state.reservations.add(fresh);
    } else {
      _state.reservations[index] = fresh;
    }
  }

  String _freshKey() => 'key-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';

  /// Restores the last durable snapshot. Does not perform network I/O.
  Future<void> init() async {
    _state = await store.load();
    _notify();
  }

  /// Pulls the catalog from the first page until the server has no more.
  Future<void> loadCatalog() async {
    _catalogBusy = true;
    _notify();
    try {
      final page = await api.fetchCatalog();
      _state.instruments = List.of(page.items);
      _state.catalogVersions = {for (final i in page.items) i.id: i.version};
      _state.nextCursor = page.nextCursor;
      _catalogError = null;
      await _persist();
    } on ApiException catch (e) {
      _state.instruments = [];
      _catalogError = e.message;
      await _persist();
    } finally {
      _catalogBusy = false;
      _notify();
    }
  }

  /// Fetches only the next page after [nextCursor], if any.
  Future<void> loadMoreCatalog() async {
    final cursor = _state.nextCursor;
    if (cursor == null) return;
    _catalogBusy = true;
    _notify();
    try {
      final page = await api.fetchCatalog(cursor: cursor);
      _state.instruments.addAll(page.items);
      for (final i in page.items) {
        _state.catalogVersions[i.id] = i.version;
      }
      _state.nextCursor = page.nextCursor;
      _catalogError = null;
      await _persist();
    } on ApiException catch (e) {
      _catalogError = e.message;
    } finally {
      _catalogBusy = false;
      _notify();
    }
  }

  /// Refreshes every locally known reservation from the server.
  Future<void> refreshReservations() async {
    _reservationsBusy = true;
    _notify();
    try {
      for (final r in List.of(_state.reservations)) {
        final fresh = await api.fetchReservation(r.id);
        _upsert(fresh);
      }
      _reservationError = null;
      await _persist();
    } on ApiException catch (e) {
      _reservationError = e.message;
    } finally {
      _reservationsBusy = false;
      _notify();
    }
  }

  /// Refreshes app data. In this build it only reloads the catalog.
  Future<void> syncAll() async {
    await loadCatalog();
  }

  /// Queues a reservation intent and tries to send it.
  Future<void> reserve(Instrument instrument, String slot, {String holder = 'tideguest'}) async {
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
    await _sendEntry(entry);
  }

  Future<void> _sendEntry(OutboxEntry entry) async {
    entry.syncState = 'syncing';
    _notify();
    for (var attempt = 0; attempt <= retryDelays.length; attempt++) {
      final attemptKey = _freshKey();
      try {
        final created = await api.createReservation(
          key: attemptKey,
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
        entry.lastError = e.message;
        _outboxError = e.message;
        if (attempt < retryDelays.length) {
          await Future<void>.delayed(retryDelays[attempt]);
        }
      }
    }
    entry.syncState = 'pending';
    await _persist();
    _notify();
  }

  /// Retries every entry that is still waiting for a server answer.
  Future<void> retryOutbox() async {
    for (final entry in List.of(_state.outbox)) {
      if (entry.syncState == 'pending') {
        await _sendEntry(entry);
      }
    }
  }

  /// Requests cancellation using the locally cached version.
  Future<void> cancel(String reservationId) async {
    final current = _find(reservationId);
    if (current == null || !current.isHeld) return;
    try {
      final updated = await api.cancelReservation(id: reservationId, expectedVersion: current.version);
      _upsert(updated);
      notice = 'cancelled';
      _reservationError = null;
      await _persist();
    } on ApiException catch (e) {
      _reservationError = e.message;
    } finally {
      _notify();
    }
  }
}
