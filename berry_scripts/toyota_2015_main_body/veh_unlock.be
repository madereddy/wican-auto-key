# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Unlock All Doors (Manual Tap)
# Verify OEM factory alarm behavior after locking with the factory key fob.

# can_tx() returns false when WiCAN refuses the frame (CAN Interface off,
# listen-only or on automatic bit rate): then nothing was sent, so say so.
var sent = can_tx(0x750, false, '4005301100400000')
sleep_ms(250)
sent = can_tx(0x750, false, '4005301100400000') || sent
if sent
  log('veh_unlock: all doors sent')
else
  log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
end
