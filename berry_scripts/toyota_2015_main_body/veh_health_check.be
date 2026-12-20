# SPDX-License-Identifier: MPL-2.0
# Read-Only OBD-II DTC Health Check (Mode 03 Stored + Mode 07 Pending)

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
