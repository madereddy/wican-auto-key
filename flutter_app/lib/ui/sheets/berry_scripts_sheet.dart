import 'package:flutter/material.dart';

import '../../models/vehicle_profile.dart';

const List<String> kStandardContractScripts = [
  'veh_lock',
  'veh_unlock',
  'veh_unlock_safe',
  'veh_trunk',
  'veh_lights',
  'veh_horn',
  'veh_panic',
  'veh_health_check',
];

Future<void> showBerryScriptsSheet({
  required BuildContext context,
  required VehicleProfile vehicle,
  required bool connected,
  required List<String> installedScripts,
  required ValueChanged<String> onRunScript,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF141518),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Berry Scripts • ${vehicle.name}',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            const Text(
              'Standard contract: veh_lock, veh_unlock, veh_unlock_safe, veh_trunk, veh_lights, veh_horn, veh_panic',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            const Divider(height: 20),
            if (!connected)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Connect to this vehicle to inspect and run on-device Berry scripts.',
                  style: TextStyle(color: Colors.white54),
                ),
              )
            else ...[
              ...(installedScripts.isNotEmpty
                      ? installedScripts
                      : kStandardContractScripts)
                  .map(
                (name) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    installedScripts.contains(name)
                        ? Icons.check_circle_outline
                        : Icons.code,
                    color: installedScripts.contains(name)
                        ? const Color(0xFF22C55E)
                        : const Color(0xFF38BDF8),
                    size: 20,
                  ),
                  title: Text(name, style: const TextStyle(fontFamily: 'monospace')),
                  trailing: TextButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      onRunScript(name);
                    },
                    child: const Text('Run'),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
