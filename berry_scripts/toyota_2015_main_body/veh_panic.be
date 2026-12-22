# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Emergency Panic (5 cycles, ends OFF)

var HORN_ON    = '4004300600200000'
var HORN_OFF   = '4004300600000000'
var LIGHTS_ON  = '4005301500400000'
var LIGHTS_OFF = '4005301500000000'

# can_tx() returns false when WiCAN refuses the frame (CAN Interface off,
# listen-only or on automatic bit rate): then nothing was sent, so say so.
var sent = false
log('veh_panic: ACTIVE')
var i = 0
while i < 5
  sent = can_tx(0x750, false, LIGHTS_ON) || sent
  sent = can_tx(0x750, false, HORN_ON) || sent
  sleep_ms(450)
  can_tx(0x750, false, HORN_OFF)
  can_tx(0x750, false, LIGHTS_OFF)
  sleep_ms(350)
  i += 1
end

can_tx(0x750, false, HORN_OFF)
can_tx(0x750, false, LIGHTS_OFF)
if sent
  log('veh_panic: complete')
else
  log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
end
