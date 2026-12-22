// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wican_auto_key/services/guard_health.dart';
import 'package:wican_auto_key/services/guard_trial.dart';
import 'package:wican_auto_key/ui/sheets/walk_up_health_sheet.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

class FakeSource implements WalkUpHealthSource {
  WalkUpHealthView view;
  final calls = <String>[];
  bool startWorks = true;
  final candidates = StreamController<List<StandInCandidate>>.broadcast();
  FakeSource(this.view);

  @override
  Future<WalkUpHealthView> load() async => view;
  @override
  Future<bool> startTrial({String? address, String? name}) async {
    calls.add('start $address $name');
    return startWorks;
  }

  @override
  Future<void> stopTrial() async => calls.add('stop');
  @override
  Stream<List<StandInCandidate>> scanCandidates() => candidates.stream;
  @override
  Future<void> fix(PhoneSetting s) async => calls.add('fix ${s.name}');
}

const allOk = {
  PhoneSetting.batteryOptimization: true,
  PhoneSetting.nearbyDevices: true,
  PhoneSetting.notifications: true,
};

void main() {
  final now = DateTime.now().toUtc();

  WalkUpHealthView view({
    bool running = true,
    GuardHealthSummary? summary,
    TrialConfig? trial,
    TrialLog trialLog = const TrialLog(),
    Map<PhoneSetting, bool> settings = allOk,
    bool carWatched = false,
  }) =>
      WalkUpHealthView(
        running: running,
        summary: summary ??
            GuardHealthSummary(
              watched: const Duration(hours: 24),
              running: const Duration(hours: 23, minutes: 58),
              longestGap: const Duration(seconds: 41),
              starts: [now],
              restarts: [now],
              lastAliveAt: now,
            ),
        trial: trial,
        trialLog: trialLog,
        settings: settings,
        carWatched: carWatched,
      );

  Future<FakeSource> open(WidgetTester t, WalkUpHealthView v,
      {Size size = const Size(390, 844), double textScale = 1}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final source = FakeSource(v);
    await t.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () => showWalkUpHealthSheet(context: c, source: source),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    return source;
  }

  Future<void> scrollTo(WidgetTester t, Finder f) async {
    await t.scrollUntilVisible(f, 120, scrollable: find.byType(Scrollable).last);
    await t.pumpAndSettle();
  }

  testWidgets('a healthy day reads as one', (t) async {
    await open(t, view());
    expect(find.text('Running now'), findsOneWidget);
    expect(find.text('23 h 58 min of 24 h'), findsOneWidget);
    expect(find.text('41 s'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^1 \(')), findsOneWidget);
    expect(find.text('Fix'), findsNothing);
  });

  testWidgets('never started: says so and shows no numbers', (t) async {
    await open(t, view(running: false, summary: const GuardHealthSummary()));
    expect(find.text('Not running'), findsOneWidget);
    expect(find.text('Longest gap'), findsNothing);
  });

  testWidgets('running but silent for minutes is not called healthy', (t) async {
    await open(
      t,
      view(
        summary: GuardHealthSummary(
          watched: const Duration(hours: 1),
          running: const Duration(minutes: 50),
          longestGap: const Duration(minutes: 10),
          lastAliveAt: now.subtract(const Duration(minutes: 10)),
        ),
      ),
    );
    expect(find.text('Running now'), findsNothing);
    expect(find.text('Not answering'), findsOneWidget);
  });

  testWidgets('a phone setting that could stop the guard can be fixed here', (t) async {
    final s = await open(t, view(settings: {...allOk, PhoneSetting.batteryOptimization: false}));
    await scrollTo(t, find.text('Fix'));
    await t.tap(find.text('Fix'));
    await t.pumpAndSettle();
    expect(s.calls, ['fix batteryOptimization']);
  });

  testWidgets('no trial next to a watched car', (t) async {
    await open(t, view(carWatched: true));
    expect(find.text('Start trial', skipOffstage: false), findsNothing);
  });

  testWidgets('a refused start is explained', (t) async {
    final s = await open(t, view(running: false, summary: const GuardHealthSummary()));
    s.startWorks = false;
    await scrollTo(t, find.text('Start trial'));
    await t.tap(find.text('Start trial'));
    await t.pumpAndSettle();
    expect(s.calls, ['start null null']);
    expect(find.textContaining('could not start', skipOffstage: false), findsOneWidget);
  });

  testWidgets('a running trial says nothing is sent, and lists what happened', (t) async {
    final s = await open(
      t,
      view(
        trial: TrialConfig(startedAt: now, standInAddress: 'AA', standInName: 'Honda Pilot', pickedAt: now),
        trialLog: TrialLog(events: [
          TrialEvent(now, TrialEventKind.armed),
          TrialEvent(now, TrialEventKind.wouldUnlock),
          TrialEvent(now, TrialEventKind.seenNotClose),
        ], lastSeenAt: now),
      ),
    );
    await scrollTo(t, find.textContaining('Nothing is sent to any car'));
    expect(find.textContaining('Honda Pilot', skipOffstage: false), findsOneWidget);
    expect(find.text('Not confirmed yet. Seen again after 20 minutes means it works.', skipOffstage: false),
        findsOneWidget);
    await scrollTo(t, find.text('Stop trial'));
    await t.tap(find.text('Stop trial'));
    await t.pumpAndSettle();
    expect(s.calls, ['stop']);
    for (final text in ['Away, armed', 'Would have unlocked', 'Seen, but not close enough']) {
      await scrollTo(t, find.text(text));
      expect(find.text(text), findsOneWidget);
    }
  });

  testWidgets('picker: strongest first, address when there is no name, picking starts the trial', (t) async {
    final s = await open(t, view(running: false, summary: const GuardHealthSummary()));
    await scrollTo(t, find.text('Pick a stand-in'));
    await t.tap(find.text('Pick a stand-in'));
    await t.pumpAndSettle();
    expect(find.textContaining('Never do this while driving'), findsOneWidget);
    s.candidates.add([
      (address: '11:11:11:11:11:11', name: 'Lamp', rssi: -80),
      (address: '22:22:22:22:22:22', name: '', rssi: -45),
    ]);
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('22:22:22:22:22:22')).dy, lessThan(t.getTopLeft(find.text('Lamp')).dy));
    await t.tap(find.text('22:22:22:22:22:22'));
    await t.pumpAndSettle();
    expect(s.calls, ['start 22:22:22:22:22:22 ']);
    expect(s.candidates.hasListener, isFalse, reason: 'the scan must stop with the picker');
  });

  testWidgets('fits a small phone with large text', (t) async {
    await open(
      t,
      view(
        settings: {...allOk, PhoneSetting.notifications: false},
        trial: TrialConfig(startedAt: now, standInAddress: 'AA:BB:CC:DD:EE:FF', pickedAt: now),
        trialLog: TrialLog(events: [TrialEvent(now, TrialEventKind.seenNotClose)]),
      ),
      size: const Size(360, 640),
      textScale: 1.5,
    );
    await scrollTo(t, find.text('Seen, but not close enough'));
    expect(t.takeException(), isNull);
  });
}
