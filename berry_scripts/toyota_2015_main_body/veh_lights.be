# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Welcome Lights (about 1 s)
# Kept short on purpose: WiCAN runs one script at a time, so the walk-up unlock
# has to wait for this one (Welcome Lights First).

var LIGHTS_ON      = '4005301500400000'
var LIGHTS_OFF     = '4005301500000000'
var LIGHTS_HOLD_MS = 1000

# can_tx() returns false when WiCAN refuses the frame (CAN Interface off,
# listen-only or on automatic bit rate): then nothing was sent, so say so.
var sent = can_tx(0x750, false, LIGHTS_ON)
sleep_ms(200)
sent = can_tx(0x750, false, LIGHTS_ON) || sent
if !sent
  log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
  return
end
log('veh_lights: ON')

sleep_ms(LIGHTS_HOLD_MS)
can_tx(0x750, false, LIGHTS_OFF)
log('veh_lights: OFF')
