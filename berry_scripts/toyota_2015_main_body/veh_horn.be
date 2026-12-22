# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Momentary 300 ms Horn Chirp

# can_tx() returns false when WiCAN refuses the frame (CAN Interface off,
# listen-only or on automatic bit rate): then nothing was sent, so say so.
var sent = can_tx(0x750, false, '4004300600200000')
sleep_ms(300)
can_tx(0x750, false, '4004300600000000')
if sent
  log('veh_horn: chirp complete')
else
  log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
end
