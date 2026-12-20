# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Unlock All Doors (Manual Tap)
# Verify OEM factory alarm behavior after locking with the factory key fob.

can_tx(0x750, false, '4005301100400000')
sleep_ms(250)
can_tx(0x750, false, '4005301100400000')
log('veh_unlock: all doors sent')
