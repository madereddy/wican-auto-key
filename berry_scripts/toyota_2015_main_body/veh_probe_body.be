# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — GATED active-test bit probe.
#
# Purpose: find the 2015 Corolla's door/trunk control bits (driver-door-only
# unlock, trunk) WITHOUT Techstream. It pulses ONE control bit of KWP
# InputOutputControlByLocalIdentifier (0x30) LID 0x11 per run, then releases it,
# and logs the ECU's 0x758 reply. You watch the car and note what moved.
#
# Frame layout (known good on this car):  40 05 30 11 00 <c1> <c2> 00
#   c1 = 0x80 lock all, c1 = 0x40 unlock all (both verified)
#   c2 = 0x80 trunk (unverified guess)
# This probe sets exactly one bit: c<BYTE> = (1 << BIT).
#
# SAFETY:
#   * Does nothing unless ARMED = true (edit, re-upload, run, then set back).
#   * Same fail-closed RPM/speed gate as veh_unlock_safe (engine off, parked).
#   * Only transmits to 0x750. One bit, 500 ms pulse, then all-bits-released.
#   * Stand beside the car with the key fob; an unknown bit may sound the
#     alarm, fold mirrors or unlock doors. Never run it unattended.
#   * Start with BYTE = 1, BIT = 0..5 (next to the known lock/unlock bits).
#
# Runtime: COUNT = 1 (one bit) fits the default 10 s budget. Each extra bit
# adds ~2.7 s: raise Scripts > max runtime first if you raise COUNT.
#
# Record a CAN Monitor trace (Save CSV) while running to keep the raw 0x758
# replies; this script's log also prints them.

var ARMED    = false
var BYTE     = 1      # control byte index 1 or 2 (c1 / c2)
var BIT      = 5      # first bit to probe (0..7)
var COUNT    = 1      # bits to probe this run (BIT, BIT+1, ...)
var PULSE_MS = 500
var GAP_MS   = 300
var RELEASE  = '4005301100000000'

import string

def compact_hex(s)
  var out = ''
  var i = 0
  while i < size(s)
    var c = s[i]
    if c != ' '
      out += string.toupper(c)
    end
    i += 1
  end
  return out
end

def obd_pid_value(request, positive_prefix, nbytes)
  var raw = uds(0x7E0, 0x7E8, request)
  if raw == nil
    if uds_nrc >= 0
      log('OBD ' + request + ': negative response NRC ' + str(uds_nrc))
      return -1
    end
    return nil
  end
  var h = compact_hex(str(raw))
  var at = string.find(h, positive_prefix)
  if at < 0 || size(h) < at + size(positive_prefix) + nbytes * 2
    log('OBD ' + request + ': unreadable reply [' + str(raw) + ']')
    return -1
  end
  var v = 0
  var k = 0
  while k < nbytes
    var b = at + size(positive_prefix) + k * 2
    v = v * 256 + int('0x' + h[b .. b + 1])
    k += 1
  end
  return v
end

def is_safe_to_actuate()
  var rpm = obd_pid_value('01 0C', '410C', 2)
  if rpm != nil && rpm != 0
    log('BLOCKED: RPM reply ' + str(rpm) + ' (running or unreadable)')
    return false
  end
  var spd = obd_pid_value('01 0D', '410D', 1)
  if spd != nil && spd != 0
    log('BLOCKED: speed reply ' + str(spd) + ' (moving or unreadable)')
    return false
  end
  return true
end

def tx_750(tag, hex8)
  obd_claim(0x750, 0x758)
  can_tx(0x750, false, hex8)
  var rsp = obd_isotp_rx(350)
  obd_release()
  log('[' + tag + '] TX ' + hex8 + ' -> 0x758 ' + (rsp != nil ? str(rsp) : 'none'))
  emit('probe', tag, hex8, rsp != nil ? str(rsp) : 'none')
  return rsp
end

def frame_for(byte_index, bit)
  var v = string.format('%02X', 1 << bit)
  if byte_index == 1
    return '4005301100' + v + '0000'
  end
  return '400530110000' + v + '00'
end

if !ARMED
  log('veh_probe_body: not armed (set ARMED = true, re-upload, stand by the car)')
  return
end
if BYTE != 1 && BYTE != 2
  log('veh_probe_body: BYTE must be 1 or 2')
  return
end
if !is_safe_to_actuate()
  emit('script', 'blocked', 'reason', 'engine_or_speed')
  return
end

var i = 0
while i < COUNT
  var bit = BIT + i
  if bit > 7
    break
  end
  var tag = 'c' + str(BYTE) + '_bit' + str(bit)
  log('>>> ' + tag + ' (mask 0x' + string.format('%02X', 1 << bit) + ') — watch the car')
  tx_750(tag, frame_for(BYTE, bit))
  sleep_ms(PULSE_MS)
  tx_750(tag + '_release', RELEASE)
  sleep_ms(GAP_MS)
  i += 1
end
log('veh_probe_body: done')
