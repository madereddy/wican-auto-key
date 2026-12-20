# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Welcome Lights (6s, safe under 10s budget)

var LIGHTS_ON      = '4005301500400000'
var LIGHTS_OFF     = '4005301500000000'
var LIGHTS_HOLD_MS = 6000

can_tx(0x750, false, LIGHTS_ON)
sleep_ms(200)
can_tx(0x750, false, LIGHTS_ON)
log('veh_lights: ON')

sleep_ms(LIGHTS_HOLD_MS)
can_tx(0x750, false, LIGHTS_OFF)
log('veh_lights: OFF')
