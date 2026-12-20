# SPDX-License-Identifier: MPL-2.0
# 2023–2025 Honda Central Gateway / CGW (Civic, Accord, CR-V, Pilot) — Read-Only OBD-II DTC Health Check (Mode 03 + Mode 07)

var r3 = uds(0x7E0, 0x7E8, '03')
log('Mode 03: ' + (r3 != nil ? r3 : 'no reply'))
sleep_ms(150)
var r7 = uds(0x7E0, 0x7E8, '07')
log('Mode 07: ' + (r7 != nil ? r7 : 'no reply'))
emit('script', 'done', 'value', 'veh_health_check_ok')
