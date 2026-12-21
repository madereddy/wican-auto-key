# SPDX-License-Identifier: MPL-2.0
# 2025 Honda Pilot — READ-ONLY door lock-state probe (29-bit UDS 0x22).
#
# Purpose: find the data identifier (DID) and byte the body module uses for the
# real door lock state, so the app can show "locked" from the car instead of
# "last command sent". It only sends ReadDataByIdentifier (0x22) requests and
# logs every positive (0x62) reply as
#   lockprobe 22 <DID>: <reply hex>
# Nothing is actuated.
#
# NOT CONFIGURED as shipped: nobody has published the Pilot's body-module
# address or its door-lock DIDs. Fill them in from your own bring-up:
#   * BODY_TX: the body module's request id from veh_probe_ecus / the i-HDS
#     capture, e.g. 0x18DA40F1 (tools/parse_hds_log.py lists the modules).
#   * read_did('22 xxxx') lines: the DIDs i-HDS reads on its "Data List" for
#     the body/door module (parse_hds_log.py prints every 22 request it saw).
# Then run it locked, unlocked, locked again (the Bring-Up Checklist compares
# the three logs). A byte that matches in both locked runs and differs when
# unlocked follows the lock state.
#
# Runtime: each read that gets no answer costs up to 1 s; keep at most 7
# read_did lines (F1 81 included) per script (verify_berry_scripts.py checks the budget).

var BODY_TX = 0    # e.g. 0x18DA40F1; 0 = not configured, the script does nothing

def nospace(s)
  var out = ''
  for i : 0 .. size(s) - 1
    if s[i] != ' '
      out += s[i]
    end
  end
  return out
end

def read_did(req)
  var rx = 0x18DAF100 | ((BODY_TX >> 8) & 0xFF)
  var key = nospace(req[3 ..])
  var raw = uds_ext(BODY_TX, rx, req)
  if raw != nil
    log('lockprobe 22 ' + key + ': ' + str(raw))
  elif uds_nrc >= 0
    log('lockprobe 22 ' + key + ' refused: NRC ' + str(uds_nrc))
  else
    log('lockprobe 22 ' + key + ' no answer')
  end
end

if BODY_TX == 0
  log('veh_probe_lockstate: not configured - set BODY_TX and the read_did lines from your bring-up (see the header), then re-upload')
  return
end

read_did('22 F1 81')   # part number: proves BODY_TX is the right module
# read_did('22 xxxx')   <- add one line per DID from the i-HDS capture
log('veh_probe_lockstate: done')
