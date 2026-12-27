/// Wire models for TernSwap. Wire field names are snake_case and stable.
class Instrument {
  const Instrument({
    required this.id,
    required this.name,
    required this.category,
    required this.feeCents,
    required this.version,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String category;
  final int feeCents;
  final int version;
  final String updatedAt;

  static Instrument? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final category = raw['category'];
    final fee = raw['fee_cents'];
    final version = raw['version'];
    final updatedAt = raw['updated_at'];
    if (id is! String || id.isEmpty || name is! String || category is! String) {
      return null;
    }
    if (fee is! int || version is! int || version < 1 || updatedAt is! String) {
      return null;
    }
    return Instrument(
      id: id,
      name: name,
      category: category,
      feeCents: fee,
      version: version,
      updatedAt: updatedAt,
    );
  }
}

class Reservation {
  const Reservation({
    required this.id,
    required this.instrumentId,
    required this.instrumentName,
    required this.slot,
    required this.holder,
    required this.feeCents,
    required this.state,
    required this.version,
    required this.idempotencyKey,
  });

  final String id;
  final String instrumentId;
  final String instrumentName;
  final String slot;
  final String holder;
  final int feeCents;

  /// Server lifecycle: `held` or `cancelled`.
  final String state;
  final int version;
  final String idempotencyKey;

  bool get isHeld => state == 'held';

  Reservation copyWith({String? state, int? version}) => Reservation(
        id: id,
        instrumentId: instrumentId,
        instrumentName: instrumentName,
        slot: slot,
        holder: holder,
        feeCents: feeCents,
        state: state ?? this.state,
        version: version ?? this.version,
        idempotencyKey: idempotencyKey,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'instrument_id': instrumentId,
        'instrument_name': instrumentName,
        'slot': slot,
        'holder': holder,
        'fee_cents': feeCents,
        'state': state,
        'version': version,
        'idempotency_key': idempotencyKey,
      };

  static Reservation? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final instrumentId = raw['instrument_id'];
    final instrumentName = raw['instrument_name'];
    final slot = raw['slot'];
    final holder = raw['holder'];
    final fee = raw['fee_cents'];
    final state = raw['state'];
    final version = raw['version'];
    final key = raw['idempotency_key'];
    if (id is! String || id.isEmpty || instrumentId is! String) return null;
    if (instrumentName is! String || slot is! String || holder is! String) {
      return null;
    }
    if (fee is! int || state is! String || version is! int) return null;
    if (key is! String) return null;
    if (state != 'held' && state != 'cancelled') return null;
    return Reservation(
      id: id,
      instrumentId: instrumentId,
      instrumentName: instrumentName,
      slot: slot,
      holder: holder,
      feeCents: fee,
      state: state,
      version: version,
      idempotencyKey: key,
    );
  }
}

/// Persisted user intent. [key] is generated once when the user first taps
/// Reserve and is reused for every later send of this same intent.
class OutboxEntry {
  OutboxEntry({
    required this.key,
    required this.instrumentId,
    required this.instrumentName,
    required this.slot,
    required this.holder,
    required this.feeCents,
    required this.enqueuedAt,
    this.syncState = 'pending',
    this.lastError,
    this.reservationId,
    this.rejectedState,
  });

  final String key;
  final String instrumentId;
  final String instrumentName;
  final String slot;
  final String holder;
  final int feeCents;
  final DateTime enqueuedAt;

  /// `pending` (may be sent), `syncing` (a send is in flight), `acked`
  /// (server confirmed; the reservation is authoritative), or `rejected`
  /// (a terminal business refusal such as 409/422; never retried automatically).
  String syncState;
  String? lastError;
  String? reservationId;
  String? rejectedState;

  Map<String, Object?> toJson() => {
        'key': key,
        'instrument_id': instrumentId,
        'instrument_name': instrumentName,
        'slot': slot,
        'holder': holder,
        'fee_cents': feeCents,
        'enqueued_at': enqueuedAt.toUtc().toIso8601String(),
        'sync_state': syncState,
        'last_error': lastError,
        'reservation_id': reservationId,
        'rejected_state': rejectedState,
      };

  static OutboxEntry? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key'];
    final instrumentId = raw['instrument_id'];
    final instrumentName = raw['instrument_name'];
    final slot = raw['slot'];
    final holder = raw['holder'];
    final fee = raw['fee_cents'];
    final at = raw['enqueued_at'];
    final sync = raw['sync_state'];
    if (key is! String || key.isEmpty || instrumentId is! String) return null;
    if (instrumentName is! String || slot is! String || holder is! String) {
      return null;
    }
    if (fee is! int || at is! String || sync is! String) return null;
    final when = DateTime.tryParse(at);
    if (when == null) return null;
    if (!const ['pending', 'syncing', 'acked', 'rejected'].contains(sync)) {
      return null;
    }
    return OutboxEntry(
      key: key,
      instrumentId: instrumentId,
      instrumentName: instrumentName,
      slot: slot,
      holder: holder,
      feeCents: fee,
      enqueuedAt: when,
      syncState: sync,
      lastError: raw['last_error'] as String?,
      reservationId: raw['reservation_id'] as String?,
      rejectedState: raw['rejected_state'] as String?,
    );
  }
}
