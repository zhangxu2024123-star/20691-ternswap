import 'package:flutter/material.dart';

import 'models.dart';
import 'tern_controller.dart';

/// Copy for controller notices. Keep codes and wording stable.
String noticeCopy(String code) {
  switch (code) {
    case 'cancelled':
      return 'Cancelled. The instrument is free again.';
    case 'stale_review':
      return 'This reservation changed elsewhere. Review the latest state.';
    case 'already_cancelled':
      return 'Already cancelled.';
    case 'slot_taken':
      return 'That slot was just taken. Pick another one.';
    default:
      return code;
  }
}

const List<String> kTideSlots = ['AM', 'PM', 'DUSK'];

class TernApp extends StatefulWidget {
  const TernApp({super.key, required this.controller});
  final TernController controller;

  @override
  State<TernApp> createState() => _TernAppState();
}

class _TernAppState extends State<TernApp> {
  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TernSwap',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0B6E6B)),
        useMaterial3: true,
      ),
      home: TernHome(controller: widget.controller),
    );
  }
}

class TernHome extends StatelessWidget {
  const TernHome({super.key, required this.controller});
  final TernController controller;

  Future<void> _openReserveSheet(BuildContext context, Instrument instrument) async {
    final slot = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Reserve ${instrument.name}', style: Theme.of(sheetContext).textTheme.titleMedium),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final s in kTideSlots)
                    ActionChip(
                      key: Key('slot-$s'),
                      label: Text(s),
                      onPressed: () => Navigator.of(sheetContext).pop(s),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (slot != null) {
      await controller.reserve(instrument, slot);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('TernSwap'),
            actions: [
              IconButton(
                key: const Key('refresh-catalog'),
                tooltip: 'Refresh catalog',
                icon: const Icon(Icons.sync),
                onPressed: () => controller.loadCatalog(),
              ),
            ],
          ),
          // One scroll view with the notice pinned at the top: when a notice
          // arrives while the user is scrolled down to a reservation, it stays
          // on screen instead of appearing off-screen above the list.
          body: RefreshIndicator(
            onRefresh: () => controller.syncAll(),
            child: Column(
              children: [
                if (controller.notice != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Card(
                      key: const Key('notice-card'),
                      color: theme.colorScheme.secondaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            Expanded(child: Text(noticeCopy(controller.notice!), key: const Key('notice'))),
                            IconButton(
                              key: const Key('dismiss-notice'),
                              tooltip: 'Dismiss',
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                controller.notice = null;
                                controller.clearNotice();
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: ListView(
              key: const Key('home-scroll'),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                Text('Tidebank instruments', style: theme.textTheme.titleLarge),
                const SizedBox(height: 4),
                Text(
                  'Reserve a field instrument for the next low tide. Reservations made offline are kept on this device until Tidebank answers.',
                  style: theme.textTheme.bodySmall,
                ),
                if (controller.syncing)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('Syncing…', key: const Key('sync-badge'), style: theme.textTheme.labelMedium),
                  ),
                if (controller.lastError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      controller.lastError!,
                      key: const Key('last-error'),
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                const SizedBox(height: 8),
                if (controller.instruments.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text('No instruments yet. Refresh the catalog to begin.', key: Key('catalog-empty')),
                  ),
                for (final i in controller.instruments) _instrumentCard(context, i),
                if (controller.hasMore)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const Key('load-more'),
                      onPressed: () => controller.loadMoreCatalog(),
                      child: const Text('Load more instruments'),
                    ),
                  ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(child: Text('My reservations', style: theme.textTheme.titleLarge)),
                    TextButton(
                      key: const Key('refresh-reservations'),
                      onPressed: () => controller.refreshReservations(),
                      child: const Text('Refresh'),
                    ),
                  ],
                ),
                if (controller.reservations.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Nothing reserved yet.', key: Key('reservations-empty')),
                  ),
                for (final r in controller.reservations) _reservationTile(context, r),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(child: Text('Sync queue', style: theme.textTheme.titleLarge)),
                    TextButton(
                      key: const Key('retry-outbox'),
                      onPressed: () => controller.retryOutbox(),
                      child: const Text('Retry queued'),
                    ),
                  ],
                ),
                if (controller.outbox.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Queue is empty.', key: Key('outbox-empty')),
                  ),
                for (final o in controller.outbox) _outboxTile(context, o),
              ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _instrumentCard(BuildContext context, Instrument i) {
    final theme = Theme.of(context);
    return Card(
      key: Key('instrument-${i.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(i.name, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 2),
                  Text('${i.category} · fee \$${(i.feeCents / 100).toStringAsFixed(2)}', style: theme.textTheme.bodySmall),
                  const SizedBox(height: 2),
                  Text('v${i.version}', key: Key('version-${i.id}'), style: theme.textTheme.labelSmall),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              key: Key('reserve-${i.id}'),
              onPressed: () => _openReserveSheet(context, i),
              child: const Text('Reserve'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _reservationTile(BuildContext context, Reservation r) {
    final theme = Theme.of(context);
    return Card(
      key: Key('reservation-${r.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(r.instrumentName, style: theme.textTheme.titleSmall),
                  const SizedBox(height: 2),
                  Text('${r.slot} · ${r.holder} · ${r.state}', key: Key('reservation-state-${r.id}')),
                  const SizedBox(height: 2),
                  Text('v${r.version}', key: Key('reservation-version-${r.id}'), style: theme.textTheme.labelSmall),
                ],
              ),
            ),
            if (r.isHeld)
              OutlinedButton(
                key: Key('cancel-${r.id}'),
                onPressed: () => controller.cancel(r.id),
                child: const Text('Cancel'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _outboxTile(BuildContext context, OutboxEntry o) {
    final theme = Theme.of(context);
    return Card(
      key: Key('outbox-${o.key}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${o.instrumentName} · ${o.slot}', style: theme.textTheme.titleSmall),
            const SizedBox(height: 2),
            Text(o.syncState, key: Key('outbox-state-${o.key}')),
            if (o.lastError != null) ...[
              const SizedBox(height: 2),
              Text(o.lastError!, style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }
}
