# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Lock All Doors
# Applies to 2012–2017 Camry / Corolla / RAV4 / Prius platforms (verify bytes on your car).

import string

# Returns true when WiCAN accepted the frame. Logs the body ECU's reply: a car
# locked with the key fob may not unlock, and the reply is the only clue.
def send_750_and_log(tag, hex8)
  if !can_tx(0x750, false, hex8)
    log('0x750 [' + tag + '] not sent: WiCAN refused the frame')
    return false
  end
  var rsp = can_rx(0x758, 350)  # raw frame: obd_isotp_rx() drops these replies
  if rsp == nil
    log('0x758 [' + tag + '] RX: none')
  elif string.find(rsp, '7F 30') >= 0
    log('0x758 [' + tag + '] NEGATIVE: ' + rsp)
  elif string.find(rsp, '70') >= 0
    log('0x758 [' + tag + '] POSITIVE: ' + rsp)
  else
    log('0x758 [' + tag + '] RX: ' + rsp)
  end
  return true
end

# can_tx() returns false when WiCAN refuses the frame (CAN Interface off,
# listen-only or on automatic bit rate): then nothing was sent, so say so.
var sent = send_750_and_log('lock_1', '4005301100800000')
sleep_ms(250)
sent = send_750_and_log('lock_2', '4005301100800000') || sent
if sent
  log('veh_lock: sent')
else
  log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
end
