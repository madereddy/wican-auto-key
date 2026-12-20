# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Momentary 300 ms Horn Chirp

can_tx(0x750, false, '4004300600200000')
sleep_ms(300)
can_tx(0x750, false, '4004300600000000')
log('veh_horn: chirp complete')
