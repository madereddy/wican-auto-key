# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Lock All Doors
# Applies to 2012–2017 Camry / Corolla / RAV4 / Prius platforms (verify bytes on your car).

# can_tx() returns false when WiCAN refuses the frame (CAN Interface off,
# listen-only or on automatic bit rate): then nothing was sent, so say so.
var sent = can_tx(0x750, false, '4005301100800000')
sleep_ms(250)
sent = can_tx(0x750, false, '4005301100800000') || sent
if sent
  log('veh_lock: sent')
else
  log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
end
