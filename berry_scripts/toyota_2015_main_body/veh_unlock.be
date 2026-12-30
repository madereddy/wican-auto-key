# SPDX-License-Identifier: MPL-2.0
# Toyota Main Body ECU (0x750, Sub-ECU 0x40) — Unlock All Doors (Manual Tap)
# Seen on a 2015 Corolla (2026-12-30): after locking with the KEY FOB the car
# ignores this frame until it is unlocked with the fob. After veh_lock it works.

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
var sent = send_750_and_log('unlock_1', '4005301100400000')
sleep_ms(250)
sent = send_750_and_log('unlock_2', '4005301100400000') || sent
if sent
  log('veh_unlock: all doors sent')
else
  log('BLOCKED: nothing sent, WiCAN may not transmit on CAN (set CAN Interface on, Normal, 500 kbit/s)')
end
