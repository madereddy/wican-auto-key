# SPDX-License-Identifier: MPL-2.0
# <PACK_ID> — Read-only OBD-II DTC health check (Mode 03 stored + Mode 07 pending).
# Standard OBD-II over 0x7E0/0x7E8; reads only, never transmits on the body bus.

def scan_mode(label, mode_hex)
  var rsp = uds(0x7E0, 0x7E8, mode_hex)
  if rsp == nil
    log(label + ': no reply (ignition may be OFF)')
    return
  end
  log(label + ' raw: ' + rsp)
end

log('veh_health_check: starting read-only DTC scan')
scan_mode('Stored DTCs (Mode 03)', '03')
sleep_ms(150)
scan_mode('Pending DTCs (Mode 07)', '07')
log('veh_health_check: complete')
emit('script', 'done', 'value', 'veh_health_check_ok')
