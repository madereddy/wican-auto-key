import 'package:flutter/material.dart';

import '../../models/drive_settings.dart';
import '../../models/vehicle_profile.dart';

/// Lets the user pick 4 or 5 monochrome quick-control icons displayed directly
/// beneath the vehicle silhouette—matching the Tesla app's Customize Quick Controls UX.
Future<void> showQuickControlsSheet({
  required BuildContext context,
  required VehicleProfile vehicle,
  required List<String> selectedIds,
  required ValueChanged<List<String>> onSave,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF141518),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _QuickControlsSheetBody(
      vehicle: vehicle,
      initialSelected: selectedIds,
      onSave: onSave,
    ),
  );
}

class _QuickControlsSheetBody extends StatefulWidget {
  final VehicleProfile vehicle;
  final List<String> initialSelected;
  final ValueChanged<List<String>> onSave;

  const _QuickControlsSheetBody({
    required this.vehicle,
    required this.initialSelected,
    required this.onSave,
  });

  @override
  State<_QuickControlsSheetBody> createState() => _QuickControlsSheetBodyState();
}

class _QuickControlsSheetBodyState extends State<_QuickControlsSheetBody> {
  late List<String> _slots;

  @override
  void initState() {
    super.initState();
    _slots = List<String>.from(widget.initialSelected);
  }

  void _toggle(String id) {
    setState(() {
      if (_slots.contains(id)) {
        if (_slots.length > 3) {
          _slots.remove(id);
        }
      } else {
        if (_slots.length < 5) {
          _slots.add(id);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final catalog = widget.vehicle.quickActionCatalog;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Customize Quick Controls',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              'Choose 3 to 5 icons for the bar under ${widget.vehicle.name} (${_slots.length}/5 selected).',
              style: const TextStyle(fontSize: 12, color: Colors.white54),
            ),
            const SizedBox(height: 16),

            // Live Preview Strip
            Container(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF23252A)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: _slots.map((id) {
                  final act = catalog[id]!;
                  return Column(
                    children: [
                      Icon(act.icon, color: Colors.white, size: 22),
                      const SizedBox(height: 4),
                      Text(
                        act.label,
                        style: const TextStyle(fontSize: 10, color: Colors.white60),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ),

            const SizedBox(height: 16),

            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: DriveSettings.allAvailableQuickControls.map((id) {
                final act = catalog[id]!;
                final active = _slots.contains(id);
                return FilterChip(
                  avatar: Icon(
                    act.icon,
                    size: 16,
                    color: active ? Colors.black : Colors.white70,
                  ),
                  label: Text(
                    act.requireLongPress ? '${act.label} (Hold)' : act.label,
                  ),
                  selected: active,
                  selectedColor: Colors.white,
                  checkmarkColor: Colors.black,
                  labelStyle: TextStyle(
                    color: active ? Colors.black : Colors.white70,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  ),
                  onSelected: (_) => _toggle(id),
                );
              }).toList(),
            ),

            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () {
                  widget.onSave(_slots);
                  Navigator.pop(context);
                },
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
