# SPDX-License-Identifier: MPL-2.0
# Read-only identity report (no CAN traffic). The app runs this once after connecting
# to check that this WiCAN carries the scripts for the vehicle it is paired with.
# Keep the pack id and contract number in step with vehicle.json (the linter enforces it).

log('{"wican_auto_key_pack":"toyota_2015_main_body","contract":1}')
emit('script', 'done', 'value', 'veh_info_ok')
