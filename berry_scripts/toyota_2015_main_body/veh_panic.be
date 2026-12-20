# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Emergency Panic (5 cycles, ends OFF)

var HORN_ON    = '4004300600200000'
var HORN_OFF   = '4004300600000000'
var LIGHTS_ON  = '4005301500400000'
var LIGHTS_OFF = '4005301500000000'

log('veh_panic: ACTIVE')
var i = 0
while i < 5
  can_tx(0x750, false, LIGHTS_ON)
  can_tx(0x750, false, HORN_ON)
  sleep_ms(450)
  can_tx(0x750, false, HORN_OFF)
  can_tx(0x750, false, LIGHTS_OFF)
  sleep_ms(350)
  i += 1
end

can_tx(0x750, false, HORN_OFF)
can_tx(0x750, false, LIGHTS_OFF)
log('veh_panic: complete')
