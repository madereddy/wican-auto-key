// SPDX-License-Identifier: MPL-2.0
//
// Opens every screen and sheet of the real dashboard, phone and tablet sized,
// unpaired and paired, and fails on any error while doing so (this is how the
// Sensors screen's crash with no live data was found).
//
// Screenshots: pass a folder and every screen is also saved as a PNG, drawn
// with the Roboto and Material Icons fonts that ship with the Flutter SDK:
//
//   flutter test test/app_screens_test.dart --dart-define=SCREENSHOT_DIR=/tmp/shots
//
// Without SCREENSHOT_DIR nothing is written (CI just checks the screens open).
// The PNGs are for looking at, not golden files: text rendering differs
// between machines, so nothing is compared.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wican_auto_key/models/vehicle_profile.dart';
import 'package:wican_auto_key/services/activity_log.dart';
import 'package:wican_auto_key/services/battery_drain_tracker.dart';
import 'package:wican_auto_key/services/guard_health.dart';
import 'package:wican_auto_key/services/guard_trial.dart';
import 'package:wican_auto_key/services/script_run_result.dart';
import 'package:wican_auto_key/services/storage_service.dart';
import 'package:wican_auto_key/services/trouble_codes.dart';
import 'package:wican_auto_key/ui/screens/vehicle_dashboard_screen.dart';
import 'package:wican_auto_key/ui/sheets/walk_up_health_sheet.dart';
import 'package:wican_auto_key/ui/theme/app_theme.dart';

const String _shotDir = String.fromEnvironment('SCREENSHOT_DIR');
const _rootKey = ValueKey('screens_root');

Future<void> _loadSdkFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return;
  final dir = '$root/bin/cache/artifacts/material_fonts';
  Future<ByteData> font(String file) async => ByteData.sublistView(File('$dir/$file').readAsBytesSync());
  if (!File('$dir/Roboto-Regular.ttf').existsSync()) return;
  final roboto = FontLoader('Roboto');
  for (final w in ['Regular', 'Medium', 'Bold']) {
    roboto.addFont(font('Roboto-$w.ttf'));
  }
  await roboto.load();
  // Scripts and logs ask for 'monospace'; any real face beats the test boxes.
  await (FontLoader('monospace')..addFont(font('RobotoCondensed-Regular.ttf'))).load();
  await (FontLoader('MaterialIcons')..addFont(font('MaterialIcons-Regular.otf'))).load();
}

/// Plugins the dashboard touches that have no implementation in tests.
void _mockPlugins() {
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.app_links/messages'), (_) async => null);
  messenger.setMockStreamHandler(
      const EventChannel('com.llfbandit.app_links/events'), MockStreamHandler.inline(onListen: (_, _) {}));
}

Future<void> _seed({required bool paired}) async {
  // A fresh store per test: the cached instance would keep the last test's cars.
  SharedPreferences.resetStatic();
  SharedPreferences.setMockInitialValues({});
  // rootBundle caches asset futures made in the last test's fake-async zone,
  // which never complete in this one (the pack manifests would stay unloaded).
  rootBundle.clear();
  if (!paired) return;
  final storage = StorageService();
  final cars = VehicleProfile.defaults();
  cars[0] = cars[0].copyWith(
    bleDeviceId: 'AA:BB:CC:DD:EE:FF',
    bleDeviceName: 'WiC_TEST',
    securityHardened: true,
    nickname: 'Daily Driver',
  );
  await storage.saveVehicles(cars);
  // Three days parked, slowly draining: fills the 12V card and battery sheet.
  final now = DateTime.now();
  var log = const BatteryLog();
  for (var h = 72; h >= 1; h -= 6) {
    log = log.add(
        VoltageSample(now.subtract(Duration(hours: h)), 12.62 - (72 - h) * 0.0025, VoltageSource.walkUp),
        now: now);
  }
  await storage.saveBatteryLog(cars[0].id, log);
  // An evening walk-up that worked, and one that was refused.
  var activity = const ActivityLog();
  for (final e in [
    ActivityEntry(at: now.subtract(const Duration(days: 1, hours: 2)), kind: ActivityKind.info, title: 'Walk-up ready', detail: 'You have been away long enough. It will unlock when you are at the door.'),
    activityNotSent(script: 'veh_unlock_safe', why: 'The engine was running (14.1 V).', origin: ActivityOrigin.walkUp, at: now.subtract(const Duration(days: 1)))!,
    activityForRun(script: 'veh_unlock_safe', run: const ScriptRunResult(ScriptRunKind.done, statusCode: 200), origin: ActivityOrigin.walkUp, at: now.subtract(const Duration(minutes: 9)))!,
    activityForRun(script: 'veh_lock', run: const ScriptRunResult(ScriptRunKind.done, statusCode: 200), origin: ActivityOrigin.button, at: now.subtract(const Duration(minutes: 8)))!,
  ]) {
    activity = activity.add(e, now: now);
  }
  await storage.saveActivity(cars[0].id, activity);
  await storage.saveHealthScans(
    cars[0].id,
    const HealthScanLog()
        .add(HealthScan(
            at: now.subtract(const Duration(days: 9)),
            stored: const ModeRead(CodeRead.ok, ['P0456']),
            pending: const ModeRead(CodeRead.ok)))
        .add(HealthScan(
            at: now.subtract(const Duration(hours: 3)),
            stored: const ModeRead(CodeRead.ok, ['P0420']),
            pending: const ModeRead(CodeRead.ok, ['P0302']))),
  );
}

class _Screens {
  final WidgetTester t;
  final String prefix;
  final shots = <String>[];
  _Screens(this.t, this.prefix);

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump(const Duration(milliseconds: 400));
    }
  }

  Future<void> shot(String name) async {
    shots.add(name);
    if (_shotDir.isEmpty) return;
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_rootKey));
    await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: t.view.devicePixelRatio);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(_shotDir).createSync(recursive: true);
      File('$_shotDir/$prefix$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> back() async {
    await t.state<NavigatorState>(find.byType(Navigator).first).maybePop();
    await settle();
  }

  Future<void> scrollHomeToTop() async {
    final list = find.byType(ListView);
    if (list.evaluate().isNotEmpty) {
      await t.drag(list.first, const Offset(0, 3000));
      await settle();
    }
  }

  /// Taps [finder] on the home screen, saves [name], then goes back.
  Future<void> open(Finder finder, String name, {bool popBack = true}) async {
    // The home list builds its rows as they scroll into view.
    for (var i = 0; i < 12 && finder.evaluate().isEmpty; i++) {
      await t.drag(find.byType(ListView).first, const Offset(0, -250));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(finder, findsWidgets, reason: 'nothing to tap for $name');
    await t.ensureVisible(finder.first);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(finder.first, warnIfMissed: false);
    await settle();
    await shot(name);
    if (popBack) await back();
    await scrollHomeToTop();
  }
}

Future<_Screens> _pumpDashboard(WidgetTester t, {required bool paired, required Size size, double textScale = 1}) async {
  _mockPlugins();
  t.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.runAsync(() => _seed(paired: paired));
  t.view.physicalSize = size * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  final theme = buildAppTheme();
  await t.pumpWidget(RepaintBoundary(
    key: _rootKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme.copyWith(textTheme: theme.textTheme.apply(fontFamily: 'Roboto')),
      home: const VehicleDashboardScreen(),
    ),
  ));
  final s = _Screens(t, '${paired ? 'paired' : 'unpaired'}_${size.width.round()}_${textScale == 1 ? '' : 'big_'}');
  await s.settle();
  return s;
}

/// The menu row is Android only; the sheet itself opens anywhere.
class _HealthSource implements WalkUpHealthSource {
  @override
  Future<WalkUpHealthView> load() async {
    final now = DateTime.now().toUtc();
    return WalkUpHealthView(
      running: true,
      summary: GuardHealthSummary(
        watched: const Duration(hours: 24),
        running: const Duration(hours: 23, minutes: 58),
        longestGap: const Duration(seconds: 41),
        restarts: [now.subtract(const Duration(hours: 11))],
        lastAliveAt: now,
      ),
      trial: TrialConfig(
          startedAt: now, standInAddress: 'AA:BB:CC:DD:EE:FF', standInName: 'Honda Pilot', pickedAt: now),
      trialLog: TrialLog(events: [
        TrialEvent(now.subtract(const Duration(hours: 9)), TrialEventKind.armed),
        TrialEvent(now.subtract(const Duration(hours: 1)), TrialEventKind.wouldUnlock),
      ], lastSeenAt: now.subtract(const Duration(hours: 1))),
      settings: const {
        PhoneSetting.batteryOptimization: false,
        PhoneSetting.nearbyDevices: true,
        PhoneSetting.notifications: true,
      },
    );
  }

  @override
  Future<bool> startTrial({String? address, String? name}) async => true;
  @override
  Future<void> stopTrial() async {}
  @override
  Stream<List<StandInCandidate>> scanCandidates() => Stream.value(
      [(address: 'AA:BB:CC:DD:EE:FF', name: 'Honda Pilot', rssi: -52), (address: '11:22:33:44:55:66', name: '', rssi: -80)]);
  @override
  Future<void> fix(PhoneSetting s) async {}
}

void main() {
  setUpAll(_loadSdkFonts);

  for (final (size, scale) in [(const Size(390, 844), 1.0), (const Size(360, 640), 1.5)]) {
    testWidgets('walk-up health opens cleanly at ${size.width.round()} x$scale', (t) async {
      final s = await _pumpDashboard(t, paired: false, size: size, textScale: scale);
      unawaited(showWalkUpHealthSheet(
          context: t.element(find.byType(VehicleDashboardScreen)), source: _HealthSource()));
      await s.settle();
      expect(find.text('Running now'), findsOneWidget);
      await s.shot('walkup_health');
      await t.scrollUntilVisible(find.text('Change stand-in'), 200, scrollable: find.byType(Scrollable).last);
      await t.tap(find.text('Change stand-in'));
      await s.settle();
      expect(find.text('Honda Pilot'), findsWidgets);
      await s.shot('walkup_health_picker');
    });
  }

  testWidgets('phone, unpaired: home and every menu sheet open cleanly', (t) async {
    final s = await _pumpDashboard(t, paired: false, size: const Size(390, 844));
    await s.shot('home');
    expect(find.text('2015 Toyota Corolla'), findsWidgets);
    await s.open(find.text('Controls'), 'controls');
    await s.open(find.text('Walk-Up Unlock'), 'walkup');
    await s.open(find.text('Settings'), 'settings');
    await s.open(find.text('Customize'), 'quick_controls');
    await s.open(find.byTooltip('BLE Frame Diagnostics'), 'diagnostics');
    await s.open(find.text('Sensors'), 'sensors');
    await s.open(find.text('Drive Cockpit'), 'drive');
    await s.open(find.text('Activity'), 'activity_empty');
    await s.open(find.text('Check Engine'), 'check_engine_empty');
    await s.open(find.text('Is my WiCAN ready?'), 'ready_check');
    await s.open(find.text('Install Scripts'), 'install_scripts');
    await s.open(find.text('Practice Mode'), 'practice');
    await s.open(find.byTooltip('View in 3D'), 'showroom');
    await s.open(find.text('Backup & Restore'), 'backup');
    expect(s.shots, hasLength(15));
  });

  testWidgets('phone, paired with history: status cards, switcher, wizard', (t) async {
    final s = await _pumpDashboard(t, paired: true, size: const Size(390, 844));
    await s.shot('home');
    expect(find.text('Daily Driver'), findsWidgets);
    expect(find.text('12.5 V'), findsOneWidget, reason: 'last logged 12 V reading');
    await s.open(find.text('Controls'), 'controls');
    await s.open(find.text('12V BATTERY'), 'battery');
    await s.open(find.text('Daily Driver'), 'switcher');
    await s.open(find.text('Bring-Up Checklist'), 'bringup');
    await s.open(find.text('Activity'), 'activity');
    await s.open(find.text('Check Engine'), 'check_engine');
    await s.open(find.text('Is my WiCAN ready?'), 'ready_check');
    await s.open(find.text('Install Scripts'), 'install_scripts');
    await s.open(find.text('Walk-Up Unlock'), 'walkup');
  });

  // A small phone with Android's font size turned up: nothing may overflow.
  testWidgets('small phone, large text, unpaired', (t) async {
    final s = await _pumpDashboard(t, paired: false, size: const Size(360, 640), textScale: 1.5);
    await s.shot('home');
    await s.open(find.text('Controls'), 'controls');
    await s.open(find.text('Walk-Up Unlock'), 'walkup');
    await s.open(find.text('Settings'), 'settings');
    await s.open(find.text('Customize'), 'quick_controls');
    await s.open(find.byTooltip('BLE Frame Diagnostics'), 'diagnostics');
    await s.open(find.text('Sensors'), 'sensors');
    await s.open(find.text('Drive Cockpit'), 'drive');
    await s.open(find.text('Practice Mode'), 'practice');
    await s.open(find.text('Backup & Restore'), 'backup');
    await s.open(find.byTooltip('View in 3D'), 'showroom', popBack: false);
    for (final id in ['doors', 'hood', 'trunk']) {
      await t.tap(find.byKey(ValueKey('open_$id')));
    }
    await s.settle();
    await s.shot('showroom_open');
    await s.back();
    // The page dots switch cars too: the middle of the stage turns the car.
    await t.tap(find.byKey(const ValueKey('vehicle_dot_1')));
    await s.settle();
    await s.scrollHomeToTop();
    await s.shot('home_second_car');
    expect(find.text(VehicleProfile.defaults()[1].displayName), findsWidgets);
  });

  testWidgets('small phone, large text, paired', (t) async {
    final s = await _pumpDashboard(t, paired: true, size: const Size(360, 640), textScale: 1.5);
    await s.shot('home');
    await s.open(find.text('12V BATTERY'), 'battery');
    await s.open(find.text('Daily Driver'), 'switcher');
    await s.open(find.text('Bring-Up Checklist'), 'bringup');
    await s.open(find.text('Activity'), 'activity');
    await s.open(find.text('Check Engine'), 'check_engine');
    await s.open(find.text('Is my WiCAN ready?'), 'ready_check');
  });

  testWidgets('tablet, landscape split layout', (t) async {
    final s = await _pumpDashboard(t, paired: false, size: const Size(1180, 820));
    await s.shot('home');
    expect(find.byType(VerticalDivider), findsOneWidget);
  });
}
