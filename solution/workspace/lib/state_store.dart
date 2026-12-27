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

/// JSON file state store. Writes go to a sibling temp file and are renamed
/// over the previous snapshot so a crash cannot leave a half-written file.
class StateStore {
  StateStore(this.file);

  final File file;

  /// Serialises every save on this store. The controller fires saves without
  /// waiting for each other (queueing while a send is in flight), so two
  /// writers could otherwise share one temp file and race on the rename.
  Future<void> _writeTail = Future<void>.value();

  Future<AppState> load() async {
    try {
      if (!await file.exists()) return AppState();
      return AppState.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      // A corrupt snapshot must not brick the app; start clean.
      return AppState();
    }
  }

  /// Writes a consistent snapshot. Saves run strictly one after another in
  /// call order, each through its own temp file. The new snapshot is renamed
  /// over the old one, never after deleting the old one first.
  Future<void> save(AppState state) {
    final payload = jsonEncode(state.toJson());
    final next = _writeTail.then((_) async {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
      try {
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(file.path);
      } catch (_) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        rethrow;
      }
    });
    _writeTail = next.then((_) {}, onError: (_) {});
    return next;
  }
}
