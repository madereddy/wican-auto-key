# SPDX-License-Identifier: MPL-2.0
# READ-ONLY bring-up probe for the 2015 Corolla (run this FIRST on a new WiCAN).
#
# Sends nothing to the Main Body ECU (0x750). It only:
#  1. Reports which Berry functions the contract scripts rely on actually exist
#     in this WiCAN PRO firmware. (Berry rejects unknown names at compile time,
#     so a missing one means that whole script never runs.)
#  2. Logs the exact uds() reply format for OBD Mode 01 RPM / Speed on the ECM
#     (0x7E0 -> 0x7E8), which veh_unlock_safe / veh_trunk parse for their
#     engine-running interlock.
#
# Run it twice and paste both logs into an issue / chat:
#   a) Ignition OFF, car locked and asleep (wait ~10 min after locking)
#   b) Ignition ON, engine running in Park

import global

var API = ['can_tx', 'uds', 'obd_claim', 'obd_release', 'obd_isotp_rx',
           'sleep_ms', 'log', 'emit']
var missing = 0
for n : API
  if global.contains(n)
    log('probe API ' + n + ': present')
  else
    log('probe API ' + n + ': MISSING')
    missing += 1
  end
end

if global.contains('uds')
  var f = global.uds
  var r1 = f(0x7E0, 0x7E8, '01 0C')
  log('probe uds 01 0C (RPM)   type=' + type(r1) + ' raw=[' + str(r1) + ']')
  var r2 = f(0x7E0, 0x7E8, '01 0D')
  log('probe uds 01 0D (Speed) type=' + type(r2) + ' raw=[' + str(r2) + ']')
else
  log('probe: uds() missing — veh_unlock_safe / veh_trunk interlocks cannot run')
end

log('probe: done, missing API count=' + str(missing))
