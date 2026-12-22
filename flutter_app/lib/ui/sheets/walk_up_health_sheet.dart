// SPDX-License-Identifier: MPL-2.0
//
// Is the background walk-up guard staying alive on this phone? Also starts
// the trial, which runs the guard before there is a car to unlock.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/guard_health.dart';
import '../../services/guard_trial.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';
import 'activity_sheet.dart' show clockTime, dayLabel;

/// Android settings that can quietly stop the guard.
enum PhoneSetting { batteryOptimization, nearbyDevices, notifications, location }

typedef StandInCandidate = ({String address, String name, int rssi});

class WalkUpHealthView {
  final bool running;
  final GuardHealthSummary summary;
  final TrialConfig? trial;
  final TrialLog trialLog;

  /// Whether each setting is right for the guard.
  final Map<PhoneSetting, bool> settings;

  /// A real car's walk-up is on.
  final bool carWatched;

  const WalkUpHealthView({
    required this.running,
    required this.summary,
    this.trial,
    this.trialLog = const TrialLog(),
    this.settings = const {},
    this.carWatched = false,
  });
}

abstract class WalkUpHealthSource {
  Future<WalkUpHealthView> load();
  Future<bool> startTrial({String? address, String? name});
  Future<void> stopTrial();

  /// Scans while listened to.
  Stream<List<StandInCandidate>> scanCandidates();
  Future<void> fix(PhoneSetting s);
}

Future<void> showWalkUpHealthSheet({required BuildContext context, required WalkUpHealthSource source}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        maxChildSize: 0.94,
        builder: (ctx, scroll) => _HealthBody(source: source, scroll: scroll),
      ),
    );

/// "23 h 58 min", "24 h", "12 min", "41 s".
String formatSpan(Duration d) {
  if (d.inMinutes < 1) return '${d.inSeconds} s';
  final h = d.inHours;
  final m = d.inMinutes % 60;
  if (h == 0) return '$m min';
  return m == 0 ? '$h h' : '$h h $m min';
}

const _dim = TextStyle(fontSize: 13, color: AppColors.textSecondary);

class _HealthBody extends StatefulWidget {
  final WalkUpHealthSource source;
  final ScrollController scroll;
  const _HealthBody({required this.source, required this.scroll});

  @override
  State<_HealthBody> createState() => _HealthBodyState();
}

class _HealthBodyState extends State<_HealthBody> {
  WalkUpHealthView? _view;
  String? _problem;
  bool _working = false;
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _refresh = Timer.periodic(const Duration(seconds: 10), (_) => _load());
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final v = await widget.source.load();
      if (mounted) setState(() => _view = v);
    } catch (_) {
      if (mounted) setState(() => _problem = 'The guard\'s record could not be read.');
    }
  }

  Future<void> _do(Future<void> Function() action) async {
    if (_working) return;
    setState(() {
      _working = true;
      _problem = null;
    });
    try {
      await action();
    } catch (e) {
      _problem = 'That did not work: $e';
    }
    if (!mounted) return;
    setState(() => _working = false);
    await _load();
  }

  Future<void> _start({String? address, String? name}) => _do(() async {
        if (!await widget.source.startTrial(address: address, name: name)) {
          _problem = 'The trial could not start. Allow nearby devices and notifications, then try again.';
        }
      });

  Future<void> _pick() async {
    final picked = await showModalBottomSheet<StandInCandidate>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _StandInPicker(source: widget.source),
    );
    if (picked != null) await _start(address: picked.address, name: picked.name);
  }

  @override
  Widget build(BuildContext context) {
    final v = _view;
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      children: [
        const SheetHeader(
          title: 'Walk-up health',
          subtitle: 'Hands-free unlock only works while the background guard stays alive on this phone.',
        ),
        const SizedBox(height: 14),
        if (_problem != null) ...[
          _card([Text(_problem!, style: const TextStyle(color: AppColors.amber))]),
          const SizedBox(height: 12),
        ],
        if (v != null) ...[
          _status(context, v),
          const SizedBox(height: 12),
          _settings(v),
          const SizedBox(height: 12),
          _trial(context, v),
        ],
      ],
    );
  }

  Widget _card(List<Widget> children) => Container(
        padding: const EdgeInsets.all(14),
        decoration: glassCardDecoration(radius: 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      );

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text(label, style: _dim)),
            const SizedBox(width: 12),
            Flexible(child: Text(value, textAlign: TextAlign.end)),
          ],
        ),
      );

  Widget _status(BuildContext context, WalkUpHealthView v) {
    final s = v.summary;
    final alive = s.lastAliveAt;
    // The record is written once a minute.
    final fresh = alive != null && DateTime.now().difference(alive) < const Duration(minutes: 2);
    final (label, color) = !v.running
        ? ('Not running', AppColors.textSecondary)
        : fresh
            ? ('Running now', AppColors.armed)
            : ('Not answering', AppColors.danger);
    String times(List<DateTime> l) => l.isEmpty
        ? 'none'
        : '${l.length} (${l.reversed.take(3).map((t) => clockTime(context, t.toLocal())).join(', ')})';
    return _card([
      Text(label, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: color)),
      if (s.watched > Duration.zero) ...[
        _row('Last 24 hours', '${formatSpan(s.running)} of ${formatSpan(s.watched)}'),
        _row('Longest gap', s.longestGap == null ? 'none' : formatSpan(s.longestGap!)),
        _row('Restarts', times(s.restarts)),
        _row('Bluetooth off', s.bluetoothOff == Duration.zero ? 'none' : formatSpan(s.bluetoothOff)),
        if (s.failedScans > 0) _row('Scan problems', '${s.failedScans} min'),
        if (s.failedLinkQueries > 0) _row('Connection check problems', '${s.failedLinkQueries} min'),
        if (s.lastSeenCarAt != null)
          _row('Car last seen',
              '${dayLabel(context, s.lastSeenCarAt!.toLocal(), DateTime.now())} ${clockTime(context, s.lastSeenCarAt!.toLocal())}'),
      ] else
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('Nothing recorded in the last 24 hours.', style: _dim),
        ),
    ]);
  }

  Widget _settings(WalkUpHealthView v) => _card([
        const Text('Phone settings', style: TextStyle(fontWeight: FontWeight.w600)),
        for (final e in v.settings.entries)
          Row(
            children: [
              Icon(e.value ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                  size: 18, color: e.value ? AppColors.armed : AppColors.amber),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(switch (e.key) {
                    PhoneSetting.batteryOptimization =>
                      e.value ? 'Battery optimization off' : 'Battery optimization may stop the guard',
                    PhoneSetting.nearbyDevices =>
                      e.value ? 'Nearby devices allowed' : 'Nearby devices not allowed',
                    PhoneSetting.notifications => e.value ? 'Notifications allowed' : 'Notifications not allowed',
                    PhoneSetting.location => e.value
                        ? 'Location is on'
                        : 'Location is off. This Android version finds no cars without it: turn it on in Quick Settings.',
                  }),
                ),
              ),
              if (!e.value && e.key != PhoneSetting.location)
                TextButton(onPressed: () => _do(() => widget.source.fix(e.key)), child: const Text('Fix')),
            ],
          ),
      ]);

  Widget _trial(BuildContext context, WalkUpHealthView v) {
    final trial = v.trial;
    final events = v.trialLog.events.reversed.take(30).toList();
    final now = DateTime.now();
    final standIn = trial?.standInAddress;
    final name = trial?.standInName ?? '';
    final seen = v.trialLog.lastSeenAt?.toLocal();
    return _card([
      Text(trial != null ? 'Trial running' : 'Trial', style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      if (trial != null) ...[
        const Text('Nothing is sent to any car.', style: _dim),
        if (standIn != null) ...[
          _row('Stand-in', name.isEmpty ? standIn : name),
          _row('Last seen', seen == null ? 'not yet' : '${dayLabel(context, seen, now)} ${clockTime(context, seen)}'),
          const SizedBox(height: 6),
          Text(
            standInIsSteady(trial, v.trialLog)
                ? 'Confirmed: it keeps its address.'
                : 'Not confirmed yet. Seen again after 20 minutes means it works.',
            style: _dim,
          ),
        ],
      ] else if (v.carWatched)
        const Text('A car\'s walk-up guard is on, so no trial is needed.', style: _dim)
      else
        const Text(
          'Runs the real guard before the WiCAN is installed. Pick a stand-in to also log when it would have unlocked.',
          style: _dim,
        ),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 4, children: [
        if (trial == null && !v.carWatched)
          FilledButton(onPressed: _working ? null : _start, child: const Text('Start trial')),
        if (!v.carWatched)
          OutlinedButton(
            onPressed: _working ? null : _pick,
            child: Text(standIn == null ? 'Pick a stand-in' : 'Change stand-in'),
          ),
        if (trial != null)
          TextButton(
            onPressed: _working ? null : () => _do(widget.source.stopTrial),
            child: const Text('Stop trial'),
          ),
      ]),
      for (final e in events)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(switch (e.kind) {
                TrialEventKind.armed => 'Away, armed',
                TrialEventKind.wouldUnlock => 'Would have unlocked',
                TrialEventKind.seenNotClose => 'Seen, but not close enough',
              }),
              Text('${dayLabel(context, e.at.toLocal(), now)} ${clockTime(context, e.at.toLocal())}', style: _dim),
            ],
          ),
        ),
    ]);
  }
}

class _StandInPicker extends StatefulWidget {
  final WalkUpHealthSource source;
  const _StandInPicker({required this.source});

  @override
  State<_StandInPicker> createState() => _StandInPickerState();
}

class _StandInPickerState extends State<_StandInPicker> {
  StreamSubscription<List<StandInCandidate>>? _sub;
  List<StandInCandidate> _found = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _sub = widget.source.scanCandidates().listen(
      (l) => setState(() => _found = [...l]..sort((a, b) => b.rssi.compareTo(a.rssi))),
      onError: (Object e) => setState(() => _error = 'Could not scan: $e'),
    );
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.94,
        builder: (ctx, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          children: [
            const SheetHeader(title: 'Pick a stand-in'),
            const SizedBox(height: 10),
            const Text(
              'Pick something that stays put and is always on. For a car: park it, switch it off, wait 10 minutes, '
              'then stand next to it and scan. If it isn\'t listed, it can\'t be used. Avoid phones, watches and '
              'earbuds. Never do this while driving.',
              style: _dim,
            ),
            const SizedBox(height: 10),
            if (_error != null) Text(_error!, style: const TextStyle(color: AppColors.amber)),
            if (_found.isEmpty && _error == null) const Text('Looking for Bluetooth devices...', style: _dim),
            for (final c in _found)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(c.name.isEmpty ? c.address : c.name),
                subtitle: Text(c.name.isEmpty ? '${c.rssi} dBm' : '${c.address} · ${c.rssi} dBm'),
                onTap: () => Navigator.of(context).pop(c),
              ),
          ],
        ),
      );
}
