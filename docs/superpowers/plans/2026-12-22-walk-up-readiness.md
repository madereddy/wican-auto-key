# Walk-up readiness Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the Android hands-free unlock trustworthy before the WiCAN arrives, and prove on the owner's phone that the background guard stays alive.

**Architecture:** The safety decisions stay in pure Dart classes with an injected clock. Small new classes track held links, guard health and the trial; the foreground-service handler wires them to plugins. Later the handler's remaining logic moves into `WalkUpGuard`, so whole days can be simulated.

**Tech Stack:** Flutter/Dart, `flutter_blue_plus` 1.36.8, `flutter_foreground_task` 11.x, `shared_preferences`, `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-12-22-walk-up-readiness-design.md`

## Global Constraints

- Android only. No Swift changes, no Berry script changes, no threshold changes.
- `flutter_blue_plus` stays at 1.36.8. No new dependencies.
- One long-running scan, restarted at most once per 8 s.
- No safety rule in AGENTS.md gets weaker. Existing test expectations stay the same.
- The trial can never connect to a device or run a script.
- Existing saved data must still load; new stored fields get safe defaults.
- Times are stored in UTC ISO 8601.
- User-facing text says "sent" or "would have unlocked", never that a car did unlock.
- Run commands from `flutter_app/`. Paths below are relative to it unless they start with `../`.
- Every commit message ends with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.

## Review Focus

1. The stand-in is a car the owner drives: an hour inside it, then parking, logs no unlock until a real return (Task 4).
2. The phone's clock jumps back or forward: away time never grows by more than 10 s per sample, and health never shows negative time (Tasks 1, 3).
3. Bluetooth permission is revoked while the guard runs: it survives, sends nothing, and the health record shows it (Tasks 2, 3).
4. A real car's walk-up is enabled during a trial: the trial ends and the Unlock and Panic buttons return (Task 4).
5. Stored health or trial data is damaged: the guard still starts and watches the cars (Tasks 3, 4).

## File Structure

| File | Responsibility |
|---|---|
| `lib/services/proximity_engine.dart` (modify) | Observed away time |
| `lib/services/held_link_tracker.dart` (create) | Decide whether sampling pauses and which cars the phone is at |
| `lib/services/multi_vehicle_proximity_router.dart` (modify) | Match connected devices to cars; return a car to cooldown |
| `lib/services/guard_health.dart` (create) | Seven-day health log and its summary |
| `lib/services/guard_trial.dart` (create) | Trial config, walk-up engine against a stand-in, trial log |
| `lib/ui/sheets/walk_up_health_sheet.dart` (create) | Health screen, trial controls, stand-in picker |
| `lib/services/walk_up_guard.dart` (create) | The guard's logic behind interfaces |
| `lib/services/proximity_foreground_service.dart` (modify) | Plugin wiring only, once Task 7 is done |
| `lib/services/telemetry_service.dart`, `lib/protocol/wican_ble_http.dart` (modify) | Pause and abort sensor reads |
| `lib/services/vehicle_command_runner.dart` (modify) | Fix the car for the whole command |
| `lib/services/storage_service.dart` (modify) | Keep good cars, preserve damaged data |

---

### Task 1: Only observed time counts as away

**Files:**
- Modify: `lib/services/proximity_engine.dart`
- Test: `test/proximity_engine_test.dart`

**Interfaces:**
- Produces: `static const Duration ProximityEngine.maxAwayStep = Duration(seconds: 10)` and `Duration get ProximityEngine.observedAway`. `onScanSample({required int? rssi})` is unchanged.

- [ ] **Step 1: Write the failing tests**

```dart
test('a long gap between samples adds at most 10 s of away time', () {
  var now = DateTime(2026, 12, 22, 22);
  final e = ProximityEngine(config: const ProximityConfig(enabled: true), clock: () => now);
  e.onScanSample(rssi: null);
  now = now.add(const Duration(hours: 2)); // Bluetooth off, or sampling paused
  expect(e.onScanSample(rssi: null).state, ProximityState.cooldownWaitingAway);
});

test('90 s of missed 2 s samples still arms', () {
  var now = DateTime(2026, 12, 22, 22);
  final e = ProximityEngine(config: const ProximityConfig(enabled: true), clock: () => now);
  for (var s = 0; s <= 88; s += 2) {
    expect(e.onScanSample(rssi: null).state, ProximityState.cooldownWaitingAway);
    now = now.add(const Duration(seconds: 2));
  }
  expect(e.onScanSample(rssi: null).state, ProximityState.armedAway);
});

test('a clock that jumps back adds nothing, and a jump forward at most 10 s', () {
  var now = DateTime(2026, 12, 22, 22);
  final e = ProximityEngine(config: const ProximityConfig(enabled: true), clock: () => now);
  e.onScanSample(rssi: null);
  now = now.subtract(const Duration(hours: 1));
  e.onScanSample(rssi: null);
  expect(e.observedAway, Duration.zero);
  now = now.add(const Duration(hours: 1));
  e.onScanSample(rssi: null);
  expect(e.observedAway, const Duration(seconds: 10));
});
```

- [ ] **Step 2: Run them.** `flutter test test/proximity_engine_test.dart`. Expected: does not compile, `observedAway` undefined.
- [ ] **Step 3: Implement.** Replace `_awaySince` with `Duration _away` and `DateTime? _lastAwaySample`. Each away sample adds `clamp(now - _lastAwaySample, 0, maxAwayStep)`; the first adds zero. Every place that set `_awaySince = null` resets both. The status text keeps its wording.
- [ ] **Step 4: Update the existing cooldown test** that jumps 60 s and 35 s so it feeds `null` every 2 s over the same times. Keep both `expect` lines.
- [ ] **Step 5: Run** `flutter test test/proximity_engine_test.dart test/multi_vehicle_proximity_router_test.dart test/practice_session_test.dart test/walk_up_explainer_test.dart`. Expected: all pass.
- [ ] **Step 6: Commit** `Count only observed time as time away from the car`.

---

### Task 2: The guard sees links it did not open

**Files:**
- Create: `lib/services/held_link_tracker.dart`
- Modify: `lib/services/multi_vehicle_proximity_router.dart`, `lib/services/proximity_foreground_service.dart` (`_tick`)
- Test: `test/held_link_test.dart`

**Interfaces:**
- Produces:
  - `typedef ConnectedDevice = ({String address, String? name});`
  - `class HeldLinkTracker { HeldLinkTracker({DateTime Function()? clock}); static const Duration atCarAfter = Duration(seconds: 30); HeldLinkState update({required Set<String>? connectedIds, required bool ownLinkOpen}); }`
  - `typedef HeldLinkState = ({bool linkOpen, Set<String> atCar, bool queryFailed});`
  - `Set<String> MultiVehicleProximityRouter.connectedVehicleIds(Iterable<ConnectedDevice> devices)`
  - `void MultiVehicleProximityRouter.markAtCar(String vehicleId)`

Rules: `connectedIds == null` means the query failed: `linkOpen: true`, `queryFailed: true`, `atCar` empty. While `ownLinkOpen` is true, `linkOpen` is true and hold timers restart, so the guard's own scripts never count as a held link. A car connected for 30 s or more appears in `atCar` on every tick until it disconnects. A failed query keeps running hold timers.

- [ ] **Step 1: Write the failing tests** in `test/held_link_test.dart`. Use one car (`AA:BB`, `WiC_x`, default thresholds), a 2 s step and the tracker's state passed to `router.tick`:

```dart
test('app holds the link while the owner sits in the car: no unlock when it closes', () {
  stepMany(10, rssi: -50);
  stepMany(1800, connected: true);          // an hour in Drive
  final actions = stepMany(30, rssi: -50);  // link closed, still seated
  expect(actions, isEmpty);
  expect(router.stateOf(car.id), ProximityState.cooldownWaitingAway);
});

test('armed, then the app holds the link for 30 s: back to cooldown', () {
  stepMany(50);                             // away, armed
  expect(router.stateOf(car.id), ProximityState.armedAway);
  stepMany(16, connected: true);
  expect(router.stateOf(car.id), ProximityState.cooldownWaitingAway);
});

test('a quick command on the way to the car keeps the walk-up', () {
  stepMany(50);
  stepMany(5, connected: true);             // 10 s
  expect(stepMany(6, rssi: -50).map((a) => a.kind), [RouterActionKind.unlock]);
});

test('a failed query drops the tick and changes nothing', () {
  stepMany(50, queryFails: true);
  expect(router.stateOf(car.id), ProximityState.cooldownWaitingAway);
});
```

Also test: matching by address ignores case; matching by `WiC_` name works when the address differs; an unrelated device (`Galaxy Watch`) matches nothing; with two cars, a held link to A sends only A to cooldown while B stays armed; `ownLinkOpen` for 60 s puts nothing in `atCar`.

- [ ] **Step 2: Run** `flutter test test/held_link_test.dart`. Expected: does not compile, `HeldLinkTracker` undefined.
- [ ] **Step 3: Implement** the tracker and both router methods. `markAtCar` calls the engine's existing `markUnlockedNow()` and leaves the relock watcher alone.
- [ ] **Step 4: Wire `_tick`.** Before `_router.tick`, call `FlutterBluePlus.systemDevices([WicanBleUuids.service])` in a try/catch (a throw gives `null`), map to `ConnectedDevice` using `remoteId.str` and `platformName`, update the tracker, call `markAtCar` for each id, then pass `linkOpen: state.linkOpen`. `ownLinkOpen` is today's `linkOpen` expression.
- [ ] **Step 5: Run** `flutter test test/held_link_test.dart test/multi_vehicle_proximity_router_test.dart` and `flutter analyze`. Expected: pass, no issues.
- [ ] **Step 6: Commit** `Stop the walk-up guard arming while the app holds the link`.

---

### Task 3: Guard health record

**Files:**
- Create: `lib/services/guard_health.dart`
- Modify: `lib/services/proximity_foreground_service.dart`
- Test: `test/guard_health_test.dart`

**Interfaces:**
- Produces:
  - `const String kStoreGuardHealth = 'guard_health_json'`, `const String kStoreGuardStoppedAt = 'guard_health_stopped_at'`
  - `class GuardHealthLog { const GuardHealthLog(); factory GuardHealthLog.fromJson(Object? json); Map<String, dynamic> toJson(); }` with event lists for starts, gaps, Bluetooth-off spans, deliberate stops, failed scans, failed link queries, plus `lastAliveAt` and `lastSeenCarAt`
  - `class GuardHealthRecorder { GuardHealthRecorder({GuardHealthLog log, DateTime Function()? clock}); GuardHealthLog get log; bool get needsSave; void markSaved(); void onStart({DateTime? stoppedAt}); void onTick({required bool bluetoothOn}); void onScanFailed(); void onLinkQueryFailed(); void onCarSeen(); }`
  - `class GuardHealthSummary { Duration watched; Duration running; Duration? longestGap; List<DateTime> starts; Duration bluetoothOff; int failedScans; int failedLinkQueries; DateTime? lastAliveAt; DateTime? lastSeenCarAt; }`
  - `GuardHealthSummary summarizeGuardHealth(GuardHealthLog log, DateTime now, {Duration window = const Duration(hours: 24)})`

Rules: a gap is more than 30 s between ticks, or between `lastAliveAt` and a start. Time between a deliberate stop and the next start is not a gap and not in `watched`. `watched` begins at the first start if that is later than the window's start. Ticks with Bluetooth off count as running. Entries older than 7 days are dropped, and each list keeps its newest 500. `needsSave` is true after a start, a Bluetooth change, a gap, or 60 s since the last save. Negative durations count as zero.

- [ ] **Step 1: Write the failing tests**, one per rule, each with exact values. Include:

```dart
test('a killed guard shows as a gap and a restart', () {
  r.onStart();
  tickFor(const Duration(hours: 1));
  final saved = GuardHealthLog.fromJson(jsonDecode(jsonEncode(r.log.toJson())));
  now = now.add(const Duration(minutes: 12));
  final r2 = GuardHealthRecorder(log: saved, clock: () => now)..onStart();
  final s = summarizeGuardHealth(r2.log, now);
  expect(s.longestGap, const Duration(minutes: 12));
  expect(s.running, const Duration(hours: 1));
  expect(s.starts, hasLength(2));
});
```

Also: a deliberate stop for 5 h gives `longestGap` null; `fromJson('junk')`, `fromJson(null)` and `fromJson({'gaps': 3})` give an empty log; the clock jumping back an hour gives no negative value; 10 min with Bluetooth off gives `bluetoothOff` of 10 min and no gap; ten ticks inside a minute set `needsSave` once.

- [ ] **Step 2: Run** `flutter test test/guard_health_test.dart`. Expected: does not compile.
- [ ] **Step 3: Implement** the file. No Flutter or plugin imports.
- [ ] **Step 4: Wire the handler.** Load in `onStart`; call `onTick` first in every `_tick`, before the Bluetooth check; call `onCarSeen` when an update has a non-null RSSI; report scan and link-query failures; save when `needsSave`. All storage calls are caught, so health can never stop the guard. `ProximityServiceController.stop()` writes `kStoreGuardStoppedAt` when it stops a running service; `onStart` passes it on and clears it.
- [ ] **Step 5: Permission revoked.** `adapterState`, `systemDevices` or `startScan` may throw. Confirm each path reaches the recorder and leaves `_tickBusy` false. Task 7 tests this end to end.
- [ ] **Step 6: Run** the new test, `test/app_update_test.dart` and `flutter analyze`. Expected: pass.
- [ ] **Step 7: Commit** `Record whether the walk-up guard stays alive`.

---

### Task 4: Trial without a WiCAN

**Files:**
- Create: `lib/services/guard_trial.dart`
- Modify: `lib/services/proximity_foreground_service.dart`
- Test: `test/guard_trial_test.dart`

**Interfaces:**
- Consumes: `ProximityEngine` (Task 1).
- Produces:
  - `const String kStoreGuardTrial = 'guard_trial_json'`, `const String kStoreGuardTrialLog = 'guard_trial_log_json'`
  - `class TrialConfig { final DateTime startedAt; final String? standInAddress; final String? standInName; final DateTime? pickedAt; Map<String, dynamic> toJson(); static TrialConfig? tryParse(String? raw); }`
  - `enum TrialEventKind { armed, wouldUnlock, seenNotClose }`
  - `class TrialEvent { final DateTime at; final TrialEventKind kind; }`
  - `class TrialLog { List<TrialEvent> events; DateTime? lastSeenAt; toJson(); factory TrialLog.fromJson(Object?); }`, newest 200 events
  - `class GuardTrial { GuardTrial({required TrialConfig config, TrialLog? log, DateTime Function()? clock}); void onAdvert(String address, int rssi, DateTime at); TrialEvent? tick({required bool samplingPaused}); TrialLog get log; bool get armedOrApproaching; }`
  - `bool standInIsSteady(TrialConfig c, TrialLog l)`: `lastSeenAt` is at least 20 min after `pickedAt`
  - `static Future<bool> ProximityServiceController.startTrial(TrialConfig c)`, `stopTrial()`, `loadTrial()` returning `({TrialConfig? config, TrialLog log})`
  - `bool trialMayRun({required bool anyCarWatched, required TrialConfig? config})`

Rules: the engine uses `const ProximityConfig(enabled: true)`, the same defaults as a car. `seenNotClose` is logged once per return, when an armed stand-in was in range and then either goes unseen for 60 s or stays in range for 10 min with no trigger.

- [ ] **Step 1: Write the failing tests:**
  - away 2 min, then -50 dBm: exactly one `wouldUnlock`
  - **driving the stand-in:** -50 dBm for an hour, parked with the owner still inside for 5 min, then unseen for 2 min: no `wouldUnlock`; the later return logs exactly one
  - passing at -75 dBm, then unseen for 60 s: one `seenNotClose`
  - no stand-in: ticks for an hour log nothing and do not throw
  - adverts from another address are ignored
  - steady is false at 19 min and true at 20 min
  - `TrialConfig.tryParse` returns null for `null`, `''`, `'{bad'` and `'[]'`
  - `trialMayRun` is false when a car is watched
  - sealed off, in the style of the practice-mode test: the source of `guard_trial.dart` contains none of `wican_ble_http`, `flutter_blue_plus`, `runBerryScript`, `WicanLink`, `connect(`
  - `AppBackup` and `VehicleShareCodec` sources mention neither trial key
- [ ] **Step 2: Run** `flutter test test/guard_trial_test.dart`. Expected: does not compile.
- [ ] **Step 3: Implement** `guard_trial.dart`.
- [ ] **Step 4: Wire the service:**
  - The handler builds a `GuardTrial` only when `trialMayRun`. With the router empty and a trial running, `_tick` still scans: `withRemoteIds: [standInAddress]` with a stand-in, else the FFF0 filter. The 8 s and 10 min scan rules apply unchanged.
  - Notification title `Trial running`, text `Nothing is sent to any car.`, and an empty button list. Check the plugin's `updateService` and `startService` source to confirm that an empty list removes old buttons.
  - Buttons and tiles during a trial return before the phone-lock check and send nothing.
  - `stop()` keeps the service running when a trial is stored: it removes the stored cars and sends an empty `config_update`.
  - `syncVehicles` with an eligible car removes `kStoreGuardTrial`, and the handler drops its trial on that `config_update`, publishes the normal buttons and restarts the scan with the FFF0 filter.
  - The handler reloads a stored trial in `onStart`, so it survives a reboot.
- [ ] **Step 5: Run** the new test plus `test/quick_tiles_test.dart`, `test/guard_skip_placeholder_test.dart`, `test/proximity_coordinator_test.dart` and `flutter analyze`. Expected: pass.
- [ ] **Step 6: Commit** `Add a walk-up trial that never sends anything`.

---

### Task 5: Walk-up health screen

**Files:**
- Create: `lib/ui/sheets/walk_up_health_sheet.dart`
- Modify: `lib/ui/screens/vehicle_dashboard_screen.dart` (Setup menu group)
- Test: `test/walk_up_health_sheet_test.dart`, `test/app_screens_test.dart`

**Interfaces:**
- Consumes: Task 3's summary, Task 4's controller methods and `standInIsSteady`.
- Produces:
  - `abstract class WalkUpHealthSource { Future<WalkUpHealthView> load(); Future<bool> startTrial({String? address, String? name}); Future<void> stopTrial(); Stream<List<StandInCandidate>> scanCandidates(); Future<void> fix(PhoneSetting s); }`
  - `class WalkUpHealthView { bool running; GuardHealthSummary summary; TrialConfig? trial; TrialLog trialLog; Map<PhoneSetting, bool> settings; bool carWatched; }`
  - `enum PhoneSetting { batteryOptimization, nearbyDevices, notifications }`
  - `typedef StandInCandidate = ({String address, String name, int rssi});`
  - `Future<void> showWalkUpHealthSheet({required BuildContext context, required WalkUpHealthSource source})`

- [ ] **Step 1: Write the failing widget tests** with a fake source:
  - running for 24 h, longest gap 41 s, one restart: shows `Running now`, `41 s` and `1`
  - guard stopped, no history: shows `Not running` and no numbers
  - battery optimization on: its row shows a `Fix` button that calls `fix(PhoneSetting.batteryOptimization)`
  - `carWatched: true`: no `Start trial` button
  - a running trial shows `Nothing is sent to any car` and `Stop trial`
  - a stand-in not yet steady shows `Not confirmed yet. Seen again after 20 minutes means it works.`
  - the picker lists candidates strongest first, shows the address when the name is empty, and picking one calls `startTrial` with its address
  - opens without overflow at 360x640 and 1.5x font size
- [ ] **Step 2: Run** `flutter test test/walk_up_health_sheet_test.dart`. Expected: does not compile.
- [ ] **Step 3: Implement** the sheet with `SheetHeader`, `AppColors` and `glassCardDecoration`. The picker's help text, exactly:

  > Pick something that stays put and is always on. For a car: park it, switch it off, wait 10 minutes, then stand next to it and scan. If it isn't listed, it can't be used. Avoid phones, watches and earbuds. Never do this while driving.

- [ ] **Step 4: Add the plugin-backed source** and a `MenuRow` titled `Walk-up health`, subtitle `Is the background guard staying alive?`, in Setup, Android only. Starting a trial first calls `_ensurePermissions(forForegroundService: true)`. The picker scan is an unfiltered foreground scan with a 15 s timeout, stopped when the picker closes.
- [ ] **Step 5: Add the sheet to `test/app_screens_test.dart`**, following how the other sheets open. If the platform check hides the row in tests, open the sheet directly with a fake source.
- [ ] **Step 6: Run** both test files and `flutter analyze`. Expected: pass.
- [ ] **Step 7: Commit** `Add the walk-up health screen and trial controls`.

---

### Task 6: First build on the owner's phone

**Files:**
- Modify: `../SETUP_RUNBOOK.md` (Step 1, "On each phone")

- [ ] **Step 1:** Run the full suite: `flutter analyze` and `flutter test`. Expected: no issues, all pass.
- [ ] **Step 2:** Add a runbook entry: start the trial, allow the three phone settings, pick a stand-in, and the pass marks from the spec's "How we judge the trial".
- [ ] **Step 3: Commit** `Document the walk-up trial`.
- [ ] **Step 4:** `flutter build apk --release`. Expected: no debug-signing warning. If it warns, stop: the owner must fix the signing key first.
- [ ] **Step 5 (owner):** Save a backup in the app if it is already installed. Then connect the phone with USB debugging and run `& "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe" install -r build\app\outputs\flutter-apk\app-release.apk`. If it reports `INSTALL_FAILED_UPDATE_INCOMPATIBLE`, the installed copy has another key: do not uninstall until the backup file is confirmed saved off the phone.
- [ ] **Step 6 (owner):** Start the trial and scan for the Pilot, parked and off. Restart the phone once and swipe the app away once; check that `Walk-up health` still says `Running now`.

Later tasks continue while the trial runs.

---

### Task 7: The guard as one testable unit

**Files:**
- Create: `lib/services/walk_up_guard.dart`
- Modify: `lib/services/proximity_foreground_service.dart`, `lib/services/ble_wican_link.dart`
- Test: `test/walk_up_guard_test.dart`

**Interfaces:**
- Consumes: Tasks 1 to 4, and `WicanLink`, `LinkResponse`, `LinkAnswerLost` from `vehicle_command_runner.dart`.
- Produces:
  - `abstract class GuardLink implements WicanLink { Future<int?> readRssi(); }`
  - `abstract class GuardRadio { Future<bool> bluetoothOn(); Future<List<ConnectedDevice>> connectedDevices(); bool get isScanning; Future<void> startScan({required bool fast, String? onlyAddress}); Future<void> stopScan(); GuardLink newLink(); }`
  - `abstract class GuardStore { Future<String?> read(String key); Future<void> write(String key, String value); Future<void> remove(String key); Future<BatteryLog> batteryLog(String vehicleId); }`
  - `enum GuardButtons { keep, none, locked, unlocked }`
  - `abstract class GuardNotifier { Future<void> show({required String title, required String text, GuardButtons buttons = GuardButtons.keep}); Future<bool?> batteryWarning({required int id, required String title, required String text}); }`
  - `class WalkUpGuard { WalkUpGuard({required GuardRadio radio, required GuardStore store, required GuardNotifier notifier, required void Function(Map<String, dynamic>) sendToApp, required Future<bool?> Function() isDeviceLocked, DateTime Function()? clock, Future<void> Function(Duration)? sleep}); Future<void> start(); void onAdverts(List<AdvertSample> samples); Future<void> tick(); void onAppMessage(Object data); void onButton(String id); Future<void> get idle; Future<void> close(); }`

`idle` completes when the command queue is empty. `tick()` returns at once if one is already running.

- [ ] **Step 1: Move the logic** out of `ProximityBleTaskHandler` without changing behaviour. Text, keys, event maps and delays stay identical. The handler keeps the plugin adapters and forwards calls. Top-level constants and pure functions stay where tests import them.
- [ ] **Step 2: Run** the full suite. Expected: pass with no test edits, except source-scanning tests whose target moved; those keep the same checks on the new file.
- [ ] **Step 3: Commit** `Move the walk-up guard's logic out of the service handler`.
- [ ] **Step 4: Write the simulated-day tests** with fakes, a 2 s step and the Corolla manifest's allowed scripts. Each asserts the exact list of scripts sent:

| Day | Scripts sent |
|---|---|
| Away 5 min, return to the door, stay 10 min | `veh_unlock_safe` once |
| App connected for an hour, park, app disconnects, stay seated 10 min | none |
| Same, with a second car armed at home, then walk up to the second car | second car's unlock only |
| Bluetooth off at the car for 2 h, back on, still at the car | none |
| Bluetooth off while away for 2 h, back on, away 2 min, return | unlock once |
| Guard restarts at the car | none |
| Guard restarts while away, 2 min later the owner returns | unlock once |
| Unlock, then walk away at once | unlock, `veh_lock` |
| Unlock answer lost, then walk away | unlock, `veh_lock` |
| `BLOCKED` answer, then walk away | unlock attempt only |
| 13.8 V at the door | none |
| Link RSSI averages -75 dBm at the door | none |
| Connect fails, owner leaves for 5 min and returns | unlock once, on the second return |
| `connectedDevices`, `startScan` or `bluetoothOn` throws for 10 min, then recovers; owner leaves and returns | unlock once |
| Unlock button with the phone locked | none |

- [ ] **Step 5: Write the failing queue tests** (spec 1.3): the notifier throws on every call during one unlock; `newLink()` throws; `disconnect()` throws. In each, the next walk-up still sends its unlock and sampling resumes.
- [ ] **Step 6: Run** `flutter test test/walk_up_guard_test.dart`. Expected: queue tests fail. A failing simulated day is a real bug: fix the guard, not the test.
- [ ] **Step 7: Fix the queue.** Each queued job catches everything, records the failure with `_recordNotSent` when nothing was sent, and lowers the count in `finally`. A notifier failure never changes the recorded lock state.
- [ ] **Step 8: Run** the full suite and `flutter analyze`. Expected: pass.
- [ ] **Step 9: Commit** `Test the walk-up guard through whole days and keep its queue alive`.

---

### Task 8: Commands never lose to a sensor read

**Files:**
- Modify: `lib/services/telemetry_service.dart`, `lib/protocol/wican_ble_http.dart`, `lib/services/vehicle_command_runner.dart`, `lib/services/practice/practice_session.dart`, `lib/ui/screens/vehicle_dashboard_screen.dart`
- Test: `test/telemetry_pause_test.dart`, `test/vehicle_command_runner_test.dart`

**Interfaces:**
- Produces:
  - `abstract class TelemetryReader { bool get isConnected; Future<WicanHttpResponse> get(String path); Future<double?> readBatteryVoltage(); Future<void> abortRequest(); }`, implemented by `WicanBleHttpClient`; `TelemetryService.client` takes this type
  - `Future<void> WicanBleHttpClient.abortRequest()`: fails the current request, sends ABORT, completes when a new request may start; returns at once when idle
  - `Future<bool> TelemetryService.pause({Duration wait = const Duration(seconds: 1)})`: returns whether it was polling live
  - `Future<bool> CommandHost.pauseTelemetry()` (was `bool`)

- [ ] **Step 1: Write the failing tests** with a fake reader whose `get` completes on demand:
  - a read that finishes within 300 ms: `pause()` waits for it, no abort
  - a read that never finishes: abort is called after 1 s, then `pause()` completes
  - the poll makes no further request after `pause()`, even mid-cycle with battery and `/api/autopid` still to come
  - a result that arrives after `stop()` emits no snapshot
  - `stop()` then `startLivePolling()` while an old read is pending: the old read's end does not allow two polls at once
  - client: `debugBeginRequest(7)`, then `abortRequest()` fails that future, and a late frame with seq 7 is ignored
  - runner: the script is not sent until `pauseTelemetry()` completes
- [ ] **Step 2: Run** both files. Expected: does not compile.
- [ ] **Step 3: Implement.** Give each poll run a generation number and check it after every await.
- [ ] **Step 4: Run** the full suite and `flutter analyze`. Expected: pass.
- [ ] **Step 5: Commit** `Let commands go ahead of sensor reads`.

---

### Task 9: One car per command

**Files:**
- Modify: `lib/services/vehicle_command_runner.dart`, `lib/services/practice/practice_session.dart`, `lib/ui/screens/vehicle_dashboard_screen.dart`
- Test: `test/vehicle_command_runner_test.dart`, `test/car_switch_while_busy_test.dart`

**Interfaces:**
- Produces, on `CommandHost`:
  - `VehicleProfile? vehicleById(String id)`
  - `VehicleCapabilities capsFor(VehicleProfile v)` (replaces `caps`)
  - `Future<void> onPackIdentity(String vehicleId, PackIdentity verdict)`
  - `void onLockCommanded(String vehicleId, bool locked)`
- `CommandHost.vehicle` is read once, at the start of a command. Later steps use `vehicleById` with that id, so a stored identity is still seen by the second gate. If the car no longer exists, nothing more is sent.

- [ ] **Step 1: Write the failing tests:**
  - the host's current car changes while the script runs: the lock state and identity callbacks carry the first car's id
  - the car changes during `connect`: the script and gate use the first car
  - the first car is removed before the script is sent: `CommandStatus.notRun`, no script sent
  - widget: while a command runs, a swipe or a dot tap leaves the selected car unchanged and shows `Wait for the command to finish`; adding, importing and removing are refused with the same text
- [ ] **Step 2: Run** them. Expected: does not compile.
- [ ] **Step 3: Implement.** In the dashboard, one `bool _refuseWhileBusy()` shows the message and is used by `_switchVehicle`, `_addImportedVehicle` and the switcher's add and delete callbacks. The `PageView` uses `NeverScrollableScrollPhysics` while busy. `_recordLockCommand` updates the screen only when the id is the selected car. `_readBatteryForBringup` records against the id it started with.
- [ ] **Step 4: Run** the full suite and `flutter analyze`. Expected: pass.
- [ ] **Step 5: Commit** `Keep each command tied to the car it was sent for`.

---

### Task 10: Never replace saved cars silently

**Files:**
- Modify: `lib/services/storage_service.dart`, `lib/services/multi_vehicle_proximity_router.dart` (`parseStoredVehicles`), `lib/ui/screens/vehicle_dashboard_screen.dart` (`_bootstrapState`)
- Test: `test/storage_service_test.dart`, `test/multi_vehicle_proximity_router_test.dart`

**Interfaces:**
- Produces:
  - `typedef VehicleLoad = ({List<VehicleProfile> vehicles, int damaged, bool storageFailed});`
  - `Future<VehicleLoad> StorageService.loadVehiclesChecked()`; `loadVehicles()` stays and returns its `vehicles`
  - damaged text is kept under `wican_vehicles_damaged_v1`

- [ ] **Step 1: Write the failing tests:**
  - three cars, the second with `"name": 5`: two cars load in order, `damaged` is 1, and the damaged key holds the original text exactly
  - `'{not valid json!!!'`: starter cars, `damaged` is 1, original text kept; a later `saveVehicles` does not touch the damaged key
  - a second damaged load does not overwrite the first copy
  - empty storage: starter cars, `damaged` is 0, no damaged key
  - after `storageFailed`, `saveVehicles` on that instance writes nothing
  - `parseStoredVehicles` with one bad car of two returns the good one
- [ ] **Step 2: Run** both files. Expected: does not compile.
- [ ] **Step 3: Implement.** In `_bootstrapState`, load each remaining item (index, settings, logs) in its own try/catch so one failure cannot leave the app on starter cars. When `damaged > 0`, show a dialog: title `Some cars could not be read`, body `The original data is kept on this phone. If a car is missing, restore a backup in Setup → Backup & Restore.` When `storageFailed`: title `Saved cars could not be opened`, body `Changes will not be saved. Close the app and open it again.`
- [ ] **Step 4: Run** the full suite and `flutter analyze`. Expected: pass.
- [ ] **Step 5: Commit** `Keep saved cars when some data is unreadable`.

---

### Task 11: Rules, second build and trial result

**Files:**
- Modify: `../AGENTS.md`, `../README.md`

- [ ] **Step 1:** In AGENTS.md section 2, state: links held by anything are read from Android and pause sampling; 30 s held means away-cooldown; only observed time counts as away, at most 10 s per sample; the trial can never connect or send; commands are tied to one car id. Add the new files to section 4 and the health screen to section 17. Add one README line about `Walk-up health`.
- [ ] **Step 2:** Run `flutter analyze`, `flutter test`, and from the repository root `python tools/verify_berry_scripts.py`, `python tools/build_berry_packs.py --check` and `python tools/sync_pack_manifests.py --check`. Expected: all pass.
- [ ] **Step 3: Commit** `Document the new walk-up rules`.
- [ ] **Step 4:** Build as in Task 6. **(owner)** Install over the first build without opening the app. Expected: the trial notification comes back by itself and cars and history are still there.
- [ ] **Step 5 (owner):** After at least 48 h, read `Walk-up health` against the spec's pass marks. Investigate any miss with superpowers:systematic-debugging before the WiCAN arrives.
