# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Safe Trunk / Hatch Pop
# Refuses to fire if Engine RPM > 0 or Vehicle Speed > 0.

import string

var TRUNK_FRAME = '4005301100008000'

def is_safe_to_actuate()
  var r_rpm = uds(0x7E0, 0x7E8, '01 0C')
  if r_rpm != nil && string.startswith(r_rpm, '41 0C')
    var p = string.split(r_rpm, ' ')
    if size(p) >= 4
      var rpm = ((int('0x' + p[2]) * 256) + int('0x' + p[3])) / 4
      log('OBD RPM: ' + str(rpm))
      if rpm > 0
        log('BLOCKED: engine running (RPM=' + str(rpm) + ')')
        return false
      end
    end
  else
    log('OBD RPM: no reply (ECM asleep / ignition OFF)')
  end

  var r_spd = uds(0x7E0, 0x7E8, '01 0D')
  if r_spd != nil && string.startswith(r_spd, '41 0D')
    var p = string.split(r_spd, ' ')
    if size(p) >= 3
      var spd = int('0x' + p[2])
      log('OBD Speed: ' + str(spd) + ' km/h')
      if spd > 0
        log('BLOCKED: vehicle moving (' + str(spd) + ' km/h)')
        return false
      end
    end
  else
    log('OBD Speed: no reply (ECM asleep / ignition OFF)')
  end

  return true
end

def send_750_and_log(tag, hex8)
  obd_claim(0x750, 0x758)
  can_tx(0x750, false, hex8)
  var rsp = obd_isotp_rx(350)
  obd_release()

  if rsp != nil
    if string.find(rsp, '7F 30') >= 0
      log('0x758 [' + tag + '] NEGATIVE: ' + rsp)
    elif string.find(rsp, '70') >= 0
      log('0x758 [' + tag + '] POSITIVE: ' + rsp)
    else
      log('0x758 [' + tag + '] RX: ' + rsp)
    end
  else
    log('0x758 [' + tag + '] RX: none')
  end
  return rsp
end

if !is_safe_to_actuate()
  emit('script', 'blocked', 'reason', 'engine_or_speed')
  return
end

send_750_and_log('trunk_1', TRUNK_FRAME)
sleep_ms(250)
send_750_and_log('trunk_2', TRUNK_FRAME)
log('veh_trunk: sent')
emit('script', 'done', 'value', 'veh_trunk_ok')
