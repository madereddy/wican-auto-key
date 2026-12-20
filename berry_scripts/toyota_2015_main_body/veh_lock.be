# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Lock All Doors
# Applies to 2012–2017 Camry / Corolla / RAV4 / Prius platforms (verify bytes on your car).

can_tx(0x750, false, '4005301100800000')
sleep_ms(250)
can_tx(0x750, false, '4005301100800000')
log('veh_lock: sent')
