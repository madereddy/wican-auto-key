# 2023–2025 Honda Central Gateway / CGW (Civic, Accord, CR-V, Pilot)

Modern Honda models isolate interior B-CAN behind a Central Gateway (CGW). Standard OBD-II telemetry and Mode 03/07 DTC scans work cleanly through the OBD-II port; active body commands may require Extended Diagnostic Session (0x10 0x03) + 0x2F or a B-CAN tap behind the gateway.

Once verified on your vehicle, replace the placeholder log lines in `veh_lock.be` through `veh_panic.be`—**zero Flutter app changes are required**.

## Capability manifest

`vehicle.json`: `telemetry_only`; all actuation scripts are `placeholder` (log only), so the app hides them and never enables walk-up unlock until bring-up. Change statuses (and `support_tier`) only together with real, interlocked scripts.
