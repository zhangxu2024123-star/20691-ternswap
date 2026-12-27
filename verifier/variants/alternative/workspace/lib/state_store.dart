import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

/// Durable single-file state used by the app between launches.
class AppState {
  AppState({
    List<Instrument>? instruments,
    Map<String, int>? catalogVersions,
    this.nextCursor,
    List<Reservation>? reservations,
    List<OutboxEntry>? outbox,
  })  : instruments = instruments ?? [],
        catalogVersions = catalogVersions ?? {},
        reservations = reservations ?? [],
        outbox = outbox ?? [];

  List<Instrument> instruments;
  Map<String, int> catalogVersions;
  String? nextCursor;
  List<Reservation> reservations;
  List<OutboxEntry> outbox;

  Map<String, Object?> toJson() => {
        'schema': 1,
        'instruments': [
          for (final i in instruments)
            {
              'id': i.id,
              'name': i.name,
              'category': i.category,
              'fee_cents': i.feeCents,
              'version': i.version,
              'updated_at': i.updatedAt,
            }
        ],
        'catalog_versions': catalogVersions,
        'next_cursor': nextCursor,
        'reservations': [for (final r in reservations) r.toJson()],
        'outbox': [for (final o in outbox) o.toJson()],
      };

  static AppState fromJson(Object? raw) {
    if (raw is! Map) return AppState();
    final state = AppState();
    final instruments = raw['instruments'];
    if (instruments is List) {
      for (final i in instruments) {
        final parsed = Instrument.tryParse(i);
        if (parsed != null) state.instruments.add(parsed);
      }
    }
    final versions = raw['catalog_versions'];
    if (versions is Map) {
      versions.forEach((k, v) {
        if (k is String && v is int) state.catalogVersions[k] = v;
      });
    }
    final next = raw['next_cursor'];
    state.nextCursor = next is String ? next : null;
    final reservations = raw['reservations'];
    if (reservations is List) {
      for (final r in reservations) {
        final parsed = Reservation.tryParse(r);
        if (parsed != null) state.reservations.add(parsed);
      }
    }
    final outbox = raw['outbox'];
    if (outbox is List) {
      for (final o in outbox) {
        final parsed = OutboxEntry.tryParse(o);
        if (parsed != null) state.outbox.add(parsed);
      }
    }
    return state;
  }
}

/// Alternative JSON snapshot store: serialises saves through its own future
/// chain and writes each snapshot to a uniquely named sibling before an
/// atomic rename over the live file.
class StateStore {
  StateStore(this.file);

  final File file;
  Future<void> _chain = Future<void>.value();
  int _revision = 0;

  Future<AppState> load() async {
    try {
      if (!await file.exists()) return AppState();
      return AppState.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return AppState();
    }
  }

  Future<void> save(AppState state) {
    final text = jsonEncode(state.toJson());
    final rev = ++_revision;
    final completer = Completer<void>();
    _chain = _chain.then((_) async {
      try {
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.rev$rev.part');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(file.path);
        completer.complete();
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}
