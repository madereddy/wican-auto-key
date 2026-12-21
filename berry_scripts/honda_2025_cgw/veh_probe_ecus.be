# SPDX-License-Identifier: MPL-2.0
# READ-ONLY 29-bit ECU discovery for 2023-2025 Honda (Pilot 4th gen first).
#
# Goal: find which diagnostic address answers through the OBD port / gateway,
# and read each module's Honda part number, so the body control module (door
# locks, lights, horn, tailgate) can be identified. Its address is not public.
#
# It only sends UDS ReadDataByIdentifier 22 F1 81 (application software id;
# openpilot uses the same read to fingerprint Hondas). No session change, no
# security access, no writes, no can_tx.
#
# Honda 29-bit diagnostic ids (ISO 15765-4 normal fixed addressing, tester F1):
#   request  0x18DA<target>F1    reply  0x18DAF1<target>
# Publicly known on this platform (opendbc): 0x10 PGM-FI, 0x60 meter,
# 0x30 EPS, 0x28 VSA, 0x53 SRS, 0xB0 radar, 0xB5 camera, 0xEF gateway.
#
# How to use (ignition ON, engine OFF, in Park):
#   1. In WiCAN's web UI start CAN Monitor -> Trace, then run this script.
#      The FUNCTIONAL request (0x18DB33F1) is heard by every module the gateway
#      lets through; each one answers on 0x18DAF1xx. The trace shows those
#      addresses even though this script can only wait for one of them.
#   2. Directed sweep: each run reads 6 addresses from START. Step START by 6
#      (0x00, 0x06, 0x0C, ...) and re-upload, or edit START to the addresses
#      the trace showed. 6 x 1 s timeout keeps a run inside the 10 s budget.
#   3. Look up each part number prefix (e.g. 38xxx-T90-...) in a Honda parts
#      catalog to see which module it is. Paste the logs into an issue / chat.

import string

var START      = 0x40   # first target address of this run's directed sweep
var FUNCTIONAL = true   # also send one functional request (see step 1)

def ascii_of(hexstr)
  # '62 F1 81 33 38 ...' spaced hex -> printable ASCII of the data bytes
  var out = ''
  var h = ''
  var i = 0
  while i < size(hexstr)
    var c = hexstr[i]
    if c != ' '
      h += c
    end
    i += 1
  end
  var k = 0
  if string.find(string.toupper(h), '62F181') == 0
    k = 6   # skip the positive-response echo
  end
  while k + 1 < size(h)
    var v = int('0x' + h[k .. k + 1])
    if v >= 0x20 && v < 0x7F
      out += string.char(v)
    end
    k += 2
  end
  return out
end

def report(tag, r)
  if r != nil
    log(tag + ': ' + str(r) + '  "' + ascii_of(str(r)) + '"')
  elif uds_nrc >= 0
    log(tag + ': present, refused ' + uds_nrc_str(uds_nrc))
  else
    log(tag + ': no answer')
  end
end

if FUNCTIONAL
  report('functional 0x18DB33F1 (first reply from 0x10)', uds_ext(0x18DB33F1, 0x18DAF110, '22 F1 81'))
end

var i = 0
while i < 6
  var a = START + i
  if a > 0xFE
    break
  end
  if a != 0xF1
    var tx = 0x18DA00F1 | (a << 8)
    var rx = 0x18DAF100 | a
    report('0x' + string.format('%02X', a) + ' (' + string.format('%08X', tx) + ')', uds_ext(tx, rx, '22 F1 81'))
  end
  i += 1
end
log('veh_probe_ecus: done, next START = 0x' + string.format('%02X', START + 6))
emit('script', 'done', 'value', 'veh_probe_ecus_ok')
