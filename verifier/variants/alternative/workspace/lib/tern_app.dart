import 'dart:async';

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

/// Alternative layout: a CustomScrollView with slivers and a notice banner
/// docked at the bottom of the Scaffold so it is visible at any scroll offset.
class TernHome extends StatelessWidget {
  const TernHome({super.key, required this.controller});
  final TernController controller;

  Future<void> _pickSlot(BuildContext context, Instrument instrument) async {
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
      unawaited(controller.reserve(instrument, slot));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final notice = controller.notice;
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
          bottomNavigationBar: notice == null
              ? null
              : SafeArea(
                  child: Material(
                    key: const Key('notice-card'),
                    color: theme.colorScheme.secondaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
                      child: Row(
                        children: [
                          Expanded(child: Text(noticeCopy(notice), key: const Key('notice'))),
                          IconButton(
                            key: const Key('dismiss-notice'),
                            tooltip: 'Dismiss',
                            icon: const Icon(Icons.close),
                            onPressed: controller.clearNotice,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
          body: RefreshIndicator(
            onRefresh: () => controller.syncAll(),
            child: CustomScrollView(
              key: const Key('home-scroll'),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverList.list(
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
                      const SizedBox(height: 32),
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
      child: ListTile(
        title: Text(i.name, style: theme.textTheme.titleMedium),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${i.category} · fee \$${(i.feeCents / 100).toStringAsFixed(2)}'),
            Text('v${i.version}', key: Key('version-${i.id}')),
          ],
        ),
        trailing: FilledButton(
          key: Key('reserve-${i.id}'),
          onPressed: () => _pickSlot(context, i),
          child: const Text('Reserve'),
        ),
      ),
    );
  }

  Widget _reservationTile(BuildContext context, Reservation r) {
    final theme = Theme.of(context);
    return Card(
      key: Key('reservation-${r.id}'),
      child: ListTile(
        title: Text(r.instrumentName, style: theme.textTheme.titleSmall),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${r.slot} · ${r.holder} · ${r.state}', key: Key('reservation-state-${r.id}')),
            Text('v${r.version}', key: Key('reservation-version-${r.id}')),
          ],
        ),
        trailing: r.isHeld
            ? OutlinedButton(
                key: Key('cancel-${r.id}'),
                onPressed: () => controller.cancel(r.id),
                child: const Text('Cancel'),
              )
            : null,
      ),
    );
  }

  Widget _outboxTile(BuildContext context, OutboxEntry o) {
    final theme = Theme.of(context);
    return Card(
      key: Key('outbox-${o.key}'),
      child: ListTile(
        title: Text('${o.instrumentName} · ${o.slot}', style: theme.textTheme.titleSmall),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(o.syncState, key: Key('outbox-state-${o.key}')),
            if (o.lastError != null) Text(o.lastError!),
          ],
        ),
      ),
    );
  }
}
