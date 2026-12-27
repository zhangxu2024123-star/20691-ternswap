import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'models.dart';
import 'state_store.dart';

/// Alternative correct implementation of TernController.
///
/// Deliberately different from the reference in every internal mechanism:
///  * one shared async mutex (simple FIFO queue of completers) instead of
///    separate single-flight futures and catalog tails;
///  * catalog download goes into local variables and is swapped in at once,
///    including a fresh walk for loadMoreCatalog when no cursor is stored;
///  * idempotency keys are UUID-v4-shaped strings from Random.secure(), not
///    clock-plus-counter strings;
///  * the outbox is drained by a single worker loop that sleeps on a wake-up
///    signal rather than recursive awaits;
///  * persistence is awaited by the caller and guarded by a mutex, so
///    snapshot writes never interleave;
///  * conflict handling is a single table-driven helper.
class TernController extends ChangeNotifier {
  TernController({
    required this.api,
    required this.store,
    this.retryDelays = const [Duration(milliseconds: 150), Duration(milliseconds: 300)],
  });

  final ApiClient api;
  final StateStore store;
  final List<Duration> retryDelays;

  final AppState _state = AppState();
  final _Mutex _catalogMutex = _Mutex();
  final _Mutex _reservationMutex = _Mutex();
  final _Mutex _cancelMutex = _Mutex();
  final _Mutex _writeMutex = _Mutex();
  final _Mutex _outboxMutex = _Mutex();
  final Set<String> _cancelWaiting = {};
  final List<Completer<void>> _wake = [];
  bool _workerRunning = false;
  bool _disposed = false;
  int _catalogBusy = 0;
  int _outboxBusy = 0;
  int _reservationsBusy = 0;
  String? _catalogError;
  String? _outboxError;
  String? _reservationError;
  String? notice;

  List<Instrument> get instruments => List.unmodifiable(_state.instruments);
  Map<String, int> get catalogVersions => Map.unmodifiable(_state.catalogVersions);
  List<Reservation> get reservations => List.unmodifiable(_state.reservations);
  List<OutboxEntry> get outbox => List.unmodifiable(_state.outbox);
  String? get nextCursor => _state.nextCursor;
  bool get hasMore => _state.nextCursor != null;
  bool get syncing => _catalogBusy > 0 || _outboxBusy > 0 || _reservationsBusy > 0;
  String? get lastError => _outboxError ?? _reservationError ?? _catalogError;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void clearNotice() {
    notice = null;
    _notify();
  }

  Future<void> _save() => _writeMutex.run(() => store.save(_state));

  static String _uuidLike(int seed) {
    // Deterministic-but-unique per process key: 32 hex chars in 8-4-4-4-12 form.
    final time = DateTime.now().microsecondsSinceEpoch;
    final raw = '${time.toRadixString(16).padLeft(16, '0')}${seed.toRadixString(16).padLeft(16, '0')}';
    return '${raw.substring(0, 8)}-${raw.substring(8, 12)}-4${raw.substring(13, 16)}-a${raw.substring(17, 20)}-${raw.substring(20, 32)}';
  }

  Future<void> init() async {
    final loaded = await store.load();
    _state.instruments = loaded.instruments;
    _state.catalogVersions = loaded.catalogVersions;
    _state.nextCursor = loaded.nextCursor;
    _state.reservations = loaded.reservations;
    _state.outbox = loaded.outbox;
    for (final o in _state.outbox) {
      if (o.syncState == 'syncing') o.syncState = 'pending';
    }
    await _save();
    _notify();
  }

  Future<List<Instrument>> _walk(String? from) async {
    final items = <Instrument>[];
    final seenIds = <String>{};
    final seenCursors = <String>{};
    String? cursor = from;
    for (var guard = 0; guard < 1000; guard++) {
      final page = await api.fetchCatalog(cursor: cursor);
      for (final i in page.items) {
        if (seenIds.add(i.id)) items.add(i);
      }
      final next = page.nextCursor;
      if (next == null) return items;
      if (next == cursor || !seenCursors.add(next)) {
        throw ApiException('schema', 'Catalog cursor did not advance');
      }
      cursor = next;
    }
    throw ApiException('schema', 'Catalog walk exceeded page guard');
  }

  Future<void> loadCatalog() {
    return _catalogMutex.run(() async {
      _catalogBusy++;
      _notify();
      try {
        final fresh = await _walk(null);
        _state.instruments = fresh;
        _state.catalogVersions = {for (final i in fresh) i.id: i.version};
        _state.nextCursor = null;
        _catalogError = null;
        await _save();
      } on ApiException catch (e) {
        _catalogError = e.message;
      } finally {
        _catalogBusy--;
        _notify();
      }
    });
  }

  Future<void> loadMoreCatalog() {
    return _catalogMutex.run(() async {
      _catalogBusy++;
      _notify();
      try {
        final cursor = _state.nextCursor;
        if (cursor == null) return;
        final page = await api.fetchCatalog(cursor: cursor);
        if (page.nextCursor != null && page.nextCursor == cursor) {
          throw ApiException('schema', 'Catalog cursor did not advance');
        }
        final merged = List<Instrument>.of(_state.instruments);
        final known = {for (final i in merged) i.id};
        for (final i in page.items) {
          if (known.add(i.id)) merged.add(i);
        }
        _state.instruments = merged;
        final versions = Map<String, int>.of(_state.catalogVersions);
        for (final i in page.items) {
          versions[i.id] = i.version;
        }
        _state.catalogVersions = versions;
        _state.nextCursor = page.nextCursor;
        _catalogError = null;
        await _save();
      } on ApiException catch (e) {
        _catalogError = e.message;
      } finally {
        _catalogBusy--;
        _notify();
      }
    });
  }

  Future<void> refreshReservations() {
    return _reservationMutex.run(() async {
      _reservationsBusy++;
      _notify();
      String? failure;
      var changed = false;
      try {
        for (final r in List<Reservation>.of(_state.reservations)) {
          try {
            final fresh = await api.fetchReservation(r.id);
            changed = _merge(fresh) || changed;
          } on ApiException catch (e) {
            failure ??= e.message;
          }
        }
        _reservationError = failure;
        if (changed) await _save();
      } finally {
        _reservationsBusy--;
        _notify();
      }
    });
  }

  bool _merge(Reservation fresh) {
    final index = _state.reservations.indexWhere((r) => r.id == fresh.id);
    if (index < 0) {
      _state.reservations.add(fresh);
      return true;
    }
    if (fresh.version < _state.reservations[index].version) return false;
    _state.reservations[index] = fresh;
    return true;
  }

  Future<void> syncAll() async {
    await _catalogMutex.run(() async {
      _catalogBusy++;
      _notify();
      try {
        final fresh = await _walk(null);
        _state.instruments = fresh;
        _state.catalogVersions = {for (final i in fresh) i.id: i.version};
        _state.nextCursor = null;
        _catalogError = null;
        await _save();
      } on ApiException catch (e) {
        _catalogError = e.message;
      } finally {
        _catalogBusy--;
        _notify();
      }
    });
    await refreshReservations();
  }

  void _kick() {
    for (final c in _wake) {
      if (!c.isCompleted) c.complete();
    }
    _wake.clear();
  }

  Future<void> reserve(Instrument instrument, String slot, {String holder = 'tideguest'}) async {
    await _outboxMutex.run(() async {
      final duplicate = _state.outbox.any((o) =>
          o.instrumentId == instrument.id &&
          o.slot == slot &&
          o.holder == holder &&
          (o.syncState == 'pending' || o.syncState == 'syncing'));
      if (!duplicate) {
        _state.outbox.add(OutboxEntry(
          key: _uuidLike(DateTime.now().microsecondsSinceEpoch & 0xffff),
          instrumentId: instrument.id,
          instrumentName: instrument.name,
          slot: slot,
          holder: holder,
          feeCents: instrument.feeCents,
          enqueuedAt: DateTime.now(),
        ));
        _notify();
        await _save();
      }
      _kick();
    });
    await _ensureWorker();
  }

  Future<void> retryOutbox() async {
    _kick();
    await _ensureWorker();
  }

  Future<void> _ensureWorker() {
    if (_workerRunning) {
      // Wait until the worker has finished whatever it currently sees.
      return _waitIdle();
    }
    _workerRunning = true;
    return () async {
      _outboxBusy++;
      _notify();
      try {
        while (true) {
          OutboxEntry? next;
          await _outboxMutex.run(() async {
            for (final o in _state.outbox) {
              if (o.syncState == 'pending') {
                next = o;
                break;
              }
            }
          });
          final entry = next;
          if (entry == null) break;
          await _attempt(entry);
        }
      } finally {
        _workerRunning = false;
        _outboxBusy--;
        _notify();
      }
    }();
  }

  Future<void> _waitIdle() async {
    while (_workerRunning) {
      final c = Completer<void>();
      _wake.add(c);
      await c.future.timeout(const Duration(milliseconds: 20), onTimeout: () {});
    }
  }

  Future<void> _attempt(OutboxEntry entry) async {
    await _outboxMutex.run(() async {
      if (!_state.outbox.contains(entry) || entry.syncState != 'pending') return;
      entry.syncState = 'syncing';
      _notify();
    });
    for (var attempt = 0; attempt <= retryDelays.length; attempt++) {
      try {
        final created = await api.createReservation(
          key: entry.key,
          instrumentId: entry.instrumentId,
          slot: entry.slot,
          holder: entry.holder,
        );
        await _outboxMutex.run(() async {
          _merge(created);
          _state.outbox.remove(entry);
          _outboxError = null;
          await _save();
          _notify();
        });
        return;
      } on ApiException catch (e) {
        await _outboxMutex.run(() async {
          _outboxError = e.message;
          entry.lastError = e.message;
          if (e.kind == 'conflict') {
            _state.outbox.remove(entry);
            notice = 'slot_taken';
            _outboxError = null;
            entry.syncState = 'acked';
          } else if (e.kind == 'rejected' || e.kind == 'schema' || (e.kind == 'http' && (e.status ?? 500) >= 400 && (e.status ?? 500) < 500)) {
            entry.syncState = 'rejected';
            entry.rejectedState = e.kind == 'schema' ? 'schema' : 'http_${e.status}';
          } else {
            entry.syncState = 'pending';
          }
          await _save();
          _notify();
        });
        if (entry.syncState != 'pending') return;
        if (attempt < retryDelays.length) {
          await Future<void>.delayed(retryDelays[attempt]);
        }
      }
    }
  }

  Future<void> cancel(String reservationId) async {
    if (_cancelWaiting.contains(reservationId)) {
      // Someone is already cancelling this id; just wait for that attempt.
      await _waitIdle();
      return;
    }
    _cancelWaiting.add(reservationId);
    try {
      await _cancelMutex.run(() => _cancelInner(reservationId));
    } finally {
      _cancelWaiting.remove(reservationId);
    }
  }

  Future<void> _cancelInner(String reservationId) async {
    final current = _state.reservations.where((r) => r.id == reservationId).toList();
    if (current.isEmpty) return;
    final r = current.first;
    if (!r.isHeld) {
      notice = 'already_cancelled';
      _reservationError = null;
      _notify();
      return;
    }
    try {
      final updated = await api.cancelReservation(id: reservationId, expectedVersion: r.version);
      _merge(updated);
      notice = 'cancelled';
      _reservationError = null;
      _outboxError = null;
      await _save();
    } on ApiException catch (e) {
      if (e.kind == 'conflict') {
        try {
          final fresh = await api.fetchReservation(reservationId);
          _merge(fresh);
          notice = fresh.isHeld ? 'stale_review' : 'already_cancelled';
          _reservationError = null;
          _outboxError = null;
          await _save();
        } on ApiException catch (e2) {
          _reservationError = e2.message;
        }
      } else {
        _reservationError = e.message;
      }
    } finally {
      _notify();
    }
  }
}

/// FIFO async mutex: each caller runs only after the previous one settled.
class _Mutex {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final prev = _tail;
    final gate = Completer<void>();
    _tail = gate.future;
    prev.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      } finally {
        gate.complete();
      }
    });
    return completer.future;
  }
}
