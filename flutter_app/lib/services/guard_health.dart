// SPDX-License-Identifier: MPL-2.0
//
// Did the Android walk-up guard stay alive? The guard records its own history
// (starts, silences, Bluetooth off, failures) and the app summarises it. Pure
// Dart (test/guard_health_test.dart). It only observes: nothing here may
// influence an unlock.

/// Written by the guard, read by the app.
const String kStoreGuardHealth = 'guard_health_json';

/// Written by the app when it stops the guard on purpose, so the silence that
/// follows is not mistaken for Android killing it.
const String kStoreGuardStoppedAt = 'guard_health_stopped_at';

typedef GuardSpan = ({DateTime from, DateTime to});

const Duration _keepFor = Duration(days: 7);
const int _keepAtMost = 500;

/// The guard ticks every 2 s; a longer silence than this is a gap.
const Duration kGuardGapAfter = Duration(seconds: 30);

/// The log is saved at most once a minute, so a reader may see it that late.
const Duration _saveEvery = Duration(minutes: 1);
const Duration _staleAfter = Duration(seconds: 90);

class GuardHealthLog {
  final DateTime? firstStartAt;
  final List<DateTime> starts;
  final List<GuardSpan> gaps;
  final List<GuardSpan> bluetoothOff;

  /// Switched off on purpose.
  final List<GuardSpan> stops;
  final List<DateTime> scanFailures;
  final List<DateTime> linkQueryFailures;
  final DateTime? lastAliveAt;
  final DateTime? lastSeenCarAt;

  const GuardHealthLog({
    this.firstStartAt,
    this.starts = const [],
    this.gaps = const [],
    this.bluetoothOff = const [],
    this.stops = const [],
    this.scanFailures = const [],
    this.linkQueryFailures = const [],
    this.lastAliveAt,
    this.lastSeenCarAt,
  });

  static DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;

  static List<DateTime> _times(Object? v) => [if (v is List) for (final e in v) ?_time(e)];

  static List<GuardSpan> _spans(Object? v) {
    final out = <GuardSpan>[];
    if (v is! List) return out;
    for (final e in v) {
      if (e is! List || e.length != 2) continue;
      final from = _time(e[0]);
      final to = _time(e[1]);
      if (from != null && to != null && !to.isBefore(from)) out.add((from: from, to: to));
    }
    return out;
  }

  /// Damaged parts are left out; a damaged whole gives an empty log.
  factory GuardHealthLog.fromJson(Object? json) {
    if (json is! Map) return const GuardHealthLog();
    return GuardHealthLog(
      firstStartAt: _time(json['first']),
      starts: _times(json['starts']),
      gaps: _spans(json['gaps']),
      bluetoothOff: _spans(json['btOff']),
      stops: _spans(json['stops']),
      scanFailures: _times(json['scanFail']),
      linkQueryFailures: _times(json['linkFail']),
      lastAliveAt: _time(json['alive']),
      lastSeenCarAt: _time(json['seen']),
    );
  }

  Map<String, dynamic> toJson() {
    String iso(DateTime t) => t.toUtc().toIso8601String();
    List<List<String>> spans(List<GuardSpan> l) => [for (final s in l) [iso(s.from), iso(s.to)]];
    return {
      if (firstStartAt != null) 'first': iso(firstStartAt!),
      'starts': starts.map(iso).toList(),
      'gaps': spans(gaps),
      'btOff': spans(bluetoothOff),
      'stops': spans(stops),
      'scanFail': scanFailures.map(iso).toList(),
      'linkFail': linkQueryFailures.map(iso).toList(),
      if (lastAliveAt != null) 'alive': iso(lastAliveAt!),
      if (lastSeenCarAt != null) 'seen': iso(lastSeenCarAt!),
    };
  }
}

class GuardHealthRecorder {
  final DateTime Function() _clock;

  DateTime? _firstStartAt;
  final List<DateTime> _starts;
  final List<GuardSpan> _gaps;
  final List<GuardSpan> _bluetoothOff;
  final List<GuardSpan> _stops;
  final List<DateTime> _scanFailures;
  final List<DateTime> _linkQueryFailures;
  DateTime? _lastAliveAt;
  DateTime? _lastSeenCarAt;

  bool _wasBluetoothOn = true;
  bool _dirty = false;
  DateTime? _savedAt;

  GuardHealthRecorder({GuardHealthLog log = const GuardHealthLog(), DateTime Function()? clock})
      : _clock = clock ?? DateTime.now,
        _firstStartAt = log.firstStartAt,
        _starts = [...log.starts],
        _gaps = [...log.gaps],
        _bluetoothOff = [...log.bluetoothOff],
        _stops = [...log.stops],
        _scanFailures = [...log.scanFailures],
        _linkQueryFailures = [...log.linkQueryFailures],
        _lastAliveAt = log.lastAliveAt,
        _lastSeenCarAt = log.lastSeenCarAt;

  DateTime get _now => _clock().toUtc();

  GuardHealthLog get log => GuardHealthLog(
        firstStartAt: _firstStartAt,
        starts: [..._starts],
        gaps: [..._gaps],
        bluetoothOff: [..._bluetoothOff],
        stops: [..._stops],
        scanFailures: [..._scanFailures],
        linkQueryFailures: [..._linkQueryFailures],
        lastAliveAt: _lastAliveAt,
        lastSeenCarAt: _lastSeenCarAt,
      );

  bool get needsSave {
    final saved = _savedAt;
    if (_dirty || saved == null) return true;
    // abs(): after a clock change, don't wait for the old time to come back.
    return _now.difference(saved).abs() >= _saveEvery;
  }

  void markSaved() {
    _dirty = false;
    _savedAt = _now;
  }

  /// The guard (re)started. [stoppedAt]: when the app last stopped it on
  /// purpose, if that is why it was not running.
  void onStart({DateTime? stoppedAt}) {
    final now = _now;
    final last = _lastAliveAt;
    if (last != null) {
      final stop = stoppedAt?.toUtc();
      if (stop == null) {
        _addGap(last, now, longerThan: kGuardGapAfter);
      } else {
        _addGap(last, stop, longerThan: _staleAfter);
        final from = stop.isAfter(last) ? stop : last;
        if (!now.isBefore(from)) _stops.add((from: from, to: now));
      }
    }
    _firstStartAt ??= now;
    _starts.add(now);
    _lastAliveAt = now;
    _wasBluetoothOn = true;
    _dirty = true;
    _prune(now);
  }

  void onTick({required bool bluetoothOn}) {
    final now = _now;
    final last = _lastAliveAt;
    if (last != null) _addGap(last, now, longerThan: kGuardGapAfter);
    if (!bluetoothOn) {
      if (_wasBluetoothOn || _bluetoothOff.isEmpty) {
        // Off since some time after the previous tick.
        _bluetoothOff.add((from: last != null && last.isBefore(now) ? last : now, to: now));
      } else {
        final open = _bluetoothOff.removeLast();
        _bluetoothOff.add((from: open.from, to: now.isAfter(open.to) ? now : open.to));
      }
    }
    if (bluetoothOn != _wasBluetoothOn) _dirty = true;
    _wasBluetoothOn = bluetoothOn;
    _lastAliveAt = now;
    _prune(now);
  }

  void onScanFailed() => _addFailure(_scanFailures);
  void onLinkQueryFailed() => _addFailure(_linkQueryFailures);
  void onCarSeen() => _lastSeenCarAt = _now;

  void _addFailure(List<DateTime> to) {
    // One per minute is enough to see it, and keeps days of trouble small.
    final now = _now;
    if (to.isNotEmpty && now.difference(to.last).abs() < const Duration(minutes: 1)) return;
    to.add(now);
    _prune(now);
  }

  void _addGap(DateTime from, DateTime to, {required Duration longerThan}) {
    if (to.difference(from) <= longerThan) return;
    _gaps.add((from: from, to: to));
    _dirty = true;
  }

  void _prune(DateTime now) {
    final oldest = now.subtract(_keepFor);
    for (final times in [_starts, _scanFailures, _linkQueryFailures]) {
      while (times.isNotEmpty && (times.first.isBefore(oldest) || times.length > _keepAtMost)) {
        times.removeAt(0);
      }
    }
    for (final spans in [_gaps, _bluetoothOff, _stops]) {
      while (spans.isNotEmpty && (spans.first.to.isBefore(oldest) || spans.length > _keepAtMost)) {
        spans.removeAt(0);
      }
    }
  }
}

class GuardHealthSummary {
  /// Time the guard was supposed to be running in the window.
  final Duration watched;
  final Duration running;
  final Duration? longestGap;
  final List<DateTime> starts;

  /// Starts nobody asked for: after a reboot, an update or Android killing it.
  final List<DateTime> restarts;
  final Duration bluetoothOff;

  /// Minutes in which at least one scan start / link query failed.
  final int failedScans;
  final int failedLinkQueries;
  final DateTime? lastAliveAt;
  final DateTime? lastSeenCarAt;

  const GuardHealthSummary({
    this.watched = Duration.zero,
    this.running = Duration.zero,
    this.longestGap,
    this.starts = const [],
    this.restarts = const [],
    this.bluetoothOff = Duration.zero,
    this.failedScans = 0,
    this.failedLinkQueries = 0,
    this.lastAliveAt,
    this.lastSeenCarAt,
  });
}

/// [stoppedAt]: set while the guard is switched off on purpose.
GuardHealthSummary summarizeGuardHealth(
  GuardHealthLog log,
  DateTime now, {
  Duration window = const Duration(hours: 24),
  DateTime? stoppedAt,
}) {
  final end = now.toUtc();
  final first = log.firstStartAt;
  final alive = log.lastAliveAt;
  var begin = end.subtract(window);
  if (first == null || !first.isBefore(end)) {
    begin = end; // never started, or the clock went back before the start
  } else if (first.isAfter(begin)) {
    begin = first;
  }

  Duration inWindow(GuardSpan s) {
    final from = s.from.isAfter(begin) ? s.from : begin;
    final to = s.to.isBefore(end) ? s.to : end;
    return to.isAfter(from) ? to.difference(from) : Duration.zero;
  }

  Duration total(Iterable<GuardSpan> spans) =>
      spans.fold(Duration.zero, (sum, s) => sum + inWindow(s));

  final gaps = [...log.gaps];
  final stops = [...log.stops];
  // The log ends at the last save: what happened since?
  if (alive != null && alive.isBefore(end)) {
    if (stoppedAt != null) {
      final stop = stoppedAt.toUtc();
      if (stop.difference(alive) > _staleAfter) gaps.add((from: alive, to: stop));
      stops.add((from: stop.isAfter(alive) ? stop : alive, to: end));
    } else if (end.difference(alive) > _staleAfter) {
      gaps.add((from: alive, to: end));
    }
  }

  Duration atLeastZero(Duration d) => d.isNegative ? Duration.zero : d;
  final watched = atLeastZero(end.difference(begin) - total(stops));
  Duration? longest;
  for (final g in gaps) {
    final d = inWindow(g);
    if (d > Duration.zero && (longest == null || d > longest)) longest = d;
  }
  bool recent(DateTime t) => !t.isBefore(begin) && !t.isAfter(end);
  final starts = log.starts.where(recent).toList();
  return GuardHealthSummary(
    watched: watched,
    running: atLeastZero(watched - total(gaps)),
    longestGap: longest,
    starts: starts,
    restarts: [
      for (final s in starts)
        if (s != first && !log.stops.any((x) => x.to == s)) s,
    ],
    bluetoothOff: total(log.bluetoothOff),
    failedScans: log.scanFailures.where(recent).length,
    failedLinkQueries: log.linkQueryFailures.where(recent).length,
    lastAliveAt: alive,
    lastSeenCarAt: log.lastSeenCarAt,
  );
}
