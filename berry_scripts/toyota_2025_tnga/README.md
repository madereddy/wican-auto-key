# 2023–2025 Toyota TNGA Platform (Camry, RAV4, Corolla, Tacoma)

Modern TNGA Toyota models use a Central Gateway with stricter security policies on newer model years. Standard OBD-II AutoPID telemetry and Mode 03/07 DTC scans work out of the box; verify active body-control access with Techstream / GTS+ before deploying.

Once verified on your vehicle, replace the placeholder log lines in `veh_lock.be` through `veh_panic.be`—**zero Flutter app changes are required**.

## Capability manifest

`vehicle.json`: `telemetry_only`; all actuation scripts are `placeholder` (log only), so the app hides them and never enables walk-up unlock until bring-up. Change statuses (and `support_tier`) only together with real, interlocked scripts.
