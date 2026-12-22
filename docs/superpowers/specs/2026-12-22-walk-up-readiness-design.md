# Walk-up readiness before the WiCAN arrives (Android)

Status: approved by the owner on 2026-12-22, with the 2025 Honda Pilot as the
preferred stand-in.

## Why

The WiCAN PRO arrives in about a week. On the first day the owner needs to trust
one thing: walk up to the 2015 Corolla with the Android phone in a pocket, and it
unlocks. It must also never unlock when it should not. The week goes into proving
that path, not into new features.

## Goals

1. The guard never treats missing data as proof that the owner walked away.
2. A command goes to the right car, is not lost to a sensor read, and is
   recorded on the right car.
3. Saved cars are never silently replaced.
4. The background guard runs as a whole in tests, not only its parts.
5. The guard runs on the owner's phone for several days and records whether it
   stayed alive.

## Non-goals

- iPhone. No Swift changes; its walk-up code stays as it is.
- The Honda Pilot. Its unlock script is a placeholder until frames are captured.
- A laptop posing as a WiCAN (considered, not chosen).
- Changes to Berry scripts, thresholds or the driveway-test gate.

## What would make this a failure

- Any safety rule in AGENTS.md gets weaker in order to unlock more often.
- The trial can send something to a car.
- The trial reads as proof that the car will unlock. It is not: the Corolla's
  unlock command and alarm behaviour can only be confirmed at the car.

## Approaches considered

| Approach | Trade-off |
|---|---|
| A. Fix and test in code only | Repeatable, but says nothing about how the phone treats a background app |
| **B. A plus a trial on the owner's phone (chosen)** | Needs days of normal use and one small screen; proves the guard stays alive and scans |
| C. B plus a laptop posing as the WiCAN | Closest to real, but Windows may not allow it and its radio differs |

The owner chose B because the phone is the part only a real trial can test.

## Part 1: Fixes

### 1.1 The guard can arm while the owner sits in the car

**Today.** A connected WiCAN stops advertising. The guard ignores samples only
while its *own* link is open (`_scriptsInFlight`). When the app holds the link
(Drive, Sensors, a manual Connect, auto-disconnect off), the guard reads silence
as "away", arms after 90 s, and unlocks when the link closes. Reproduced against
`MultiVehicleProximityRouter` on 2026-12-21.

**Change.**
- Each tick, the guard asks Android which devices are connected
  (`FlutterBluePlus.systemDevices`, which covers every app and both isolates)
  and matches them to paired cars by address, else by `WiC_` name. If any paired
  car is connected, no engine or relock watcher is fed. This needs no message
  from the app, so a crashed app cannot leave the guard stuck.
- If that query fails, the tick is dropped, as if a link were open. Repeated
  failures appear in the health record.
- A link held for 30 s or more by something other than the guard means the
  phone is at that car: its engine goes back to away-cooldown. A quick command
  only pauses sampling, so tapping Lights while walking up does not cancel the
  walk-up.

### 1.2 Time without samples counts as time away

**Today.** The away clock is wall-clock time since the first missed reading. Time
with Bluetooth off, or with sampling paused, counts as away.

**Change.** `ProximityEngine` adds up observed away time. Each away sample adds
the time since the previous sample, at most 10 s. A near reading resets it, as
now. With 2 s samples, arming still takes 90 s. Existing tests that jump the clock
by a minute must feed samples instead; their expectations stay the same.

### 1.3 One error can stop the guard's command queue

`_scriptChain` skips every later command if one ever ends in an uncaught error,
and the in-flight count then blocks sampling for good. Each queued command must
catch its own errors, always lower the count, and record the failure. No known
input triggers this today; the cost if it happens is a dead guard.

### 1.4 A command in Drive can collide with a sensor read

**Today.** `TelemetryService.stop()` cancels the timer but not the read in
progress. The client allows one request at a time, so the command fails with
"already in flight".

**Change.** Pausing telemetry becomes asynchronous: no new read starts, and the
runner waits up to 1 s for the current one. After that the read is aborted and
the command goes out. Results of a stopped poll are discarded, so an old reading
can never land on another car.

### 1.5 Switching cars during a command

**Today.** The runner re-reads "the current car" after each step. Swiping
mid-command can record the lock state, or the pack identity, on the wrong car.

**Change.** The runner fixes the car at the start, and every callback names that
car's id. The screen also refuses to switch, add or remove cars while a command
runs, with a short message.

### 1.6 Unreadable saved cars

**Today.** Any parse error returns the starter cars, and the next save overwrites
the real ones. The guard's own copy is also all-or-nothing.

**Change.** Cars are read one at a time, and good ones are kept. If anything was
unreadable, the original text is copied to a separate key before any save, and the
app says so and points to Backup & Restore. If storage cannot be read at all, the
app does not save cars in that session.

## Part 2: The guard as one testable unit

Move the logic of `ProximityBleTaskHandler` into a plain Dart class,
`WalkUpGuard`, with the radio, clock, storage, notifications and app events passed
in. The handler only connects the plugins. Behaviour stays the same except for
Part 1. Quick Settings tiles, notification ids and stored keys do not change.

Tests drive that class through whole days on a fake clock:

- walk away, return, unlock once; stay near; no second unlock
- drive with the app connected for an hour, park, close Drive: nothing sent
- app link held while a second car is watched
- Bluetooth off and on, at the car and away from it
- connect fails, the answer is lost, the link drops mid-command
- a notification or storage call throws: the next walk-up still works
- guard restart at the car and away: starts in away-cooldown
- walk-away relock after each kind of unlock
- running engine (12 V) and `BLOCKED` answers

The reproduction in 1.1 becomes the first failing test. Each fix starts with a
failing test.

## Part 3: The phone trial

### Health record

The guard keeps seven days of its own history: running time, gaps between samples
over 30 s, starts, Bluetooth-off periods, failed scans and the last time it saw a
paired car. It writes at most once a minute, plus on starts and Bluetooth
changes. A gap across a restart is therefore accurate to about a minute. Android
does not reliably say why it restarted the guard, so the record says "restarted"
without guessing.

Home → Setup → **Walk-up health** (Android only):

```
Walk-up health
  Running now · last check 2 s ago

  Last 24 h     23 h 58 min of 24 h
  Longest gap   41 s
  Restarts      1 (07:12)
  Bluetooth off none

  Phone settings
  ✓ Battery optimization off
  ✓ Nearby devices allowed
  ✓ Notifications allowed
```

A setting that could stop the guard shows a button that fixes it. This screen
stays after the trial: on day one it helps explain a walk-up that did not unlock.

### Trial without a WiCAN

Today the guard runs only for a paired car that passed its driveway test, so there
is nothing to run this week. **Start trial** on the same screen runs the real guard
service with the same sampling, scan modes and restart behaviour. Without a
stand-in it scans with the WiCAN filter and proves only that the guard stays alive.

Optionally, the owner picks a **stand-in**: a plugged-in Bluetooth device at home,
such as a TV or a smart plug. The trial runs the real walk-up engine against it and
logs "Would have unlocked at 18:42" when the owner comes home. This tests walking
up, not only staying alive. The scan then filters on that device's address instead of
the WiCAN service; everything else is the same. The picker recommends a device near
the front door, because the unlock range is only a few feet, and advises against
phones, watches and earbuds, which often change their address. Coming home without
getting that close is logged as "Seen, but not close enough", not as a failure.

**The Pilot as the stand-in (the owner's choice).** This is the best test, because
the owner walks up to it every day in real parking lots. Nothing is sent to it and
nothing connects to it. It works only if the Pilot sends Bluetooth Low Energy
signals from a fixed address **while parked and switched off**. That is not known
yet, and many cars do not. A car that signals only when switched on would log false
walk-ups after the owner is already inside. So the picker asks for it to be chosen
with the car parked and off for 10 minutes, and the screen calls a stand-in "steady"
only once it has been seen again at least 20 minutes after it was picked. If the
Pilot does not qualify, use a plugged-in device near the front door, or leave a
fixed-address Bluetooth beacon in the Pilot.

```
Trial · nothing is sent to any car
  Stand-in: Honda Pilot · last seen 18:42
  Tue 18:42  Would have unlocked
  Tue 08:05  Away, armed
```

**Safety.** The trial is a separate class that has no way to connect or run a
script. Its notification says it is a trial and has no Unlock or Panic button. It
ends by itself when a real car's walk-up is enabled. The stand-in's address stays on
the phone and never goes into backups or shared setups.

### How we judge the trial

- At least 48 h with no gap over 5 min, apart from Bluetooth being off.
- The guard comes back by itself after a restart and after swiping the app away.
- With a stand-in: at least 5 homecomings that passed close to it logged as
  "Would have unlocked", and no entry when the owner had
  not been away.

If the phone fails, fix the cause or name the phone setting to change, then repeat.

## Constraints

- One long-running scan, restarted at most once per 8 s (AGENTS.md section 2.11).
- `flutter_blue_plus` stays at 1.36.8.
- Existing saved data must still load. New stored fields get safe defaults.
- The trial build must be signed with the owner's release key, so later builds
  update it without losing cars or history.
- AGENTS.md is updated with the new link and away-time rules.

## Order

1. Fixes 1.1 and 1.2, with tests.
2. Health record and trial; install on the phone so the days start counting.
3. `WalkUpGuard` and the simulated days, then 1.3.
4. Fixes 1.4, 1.5 and 1.6.
5. Update the phone. The update also tests that the guard restarts after one.
6. Read the trial results and fix what they show before the WiCAN arrives.

## Left to the builder

Class and key names beyond those above, the layout of the health screen within the
app's existing sheet style, and how the health history is stored.
