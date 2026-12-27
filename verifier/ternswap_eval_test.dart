// Independent black-box acceptance suite for TernSwap (order 20691).
//
// It is copied into a scratch package by verifier/verify.py next to the
// candidate's lib/ and talks to the app ONLY through its documented public
// API (main.dart entry contract, TernController, TernApp, StateStore file
// format) and against a real loopback HTTP server that enforces the Tidebank
// wire contract. It never imports candidate internals beyond those entry
// points and never reads candidate source text.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ternswap/api_client.dart';
import 'package:ternswap/models.dart';
import 'package:ternswap/state_store.dart';
import 'package:ternswap/tern_app.dart';
import 'package:ternswap/tern_controller.dart';

import 'tidebank_fake.dart';

Future<void> waitFor(bool Function() condition, {String what = 'condition', int timeoutMs = 5000}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsedMilliseconds > timeoutMs) {
      fail('timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<http.Response> rawPost(Uri uri, Map<String, Object?> body, {Map<String, String>? headers}) async {
  final client = http.Client();
  try {
    final req = http.Request('POST', uri)
      ..headers.addAll({'content-type': 'application/json', ...?headers})
      ..body = jsonEncode(body);
    final streamed = await client.send(req).timeout(const Duration(seconds: 3));
    return await http.Response.fromStream(streamed);
  } finally {
    client.close();
  }
}

class Harness {
  Harness._(this.fake, this.dir, this.file);
  final TidebankFake fake;
  final Directory dir;
  final File file;
  final List<TernController> _controllers = [];

  static Future<Harness> create() async {
    final fake = TidebankFake();
    await fake.start();
    final dir = await Directory.systemTemp.createTemp('ternswap_eval_');
    return Harness._(fake, dir, File('${dir.path}${Platform.pathSeparator}state.json'));
  }

  TernController controller({List<Duration>? retryDelays, int timeoutMs = 500}) {
    final c = TernController(
      api: ApiClient(baseUri: fake.baseUri, timeout: Duration(milliseconds: timeoutMs)),
      store: StateStore(file),
      retryDelays: retryDelays ?? const [Duration(milliseconds: 10), Duration(milliseconds: 10)],
    );
    _controllers.add(c);
    return c;
  }

  Future<Map<String, dynamic>> saved() async => jsonDecode(await file.readAsString()) as Map<String, dynamic>;

  Future<void> dispose() async {
    for (final c in _controllers) {
      try {
        c.dispose();
      } catch (_) {
        // TernApp may already have disposed the controller during widget teardown.
      }
    }
    await fake.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  }
}

List<String> createKeys(TidebankFake fake) => fake.log
    .where((l) => l.startsWith('POST /v1/reservations key='))
    .map((l) => l.substring('POST /v1/reservations key='.length))
    .toList();

Future<void> pumpUntil(WidgetTester tester, bool Function() condition, {int timeoutMs = 5000}) async {
  await tester.runAsync(() => waitFor(condition, timeoutMs: timeoutMs));
  await tester.pump();
}

void main() {
  LiveTestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  // ------------------------------------------------------------------ BASELINE
  test('B01 first load walks every catalog page, persists, and a normal reservation works', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.init();
    expect(c.instruments, isEmpty);
    await c.loadCatalog();
    expect(c.instruments.length, 7, reason: 'catalog spans three server pages');
    expect(c.instruments.map((e) => e.id).toSet().length, 7);
    expect(c.hasMore, isFalse);
    expect(c.nextCursor, isNull);
    expect(c.catalogVersions, {'tide-101': 3, 'tide-102': 1, 'tide-103': 7, 'tide-104': 2, 'tide-105': 4, 'tide-106': 1, 'tide-107': 5});
    expect(c.lastError, isNull);
    expect(c.syncing, isFalse);
    final saved = await h.saved();
    expect((saved['instruments'] as List).length, 7);
    final inst = c.instruments.firstWhere((i) => i.id == 'tide-101');
    await c.reserve(inst, 'AM');
    expect(c.reservations.single.instrumentId, 'tide-101');
    expect(c.reservations.single.state, 'held');
    expect(c.reservations.single.version, 1);
    expect(c.reservations.single.idempotencyKey, createKeys(h.fake).single);
    expect(c.outbox, isEmpty);
    expect(c.lastError, isNull);
    expect(c.notice, isNull);
    final restored = await StateStore(h.file).load();
    expect(restored.reservations.single.id, c.reservations.single.id);
    expect(restored.instruments.length, 7);
  });

  test('B02 refreshing the catalog replaces removed items and updates versions', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    h.fake.removeInstrument('tide-103');
    h.fake.bumpInstrumentVersion('tide-101', name: 'Saltmarsh tide gauge Mk II');
    await c.loadCatalog();
    expect(c.instruments.length, 6);
    expect(c.instruments.any((i) => i.id == 'tide-103'), isFalse);
    expect(c.instruments.first.name, 'Saltmarsh tide gauge Mk II');
    expect(c.instruments.first.version, 4);
    expect(c.catalogVersions.containsKey('tide-103'), isFalse);
    expect(c.catalogVersions['tide-101'], 4);
    expect(c.catalogVersions.length, 6);
    expect((await h.saved())['catalog_versions']['tide-101'], 4);
  });

  test('B03 UTF-8 catalog and reservation names without a charset parameter', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    h.fake.overrideCatalogName = '盐沼潮位计 · Δ';
    h.fake.overrideReservationName = '盐沼潮位计 · Δ';
    final c = h.controller();
    await c.loadCatalog();
    expect(c.instruments.first.name, '盐沼潮位计 · Δ');
    expect(c.lastError, isNull);
    await c.reserve(c.instruments.first, 'DUSK');
    expect(c.reservations.single.instrumentName, '盐沼潮位计 · Δ');
    final saved = await h.saved();
    expect(saved['reservations'][0]['instrument_name'], '盐沼潮位计 · Δ');
  });

  test('B04 malformed catalog item is rejected without destroying the good cache', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    final before = c.instruments.map((i) => i.id).toList();
    h.fake.corruptNextCatalogItem = true;
    await c.loadCatalog();
    expect(c.lastError, isNotNull, reason: 'schema problem must surface');
    expect(c.instruments.map((i) => i.id).toList(), before);
    expect(c.catalogVersions, {'tide-101': 3, 'tide-102': 1, 'tide-103': 7, 'tide-104': 2, 'tide-105': 4, 'tide-106': 1, 'tide-107': 5});
    expect(c.syncing, isFalse);
    await c.loadCatalog();
    expect(c.lastError, isNull);
    expect(c.instruments.length, 7);
  });

  test('B05 failure after the first catalog page commits nothing; next refresh recovers', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    final before = c.instruments.map((i) => i.id).toList();
    h.fake.bumpInstrumentVersion('tide-107');
    h.fake.catalogFailAfterFirstPage = 1;
    await c.loadCatalog();
    expect(c.lastError, isNotNull);
    expect(c.instruments.map((i) => i.id).toList(), before, reason: 'must not partially overwrite cache');
    expect(c.catalogVersions['tide-107'], 5, reason: 'version map stays consistent with cached items');
    expect(c.syncing, isFalse);
    await c.loadCatalog();
    expect(c.lastError, isNull);
    expect(c.catalogVersions['tide-107'], 6);
    expect(c.instruments.length, 7);
  });

  test('B06 fresh load that fails mid-pagination leaves no half catalog', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    await StateStore(h.file).save(AppState());
    final c = h.controller();
    h.fake.catalogFailAfterFirstPage = 1;
    await c.loadCatalog();
    expect(c.lastError, isNotNull);
    expect(c.instruments, isEmpty);
    expect(c.hasMore, isFalse);
    expect(c.catalogVersions, isEmpty);
    expect((await h.saved())['instruments'], isEmpty);
    await c.loadCatalog();
    expect(c.lastError, isNull);
    expect(c.instruments.length, 7);
  });

  test('B07 a cursor that does not advance is a schema error, not an endless loop', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    h.fake.catalogCursorStuck = true;
    await c.loadCatalog().timeout(const Duration(seconds: 3));
    expect(c.lastError, isNotNull);
    expect(c.instruments, isEmpty);
    expect(c.hasMore, isFalse);
    expect(h.fake.countsFor('catalog') <= 4, isTrue, reason: 'bounded requests');
    h.fake.catalogCursorStuck = false;
    await c.loadCatalog();
    expect(c.lastError, isNull);
    expect(c.instruments.length, 7);
  });

  test('B08 loadMoreCatalog remains a working incremental page API', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final all = await ApiClient(baseUri: h.fake.baseUri).fetchCatalog();
    await StateStore(h.file).save(AppState(instruments: all.items, catalogVersions: {for (final i in all.items) i.id: i.version}, nextCursor: '3'));
    final c = h.controller();
    await c.init();
    expect(c.instruments.length, 3);
    expect(c.hasMore, isTrue);
    await c.loadMoreCatalog();
    expect(c.instruments.length, 6);
    expect(c.nextCursor, '6');
    await c.loadMoreCatalog();
    expect(c.instruments.length, 7);
    expect(c.hasMore, isFalse);
    expect(c.catalogVersions.length, 7);
    expect(c.lastError, isNull);
  });

  test('B09 two overlapping loadCatalog calls share one flight', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    h.fake.holdCatalog = true;
    final f1 = c.loadCatalog();
    await h.fake.waitHeld('catalog:');
    final f2 = c.loadCatalog();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(h.fake.countsFor('catalog'), 1, reason: 'second call must not start a second first-page GET');
    expect(h.fake.heldCount('catalog:'), 1);
    expect(c.syncing, isTrue);
    // Release the first page and let the rest of the walk complete freely.
    h.fake.holdCatalog = false;
    h.fake.release('catalog:');
    await Future.wait([f1, f2]);
    // Whatever the coalescing strategy, the walk stays bounded: a shared
    // flight fetches 3 pages, a serialised second refresh 6; never more.
    expect(h.fake.countsFor('catalog') >= 3, isTrue);
    expect(h.fake.countsFor('catalog') <= 6, isTrue, reason: 'bounded catalog requests');
    expect(c.instruments.length, 7);
    expect(c.syncing, isFalse);
  });

  test('B10 syncAll refreshes both catalog versions and server-side reservation changes', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'AM');
    final id = c.reservations.single.id;
    h.fake.bumpInstrumentVersion('tide-102');
    await rawPost(h.fake.baseUri.resolve('/__control/cancel-external'), {'id': id});
    await c.syncAll();
    expect(c.catalogVersions['tide-102'], 2);
    expect(c.instruments.firstWhere((i) => i.id == 'tide-102').version, 2);
    expect(c.reservations.single.state, 'cancelled');
    expect(c.reservations.single.version, 2);
    expect(c.lastError, isNull);
    final saved = await h.saved();
    expect(saved['reservations'][0]['state'], 'cancelled');
  });

  test('B11 refreshReservations never lets an older GET overwrite a newer local state', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'PM');
    final id = c.reservations.single.id;
    h.fake.holdGet = true;
    final refresh = c.refreshReservations();
    await h.fake.waitHeld('get');
    // While the GET response (snapshot v1 held) is delayed, the user cancels.
    await c.cancel(id);
    expect(c.reservations.single.state, 'cancelled');
    expect(c.reservations.single.version, 2);
    expect(c.notice, 'cancelled');
    h.fake.holdGet = false;
    h.fake.release('get');
    await refresh;
    expect(c.reservations.single.state, 'cancelled', reason: 'stale GET response must not resurrect the hold');
    expect(c.reservations.single.version, 2);
    expect(c.notice, 'cancelled');
    expect(c.lastError, isNull);
    final saved = await h.saved();
    expect(saved['reservations'][0]['state'], 'cancelled');
  });

  test('B12 refreshReservations continues past one failing record and reports the error', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments[0], 'AM');
    await c.reserve(c.instruments[1], 'AM');
    final second = c.reservations[1].id;
    h.fake.bumpReservationHolder(second, 'buoy-office');
    h.fake.get503 = 1;
    await c.refreshReservations();
    expect(c.lastError, isNotNull, reason: 'the failed first GET must be reported');
    expect(c.reservations[1].holder, 'buoy-office');
    expect(c.reservations[1].version, 2);
    await c.refreshReservations();
    expect(c.lastError, isNull);
  });

  // ------------------------------------------------------- OUTBOX & RETRIES
  test('T20 a dropped connection after server commit is retried with the same key and yields one hold', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    h.fake.createDropAfterCommit = 1;
    await c.reserve(c.instruments.first, 'AM');
    expect(h.fake.countsFor('created'), 1);
    expect(h.fake.countsFor('create'), 2);
    expect(createKeys(h.fake).toSet().length, 1, reason: 'same Idempotency-Key on retry');
    expect(c.outbox, isEmpty);
    expect(c.reservations.single.state, 'held');
    expect(c.reservations.single.idempotencyKey, createKeys(h.fake).first);
    expect(c.notice, isNull);
    expect(c.lastError, isNull);
    final saved = await h.saved();
    expect(saved['reservations'].length, 1);
    expect(saved['outbox'], isEmpty);
  });

  test('T21 a 503 returned after commit replays the stored hold instead of duplicating it', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    h.fake.create503AfterCommit = 1;
    await c.reserve(c.instruments[1], 'PM');
    expect(h.fake.countsFor('created'), 1);
    expect(h.fake.countsFor('replayed'), 1);
    expect(createKeys(h.fake).toSet().length, 1);
    expect(c.reservations.length, 1);
    expect(c.reservations.single.instrumentId, 'tide-102');
    expect(c.outbox, isEmpty);
    expect(c.notice, isNull);
    expect(c.lastError, isNull);
  });

  test('T22 a response timeout after commit is retried with the original key and adopts the hold', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller(timeoutMs: 350);
    await c.loadCatalog();
    h.fake.createSlowAfterCommitMs = 700;
    final sw = Stopwatch()..start();
    await c.reserve(c.instruments.first, 'DUSK');
    expect(sw.elapsedMilliseconds >= 340, isTrue, reason: 'the first attempt really timed out before the replay');
    expect(h.fake.countsFor('created'), 1);
    expect(createKeys(h.fake).toSet().length, 1);
    expect(c.reservations.single.instrumentId, 'tide-101');
    expect(c.reservations.single.slot, 'DUSK');
    expect(c.outbox, isEmpty);
    expect(c.notice, isNull);
    expect(c.lastError, isNull);
  });

  test('T23 two transient 503s before commit then success use one key and make one hold', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    h.fake.createFailBeforeCommit = 2;
    await c.reserve(c.instruments.first, 'AM');
    expect(h.fake.countsFor('create'), 3);
    expect(createKeys(h.fake).toSet().length, 1);
    expect(h.fake.countsFor('created'), 1);
    expect(c.outbox, isEmpty);
    expect(c.reservations.single.state, 'held');
    expect(c.lastError, isNull);
  });

  test('T24 exhausted retry budget leaves a pending entry that a later retry sends with the same key', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller(retryDelays: const [Duration(milliseconds: 5), Duration(milliseconds: 5)]);
    await c.loadCatalog();
    // More transient failures than the configured budget can absorb.
    h.fake.createFailBeforeCommit = c.retryDelays.length + 3;
    await c.reserve(c.instruments.first, 'AM');
    // Every send attempt carries the same intent key.
    expect(createKeys(h.fake).toSet().length, 1);
    expect(createKeys(h.fake).length >= 3, isTrue, reason: 'at least one attempt per configured retry budget');
    // A worker-style implementation may keep its own bounded backoff running
    // a little longer than reserve() waits; wait for it to settle.
    await waitFor(() => !c.syncing, what: 'outbox worker to settle', timeoutMs: 5000);
    if (c.reservations.isNotEmpty) {
      // It used its spare attempts to succeed once the fake stopped failing.
      expect(c.reservations.single.state, 'held');
      expect(c.outbox, isEmpty);
      expect(h.fake.countsFor('created'), 1);
      expect(h.fake.countsFor('create') <= 12, isTrue, reason: 'retries stay bounded');
      expect(c.lastError, isNull);
      return;
    }
    expect(c.outbox.length, 1);
    expect(c.outbox.single.syncState, 'pending');
    expect(c.outbox.single.lastError, isNotNull);
    expect(c.lastError, isNotNull);
    expect((await h.saved())['outbox'].single['sync_state'], 'pending');
    expect(c.syncing, isFalse);
    final before = h.fake.countsFor('create');
    expect(before <= 12, isTrue, reason: 'retries stay bounded');
    h.fake.createFailBeforeCommit = 0;
    await c.retryOutbox();
    await waitFor(() => c.outbox.isEmpty && !c.syncing, what: 'manual retry to deliver', timeoutMs: 5000);
    expect(h.fake.countsFor('create') > before, isTrue);
    expect(createKeys(h.fake).toSet().length, 1);
    expect(h.fake.countsFor('created'), 1);
    expect(c.reservations.single.state, 'held');
    expect(c.lastError, isNull);
  });

  test('T25 a terminal 422 moves the entry to rejected and it is never auto-retried', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    const ghost = Instrument(id: 'ghost-000', name: 'Retired buoy', category: 'buoy', feeCents: 1, version: 1, updatedAt: '2026-01-01T00:00:00Z');
    await c.reserve(ghost, 'AM');
    expect(h.fake.countsFor('create'), 1, reason: '422 is terminal, no transient retry');
    expect(c.outbox.length, 1);
    expect(c.outbox.single.syncState, 'rejected');
    expect(c.outbox.single.rejectedState, 'http_422');
    expect(c.outbox.single.lastError, isNotNull);
    expect(c.lastError, isNotNull);
    expect(c.reservations, isEmpty);
    expect((await h.saved())['outbox'].single['sync_state'], 'rejected');
    await c.retryOutbox();
    await c.retryOutbox();
    expect(h.fake.countsFor('create'), 1, reason: 'rejected entries are terminal');
    expect(c.outbox.single.syncState, 'rejected');
    // A terminal bad entry must not poison the queue for a valid intent.
    await c.reserve(c.instruments.first, 'PM');
    expect(c.reservations.single.instrumentId, 'tide-101');
    expect(c.reservations.single.state, 'held');
    expect(c.outbox.length, 1);
    expect(c.outbox.single.syncState, 'rejected');
  });

  test('T26 a slot held by someone else ends as slot_taken with no queued residue', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'AM');
    final first = c.reservations.single.id;
    await c.reserve(c.instruments.first, 'AM');
    expect(c.notice, 'slot_taken');
    expect(c.outbox, isEmpty);
    expect(c.reservations.length, 1);
    expect(c.reservations.single.id, first);
    expect(c.reservations.single.state, 'held');
    expect(c.lastError, isNull);
    expect(h.fake.countsFor('created'), 1);
    expect((await h.saved())['outbox'], isEmpty);
  });

  test('T27 reservations queued while a send is in flight drain one at a time', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    h.fake.holdCreate = true;
    final f1 = c.reserve(c.instruments[0], 'AM');
    await h.fake.waitHeld('create');
    final f2 = c.reserve(c.instruments[1], 'PM');
    final f3 = c.reserve(c.instruments[2], 'DUSK');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(h.fake.heldCount('create'), 1, reason: 'only one create may be in flight');
    expect(c.outbox.length, 3);
    h.fake.release('create');
    await h.fake.waitHeld('create', count: 2);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(h.fake.heldCount('create'), 1, reason: 'the second request waits for the first to finish');
    expect(h.fake.countsFor('create'), 2);
    h.fake.release('create');
    await h.fake.waitHeld('create', count: 3);
    h.fake.release('create');
    await Future.wait([f1, f2, f3]);
    expect(c.outbox, isEmpty);
    expect(c.reservations.length, 3);
    expect(c.reservations.map((r) => r.instrumentId).toSet(), {'tide-101', 'tide-102', 'tide-103'});
    expect(createKeys(h.fake).toSet().length, 3);
    expect(h.fake.countsFor('created'), 3);
    expect(c.syncing, isFalse);
    expect(c.lastError, isNull);
  });

  test('T28 repeated taps for one intent while in flight collapse to one hold and one key', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    h.fake.holdCreate = true;
    final f1 = c.reserve(c.instruments.first, 'AM');
    await h.fake.waitHeld('create');
    final f2 = c.reserve(c.instruments.first, 'AM');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(h.fake.heldCount('create'), 1);
    expect(c.outbox.length, 1, reason: 'a duplicate tap for the same queued intent is not a second intent');
    // Keep the gate shut only for the first request; later requests pass.
    h.fake.holdCreate = false;
    h.fake.release('create');
    await Future.wait([f1, f2]).timeout(const Duration(seconds: 5));
    expect(createKeys(h.fake).length, 1);
    expect(h.fake.countsFor('created'), 1);
    expect(c.reservations.length, 1);
    expect(c.outbox, isEmpty);
    expect(c.notice, isNull);
    // After completion a fresh tap is a new intent and gets the honest 409.
    await c.reserve(c.instruments.first, 'AM');
    expect(c.notice, 'slot_taken');
    expect(createKeys(h.fake).toSet().length, 2);
  });

  test('T29 crash recovery re-arms an interrupted syncing entry and adopts the already committed hold', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    // The previous process persisted this entry as in-flight and died.
    final state = AppState(outbox: [
      OutboxEntry(
        key: 'key-crash-1',
        instrumentId: 'tide-101',
        instrumentName: 'Saltmarsh tide gauge',
        slot: 'AM',
        holder: 'tideguest',
        feeCents: 1800,
        enqueuedAt: DateTime.utc(2026, 12, 27, 12),
        syncState: 'syncing',
      ),
    ]);
    await StateStore(h.file).save(state);
    // Meanwhile the server had committed that very request.
    final response = await rawPost(
      h.fake.baseUri.resolve('/v1/reservations'),
      {'instrument_id': 'tide-101', 'slot': 'AM', 'holder': 'tideguest'},
      headers: {'Idempotency-Key': 'key-crash-1'},
    );
    expect(response.statusCode, 201);
    final committedId = (jsonDecode(response.body) as Map<String, dynamic>)['id'];
    final c = h.controller();
    await c.init();
    expect(c.outbox.single.syncState, 'pending', reason: 'interrupted sends are sendable again');
    expect((await h.saved())['outbox'].single['sync_state'], 'pending');
    await c.retryOutbox();
    expect(createKeys(h.fake), ['key-crash-1', 'key-crash-1']);
    expect(createKeys(h.fake).toSet(), {'key-crash-1'});
    expect(h.fake.countsFor('created'), 1);
    expect(h.fake.countsFor('replayed'), 1);
    expect(c.reservations.single.id, committedId);
    expect(c.reservations.single.state, 'held');
    expect(c.reservations.single.version, 1);
    expect(c.outbox, isEmpty);
    expect(c.lastError, isNull);
    final saved = await h.saved();
    expect(saved['outbox'], isEmpty);
    expect(saved['reservations'].single['id'], committedId);
  });

  // ---------------------------------------------------- CANCEL & VERSIONS
  test('C40 a normal cancel sends the cached version and persists the cancelled record', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'AM');
    final id = c.reservations.single.id;
    await c.cancel(id);
    expect(c.notice, 'cancelled');
    expect(c.reservations.single.state, 'cancelled');
    expect(c.reservations.single.version, 2);
    expect(c.lastError, isNull);
    expect(h.fake.countsFor('cancelled'), 1);
    final saved = await h.saved();
    expect(saved['reservations'].single['state'], 'cancelled');
    expect(saved['reservations'].single['version'], 2);
  });

  test('C41 stale cancel conflict refreshes for review and never blindly retries; a second explicit cancel succeeds', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'AM');
    final id = c.reservations.single.id;
    await rawPost(h.fake.baseUri.resolve('/__control/touch'), {'id': id, 'holder': 'lighthouse-team'});
    await c.cancel(id);
    expect(h.fake.countsFor('cancel'), 1, reason: '409 must not be auto-retried');
    expect(c.notice, 'stale_review');
    expect(c.lastError, isNull);
    expect(c.reservations.single.state, 'held', reason: 'someone else still holds it');
    expect(c.reservations.single.holder, 'lighthouse-team');
    expect(c.reservations.single.version, 2);
    expect((await h.saved())['reservations'].single['version'], 2);
    // User has reviewed the refreshed state and taps Cancel again.
    await c.cancel(id);
    expect(c.notice, 'cancelled');
    expect(c.reservations.single.state, 'cancelled');
    expect(c.reservations.single.version, 3);
    expect(h.fake.countsFor('cancel'), 2);
    expect(h.fake.countsFor('cancelled'), 1);
    expect(c.lastError, isNull);
  });

  test('C42 cancel conflict caused by a remote cancellation resolves as already_cancelled', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments[2], 'DUSK');
    final id = c.reservations.single.id;
    await rawPost(h.fake.baseUri.resolve('/__control/cancel-external'), {'id': id});
    await c.cancel(id);
    expect(h.fake.countsFor('cancel'), 1);
    expect(c.notice, 'already_cancelled');
    expect(c.lastError, isNull);
    expect(c.reservations.single.state, 'cancelled');
    expect(c.reservations.single.version, 2);
    expect((await h.saved())['reservations'].single['state'], 'cancelled');
    // A local repeat is a no-op on the network and reports already_cancelled.
    await c.cancel(id);
    expect(c.notice, 'already_cancelled');
    expect(h.fake.countsFor('cancel'), 1);
    expect(c.lastError, isNull);
  });

  test('C43 a double-tapped cancel shares one request and keeps a clean notice', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'AM');
    final id = c.reservations.single.id;
    h.fake.holdCancel = true;
    final f1 = c.cancel(id);
    await h.fake.waitHeld('cancel');
    final f2 = c.cancel(id);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(h.fake.heldCount('cancel'), 1, reason: 'one cancel request for two taps');
    h.fake.release('cancel');
    await Future.wait([f1, f2]);
    expect(h.fake.countsFor('cancel'), 1);
    expect(h.fake.countsFor('cancelled'), 1);
    expect(c.notice, 'cancelled');
    expect(c.lastError, isNull);
    expect(c.reservations.single.state, 'cancelled');
    expect(c.reservations.single.version, 2);
  });

  test('C44 a transient cancel failure leaves the hold untouched and a later explicit cancel works', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'AM');
    final id = c.reservations.single.id;
    h.fake.cancelFail503 = 1;
    await c.cancel(id);
    expect(c.notice, isNot('cancelled'));
    expect(c.lastError, isNotNull);
    expect(c.reservations.single.state, 'held');
    expect(c.reservations.single.version, 1);
    expect((await h.saved())['reservations'].single['state'], 'held');
    await c.cancel(id);
    expect(c.notice, 'cancelled');
    expect(c.reservations.single.state, 'cancelled');
    expect(c.reservations.single.version, 2);
    expect(c.lastError, isNull);
  });

  test('C45 conflict followed by a failing refresh is reported and not retried until the user acts', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'AM');
    final id = c.reservations.single.id;
    await rawPost(h.fake.baseUri.resolve('/__control/cancel-external'), {'id': id});
    h.fake.get503 = 1;
    await c.cancel(id);
    expect(h.fake.countsFor('cancel'), 1);
    expect(c.lastError, isNotNull, reason: 'the failed refresh must surface');
    expect(c.notice, isNot('cancelled'));
    expect(c.notice, isNot('already_cancelled'));
    expect(c.reservations.single.state, 'held');
    expect(c.reservations.single.version, 1);
    await c.refreshReservations();
    expect(c.lastError, isNull);
    expect(c.reservations.single.state, 'cancelled');
    expect(c.reservations.single.version, 2);
  });

  test('C46 cancelling a locally cancelled record is an offline no-op with already_cancelled', () async {
    final h = await Harness.create();
    addTearDown(h.dispose);
    final c = h.controller();
    await c.loadCatalog();
    await c.reserve(c.instruments.first, 'AM');
    final id = c.reservations.single.id;
    await c.cancel(id);
    expect(c.notice, 'cancelled');
    final before = h.fake.countsFor('cancel');
    await c.cancel(id);
    expect(c.notice, 'already_cancelled');
    expect(h.fake.countsFor('cancel'), before);
    expect(c.lastError, isNull);
    expect(c.reservations.single.state, 'cancelled');
  });

  // ------------------------------------------------------------- WIDGET / UI
  testWidgets('U01 launch on a 390x844 phone loads every page from the refresh button', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final h = (await tester.runAsync(Harness.create))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    final c = h.controller();
    await tester.runAsync(c.init);
    await tester.pumpWidget(TernApp(controller: c));
    expect(find.text('TernSwap'), findsOneWidget);
    expect(find.byKey(const Key('catalog-empty')), findsOneWidget);
    expect(find.byKey(const Key('load-more')), findsNothing);
    await tester.tap(find.byKey(const Key('refresh-catalog')));
    await pumpUntil(tester, () => c.instruments.length == 7 && !c.syncing);
    expect(c.lastError, isNull);
    expect(find.byKey(const Key('catalog-empty')), findsNothing);
    expect(find.text('Saltmarsh tide gauge'), findsOneWidget);
    expect(find.byKey(const Key('load-more')), findsNothing, reason: 'full refresh already walked all pages');
    await tester.dragUntilVisible(find.byKey(const Key('instrument-tide-107')), find.byKey(const Key('home-scroll')), const Offset(0, -120));
    await tester.pump();
    expect(find.text('Larval drift net'), findsOneWidget);
    expect(find.byKey(const Key('version-tide-107')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('U02 reserve through the bottom sheet survives a dropped connection and shows one clean hold', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final h = (await tester.runAsync(Harness.create))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    final c = h.controller();
    await tester.runAsync(c.init);
    await tester.pumpWidget(TernApp(controller: c));
    await tester.runAsync(c.loadCatalog);
    await tester.pump();
    h.fake.createDropAfterCommit = 1;
    await tester.tap(find.byKey(const Key('reserve-tide-101')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('slot-AM')), findsOneWidget);
    await tester.tap(find.byKey(const Key('slot-AM')));
    await tester.runAsync(() => waitFor(() => c.reservations.length == 1 && c.outbox.isEmpty && !c.syncing));
    await tester.pump();
    expect(find.byKey(const Key('notice')), findsNothing, reason: 'no misleading slot_taken notice');
    expect(find.byKey(const Key('last-error')), findsNothing);
    await tester.dragUntilVisible(find.byKey(const Key('reservation-res-001')), find.byKey(const Key('home-scroll')), const Offset(0, -120));
    await tester.pump();
    expect(find.byKey(const Key('reservation-res-001')), findsOneWidget);
    expect(find.text('AM · tideguest · held'), findsOneWidget);
    expect(find.byKey(const Key('cancel-res-001')), findsOneWidget);
    expect(h.fake.countsFor('created'), 1);
    expect(createKeys(h.fake).toSet().length, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('U03 UI shows stale-review notice after a conflict and a second tap cancels with the refreshed version', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final h = (await tester.runAsync(Harness.create))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    final c = h.controller();
    await tester.runAsync(c.init);
    await tester.runAsync(c.loadCatalog);
    await tester.runAsync(() => c.reserve(c.instruments.first, 'AM'));
    final id = c.reservations.single.id;
    await tester.runAsync(() => rawPost(h.fake.baseUri.resolve('/__control/touch'), {'id': id, 'holder': 'lighthouse-team'}));
    await tester.pumpWidget(TernApp(controller: c));
    await tester.pump();
    await tester.dragUntilVisible(find.byKey(Key('cancel-$id')), find.byKey(const Key('home-scroll')), const Offset(0, -120));
    await tester.pump();
    await tester.tap(find.byKey(Key('cancel-$id')));
    // Real IO and HTTP complete on the live binding; give the controller time
    // and then pump so the UI reflects the outcome.
    await tester.runAsync(() => waitFor(() => c.notice != null && !c.syncing));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    // The notice must be on screen even though the list is scrolled down to
    // the reservation, so the message is actually visible to the user.
    expect(find.byKey(const Key('notice')), findsOneWidget);
    expect(tester.getRect(find.byKey(const Key('notice'))).bottom <= 844, isTrue);
    expect(tester.getRect(find.byKey(const Key('notice'))).top >= 0, isTrue);
    expect(c.notice, 'stale_review');
    expect(find.text('This reservation changed elsewhere. Review the latest state.'), findsOneWidget);
    expect(find.byKey(const Key('last-error')), findsNothing);
    expect(find.text('AM · lighthouse-team · held'), findsOneWidget);
    expect(find.text('v2'), findsWidgets);
    expect(find.byKey(Key('cancel-$id')), findsOneWidget, reason: 'still held, so the user can decide again');
    expect(h.fake.countsFor('cancel'), 1);
    await tester.tap(find.byKey(Key('cancel-$id')));
    await tester.runAsync(() => waitFor(() => c.notice == 'cancelled' && !c.syncing));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    expect(find.byKey(const Key('notice')), findsOneWidget);
    expect(find.text('Cancelled. The instrument is free again.'), findsOneWidget);
    expect(find.text('AM · lighthouse-team · cancelled'), findsOneWidget);
    expect(find.byKey(Key('cancel-$id')), findsNothing);
    expect(h.fake.countsFor('cancel'), 2);
    expect(h.fake.countsFor('cancelled'), 1);
    expect(tester.takeException(), isNull);
  });
}
