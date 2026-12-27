// Real Flutter render captures for TernSwap evidence.
//
// Run inside a scratch copy of a candidate workspace (see
// verifier/capture_screenshots.py):
//   flutter test --no-pub --update-goldens test/tern_render_test.dart
// Each golden is rasterised by flutter_tester for a 390x844 logical phone
// surface (DPR 1) with Roboto + MaterialIcons loaded from the SDK cache.
// This file uses the standard (automated) test binding, not the live one;
// real loopback HTTP is allowed by clearing HttpOverrides and is awaited
// inside tester.runAsync.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ternswap/api_client.dart';
import 'package:ternswap/state_store.dart';
import 'package:ternswap/tern_app.dart';
import 'package:ternswap/tern_controller.dart';

import 'tidebank_fake.dart';

Future<void> _loadFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? r'D:\dev\flutter_windows_3.35.5-stable\flutter';
  final dir = '$root/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final file = File('$dir/$f');
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      }
    }
    await loader.load();
  }

  await load('Roboto', ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf']);
  await load('MaterialIcons', ['materialicons-regular.otf']);
}

/// Lets real IO/HTTP progress on the live event loop, then pumps a frame.
Future<void> _settle(WidgetTester tester, bool Function() done) async {
  final sw = Stopwatch()..start();
  while (!done()) {
    if (sw.elapsedMilliseconds > 8000) fail('render: timed out waiting for app state');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump();
  }
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
  await tester.pump();
}

Future<void> _shot(WidgetTester tester, String name) async {
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
}

void main() {
  HttpOverrides.global = null;

  testWidgets('render: launch, catalog, conflict notice, cancellation', (tester) async {
    // The test binding installs its own HttpOverrides in its constructor, so
    // clearing the global again here (after the binding exists) is required
    // for real loopback HTTP to reach the fake server.
    HttpOverrides.global = null;
    await tester.runAsync(_loadFonts);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final fake = TidebankFake();
    await tester.runAsync(fake.start);
    addTearDown(() async => tester.runAsync(fake.close));
    final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('ternswap_render_'));
    addTearDown(() async => tester.runAsync(() => dir!.delete(recursive: true)));
    final c = TernController(
      api: ApiClient(baseUri: fake.baseUri, timeout: const Duration(seconds: 4)),
      store: StateStore(File('${dir!.path}/state.json')),
    );
    await tester.runAsync(c.init);
    await tester.pumpWidget(TernApp(controller: c));
    await tester.pump();
    await _shot(tester, '01_launch_empty');

    // First catalog refresh (initial: only the first page arrives).
    await tester.tap(find.byKey(const Key('refresh-catalog')));
    await _settle(tester, () => c.instruments.isNotEmpty && !c.syncing);
    await _shot(tester, '02_after_refresh');

    // Reserve through the real bottom sheet.
    await tester.tap(find.byKey(const Key('reserve-tide-101')));
    await tester.pumpAndSettle();
    await _shot(tester, '03a_slot_sheet');
    await tester.tap(find.byKey(const Key('slot-AM')));
    // The sheet's exit animation runs on the fake clock, while the HTTP work
    // runs on the real loopback; advance both until the hold is recorded.
    final sw = Stopwatch()..start();
    while (c.reservations.isEmpty || c.outbox.isNotEmpty || c.syncing) {
      if (sw.elapsedMilliseconds > 8000) fail('render: reservation did not settle');
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    await _shot(tester, '03_after_reserve');

    // Somebody else edits the hold, then this device taps Cancel.
    final id = c.reservations.first.id;
    await tester.runAsync(() => http.post(fake.baseUri.resolve('/__control/touch'),
        headers: {'content-type': 'application/json'}, body: jsonEncode({'id': id, 'holder': 'lighthouse-team'})));
    // Find the reservation's Cancel button, scrolling in small steps (an
    // initial-state page may have many queued entries below the hold).
    final cancel = find.byKey(Key('cancel-$id'));
    for (var i = 0; i < 30 && cancel.evaluate().isEmpty; i++) {
      await tester.drag(find.byKey(const Key('home-scroll')), const Offset(0, -120));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    await _shot(tester, '03b_before_cancel_tap');
    await tester.tap(cancel);
    final sw2 = Stopwatch()..start();
    while (c.syncing || (c.notice == null && c.lastError == null)) {
      if (sw2.elapsedMilliseconds > 8000) fail('render: cancel attempt did not settle');
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
    await tester.pump(const Duration(milliseconds: 50));
    await _shot(tester, '04_after_cancel_attempt');

    // Drain dart:io's idle keep-alive timers (15s) so the fake clock has no
    // pending timers when the test binding tears the tree down.
    await tester.pump(const Duration(seconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(seconds: 20));
  });
}
