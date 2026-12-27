import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ternswap/api_client.dart';
import 'package:ternswap/models.dart';
import 'package:ternswap/state_store.dart';
import 'package:ternswap/tern_app.dart';
import 'package:ternswap/tern_controller.dart';

void main() {
  test('wire models reject malformed records', () {
    expect(Instrument.tryParse({'id': 'x'}), isNull);
    final i = Instrument.tryParse({
      'id': 'tide-01',
      'name': 'Example tide gauge',
      'category': 'gauge',
      'fee_cents': 1200,
      'version': 2,
      'updated_at': '2026-01-01T00:00:00Z',
    });
    expect(i, isNotNull);
    expect(i!.version, 2);
    expect(Reservation.tryParse({'id': 'r1', 'state': 'mystery'}), isNull);
  });

  test('state snapshot round-trips through the file store', () async {
    final dir = await Directory.systemTemp.createTemp('ternswap_public_test_');
    addTearDown(() => dir.delete(recursive: true));
    final store = StateStore(File('${dir.path}/state.json'));
    final original = AppState(
      instruments: const [
        Instrument(id: 'tide-01', name: 'Example tide gauge', category: 'gauge', feeCents: 1200, version: 2, updatedAt: '2026-01-01T00:00:00Z'),
      ],
      catalogVersions: {'tide-01': 2},
      nextCursor: 'c2',
      outbox: [
        OutboxEntry(
          key: 'key-1',
          instrumentId: 'tide-01',
          instrumentName: 'Example tide gauge',
          slot: 'AM',
          holder: 'tideguest',
          feeCents: 1200,
          enqueuedAt: DateTime.utc(2026, 1, 1),
        ),
      ],
    );
    await store.save(original);
    final restored = await store.load();
    expect(restored.instruments.single.name, 'Example tide gauge');
    expect(restored.catalogVersions, {'tide-01': 2});
    expect(restored.nextCursor, 'c2');
    expect(restored.outbox.single.syncState, 'pending');
  });

  testWidgets('home renders an empty first launch without network', (tester) async {
    final dir = Directory.systemTemp.createTempSync('ternswap_public_widget_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final controller = TernController(
      api: ApiClient(baseUri: Uri.parse('http://127.0.0.1:9')),
      store: StateStore(File('${dir.path}/state.json')),
    );
    await tester.runAsync(controller.init);
    await tester.pumpWidget(TernApp(controller: controller));
    expect(find.text('TernSwap'), findsOneWidget);
    expect(find.byKey(const Key('catalog-empty')), findsOneWidget);
    expect(find.byKey(const Key('outbox-empty')), findsOneWidget);
  });
}
