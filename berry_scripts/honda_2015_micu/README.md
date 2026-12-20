# 2012–2016 Honda MICU / B-CAN (Civic, Accord, CR-V)

Pre-gateway Honda models expose standard OBD-II telemetry on F-CAN (0x7E0/0x7E8), while body controls (door locks, trunk, exterior lights) live on B-CAN via the MICU / Gauge Control Module gateway. Populate verified Honda UDS or B-CAN frames below before enabling active commands.

Once verified on your vehicle, replace the placeholder log lines in `veh_lock.be` through `veh_panic.be`—**zero Flutter app changes are required**.

## Capability manifest

`vehicle.json`: `telemetry_only`; all actuation scripts are `placeholder` (log only), so the app hides them and never enables walk-up unlock. Change statuses (and `support_tier`) only together with real, interlocked scripts.
