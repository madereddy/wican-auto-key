// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';

import '../../models/vehicle_profile.dart';
import 'vehicle_share_sheet.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';

Color paintSwatchColor(VehiclePaintColor c) {
  switch (c) {
    case VehiclePaintColor.superWhite:
      return const Color(0xFFE5E7EB);
    case VehiclePaintColor.classicSilver:
      return const Color(0xFF9CA3AF);
    case VehiclePaintColor.sonicGray:
      return const Color(0xFF6B7785);
    case VehiclePaintColor.barcelonaRed:
      return const Color(0xFFDC2626);
    case VehiclePaintColor.blueprintBlue:
      return const Color(0xFF2563EB);
    case VehiclePaintColor.midnightObsidian:
      return const Color(0xFF2B2F3A);
  }
}

String paintColorLabel(VehiclePaintColor c) {
  switch (c) {
    case VehiclePaintColor.superWhite:
      return 'Super White';
    case VehiclePaintColor.classicSilver:
      return 'Classic Silver';
    case VehiclePaintColor.sonicGray:
      return 'Sonic Gray';
    case VehiclePaintColor.barcelonaRed:
      return 'Barcelona Red';
    case VehiclePaintColor.blueprintBlue:
      return 'Blueprint Blue';
    case VehiclePaintColor.midnightObsidian:
      return 'Midnight Black';
  }
}

Future<void> showVehicleSwitcherSheet({
  required BuildContext context,
  required List<VehicleProfile> vehicles,
  required int selectedIndex,
  required ValueChanged<int> onSelect,
  required ValueChanged<VehicleProfile> onAddVehicle,
  required void Function(int index, VehicleProfile updated) onEditVehicle,
  required ValueChanged<int> onDeleteVehicle,
  /// Handles a confirmed shared-setup import (add + prompt WiCAN pairing). Falls back to [onAddVehicle].
  ValueChanged<VehicleProfile>? onImported,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SheetGrabber(),
            const SizedBox(height: 16),
            const Text(
              'Vehicles',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            ...List.generate(vehicles.length, (i) {
              final v = vehicles[i];
              final selected = i == selectedIndex;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      v.bodyStyle == VehicleBodyStyle.suv
                          ? Icons.airport_shuttle_outlined
                          : (v.bodyStyle == VehicleBodyStyle.truck
                              ? Icons.local_shipping_outlined
                              : Icons.directions_car_outlined),
                      color: selected ? Colors.white : Colors.white54,
                    ),
                    Positioned(
                      right: -3,
                      bottom: -3,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: paintSwatchColor(v.paintColor),
                          shape: BoxShape.circle,
                          border: Border.all(color: const Color(0xFF141518), width: 1.5),
                        ),
                      ),
                    ),
                  ],
                ),
                title: Row(
                  children: [
                    Flexible(
                      child: Text(
                        v.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                    if (v.proximity.enabled) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.armed.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'WALK-UP',
                          style: TextStyle(
                            fontSize: 9.5,
                            letterSpacing: 0.6,
                            color: AppColors.armed,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                subtitle: Text(
                  [
                    if (v.nickname != null) v.name else v.subtitle,
                    v.bleDeviceName ?? 'Unpaired',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: AppColors.textTertiary),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (selected)
                      const Icon(Icons.check_rounded, size: 20, color: Colors.white),
                    PopupMenuButton<String>(
                      tooltip: 'More for ${v.displayName}',
                      icon: const Icon(Icons.more_horiz_rounded, color: AppColors.textSecondary),
                      color: AppColors.surfaceHigh,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      onSelected: (choice) async {
                        switch (choice) {
                          case 'share':
                            Navigator.pop(ctx);
                            showShareSetupSheet(context: context, vehicle: v);
                          case 'edit':
                            Navigator.pop(ctx);
                            showVehicleEditorDialog(
                              context: context,
                              existing: v,
                              onSave: (updated) => onEditVehicle(i, updated),
                            );
                          case 'remove':
                            final ok = await _confirmRemove(ctx, v);
                            if (ok && ctx.mounted) {
                              Navigator.pop(ctx);
                              onDeleteVehicle(i);
                            }
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'edit',
                          child: ListTile(
                            dense: true,
                            leading: Icon(Icons.edit_outlined, size: 19),
                            title: Text('Edit'),
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'share',
                          child: ListTile(
                            dense: true,
                            leading: Icon(Icons.qr_code_2_rounded, size: 19),
                            title: Text('Share setup'),
                          ),
                        ),
                        if (vehicles.length > 1)
                          const PopupMenuItem(
                            value: 'remove',
                            child: ListTile(
                              dense: true,
                              leading: Icon(Icons.delete_outline_rounded, size: 19, color: AppColors.danger),
                              title: Text('Remove', style: TextStyle(color: AppColors.danger)),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  onSelect(i);
                },
              );
            }),
            const Divider(height: 20),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.auto_awesome_mosaic_outlined, color: Color(0xFF38BDF8)),
              title: const Text('Add from Vehicle Presets'),
              subtitle: Text(
                '${VehicleProfile.templateCatalog.length} sample templates (2015 & 2025 Camry, Corolla, Civic, Accord, CR-V, Pilot, RAV4, Tacoma)',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white54),
              ),
              onTap: () {
                Navigator.pop(ctx);
                showVehicleTemplatePickerSheet(
                  context: context,
                  onSelectTemplate: (tpl) async {
                    var car = tpl.instantiate(
                      customId: '${tpl.templateId}_${DateTime.now().millisecondsSinceEpoch}',
                    );
                    // A second car of the same model: offer a nickname so the
                    // two can be told apart (home, switcher, notifications).
                    if (vehicles.any((v) => v.displayName == car.name) && context.mounted) {
                      final nick = await promptNickname(context, car.name);
                      if (nick != null) car = car.copyWith(nickname: nick);
                    }
                    onAddVehicle(car);
                  },
                );
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.qr_code_scanner, color: Colors.white70),
              title: const Text('Import setup'),
              subtitle: const Text(
                'Paste a setup shared from another phone (no pairing or secrets)',
                style: TextStyle(fontSize: 12, color: Colors.white54),
              ),
              onTap: () {
                Navigator.pop(ctx);
                showImportSetupDialog(
                  context: context,
                  existingIds: vehicles.map((e) => e.id).toSet(),
                  onImport: onImported ?? onAddVehicle,
                );
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.add_circle_outline, color: Colors.white70),
              title: const Text('Add Custom Vehicle'),
              subtitle: const Text(
                'For a car that is not in the list',
                style: TextStyle(fontSize: 12, color: Colors.white54),
              ),
              onTap: () {
                Navigator.pop(ctx);
                showVehicleEditorDialog(
                  context: context,
                  onSave: onAddVehicle,
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
}

/// Shared Add / Edit Vehicle modal allowing customization of vehicle name,
/// subtitle, body style (Sedan / SUV / Truck), trunk label, and metallic paint color.
Future<void> showVehicleEditorDialog({
  required BuildContext context,
  VehicleProfile? existing,
  required ValueChanged<VehicleProfile> onSave,
}) {
  final isEdit = existing != null;
  final nameCtrl = TextEditingController(text: existing?.name ?? '');
  final nickCtrl = TextEditingController(text: existing?.nickname ?? '');
  final subCtrl = TextEditingController(text: existing?.subtitle ?? '');
  final trunkCtrl = TextEditingController(
    text: existing?.trunkLabel ?? 'Tailgate',
  );
  var bodyStyle = existing?.bodyStyle ?? VehicleBodyStyle.suv;
  var paintColor = existing?.paintColor ?? VehiclePaintColor.classicSilver;
  var trunkManuallyEdited = isEdit;
  // Which berry_scripts/<pack> runs on this car's WiCAN. Decides which
  // controls work (vehicle.json). null = sensors only (no actuation).
  var berryPack = existing?.berryPack;
  final packOptions = <String>{
    for (final t in VehicleProfile.templateCatalog) t.berryPack,
    ?berryPack,
  }.toList()
    ..sort();

  return showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: Text(isEdit ? 'Edit ${existing.displayName}' : 'Add Vehicle'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Vehicle Name',
                  hintText: 'e.g. 2015 Camry, 2025 Civic, or My Daily',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('nickname_field'),
                controller: nickCtrl,
                maxLength: VehicleProfile.maxNicknameLength,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Nickname (optional)',
                  hintText: 'e.g. Sarah\'s Corolla, Work Car',
                  helperText: 'Shown instead of the name on the home screen and in notifications',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: subCtrl,
                decoration: const InputDecoration(
                  labelText: 'Year / Make / Notes',
                  hintText: 'e.g. Toyota Main Body 0x750 or Honda CGW',
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String?>(
                key: const ValueKey('berry_pack_dropdown'),
                initialValue: berryPack,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Berry Script Pack',
                  helperText: 'Must match the scripts installed on this car\'s WiCAN',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('None (sensors only)'),
                  ),
                  for (final p in packOptions)
                    DropdownMenuItem<String?>(value: p, child: Text(p)),
                ],
                onChanged: (v) => setDialogState(() => berryPack = v),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: trunkCtrl,
                onChanged: (_) => trunkManuallyEdited = true,
                decoration: const InputDecoration(
                  labelText: 'Trunk / Tailgate Button Label',
                  hintText: 'Trunk, Tailgate, Hatch, or Bed',
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Body Silhouette',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<VehicleBodyStyle>(
                  segments: const [
                    ButtonSegment(value: VehicleBodyStyle.sedan, label: Text('Sedan')),
                    ButtonSegment(value: VehicleBodyStyle.suv, label: Text('SUV')),
                    ButtonSegment(value: VehicleBodyStyle.truck, label: Text('Truck')),
                  ],
                  selected: {bodyStyle},
                  onSelectionChanged: (s) {
                    setDialogState(() {
                      bodyStyle = s.first;
                      if (!trunkManuallyEdited) {
                        trunkCtrl.text =
                            bodyStyle == VehicleBodyStyle.sedan ? 'Trunk' : 'Tailgate';
                      }
                    });
                  },
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Paint Finish: ${paintColorLabel(paintColor)}',
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: VehiclePaintColor.values.map((c) {
                  final selected = paintColor == c;
                  return Tooltip(
                    message: paintColorLabel(c),
                    child: GestureDetector(
                      onTap: () => setDialogState(() => paintColor = c),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: paintSwatchColor(c),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selected ? const Color(0xFF38BDF8) : Colors.white24,
                            width: selected ? 2.8 : 1.2,
                          ),
                        ),
                        child: selected
                            ? Icon(
                                Icons.check,
                                size: 16,
                                color: c == VehiclePaintColor.superWhite
                                    ? Colors.black
                                    : Colors.white,
                              )
                            : null,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final name = nameCtrl.text.trim();
              if (name.isEmpty) return;
              final subtitle = subCtrl.text.trim().isEmpty
                  ? 'WiCAN PRO • Berry Scripts'
                  : subCtrl.text.trim();
              final trunkLabel = trunkCtrl.text.trim().isEmpty
                  ? (bodyStyle == VehicleBodyStyle.sedan ? 'Trunk' : 'Tailgate')
                  : trunkCtrl.text.trim();

              if (existing != null) {
                onSave(
                  existing.copyWith(
                    name: name,
                    nickname: nickCtrl.text,
                    clearNickname: VehicleProfile.cleanNickname(nickCtrl.text) == null,
                    subtitle: subtitle,
                    bodyStyle: bodyStyle,
                    paintColor: paintColor,
                    trunkLabel: trunkLabel,
                    berryPack: berryPack,
                    clearBerryPack: berryPack == null,
                  ),
                );
              } else {
                onSave(
                  VehicleProfile(
                    id: 'veh_${DateTime.now().millisecondsSinceEpoch}',
                    name: name,
                    nickname: nickCtrl.text,
                    subtitle: subtitle,
                    bodyStyle: bodyStyle,
                    paintColor: paintColor,
                    trunkLabel: trunkLabel,
                    berryPack: berryPack,
                  ),
                );
              }
              Navigator.pop(ctx);
            },
            child: Text(isEdit ? 'Save Changes' : 'Add'),
          ),
        ],
      ),
    ),
  );
}


/// Browsable preset catalog of 2015 & 2025 sample vehicles.
Future<void> showVehicleTemplatePickerSheet({
  required BuildContext context,
  required ValueChanged<VehicleTemplate> onSelectTemplate,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      maxChildSize: 0.92,
      builder: (ctx, scrollCtrl) => ListView(
        controller: scrollCtrl,
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        children: [
          const SheetGrabber(),
          const SizedBox(height: 14),
          const Text(
            'Sample Vehicle Templates',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          const Text(
            'Pick a starter preset below—all vehicles share the same veh_* Berry Script Contract.',
            style: TextStyle(fontSize: 12, color: Colors.white54),
          ),
          const SizedBox(height: 12),
          ...VehicleProfile.templateCatalog.map(
            (tpl) => ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: paintSwatchColor(tpl.paintColor),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white24),
                ),
                child: Icon(
                  tpl.bodyStyle == VehicleBodyStyle.suv
                      ? Icons.airport_shuttle_outlined
                      : (tpl.bodyStyle == VehicleBodyStyle.truck
                          ? Icons.local_shipping_outlined
                          : Icons.directions_car_outlined),
                  size: 15,
                  color: tpl.paintColor == VehiclePaintColor.superWhite
                      ? Colors.black87
                      : Colors.white,
                ),
              ),
              title: Text(tpl.name, style: const TextStyle(fontWeight: FontWeight.w500)),
              subtitle: Text(
                '${tpl.subtitle} • berry_scripts/${tpl.berryPack}',
                style: const TextStyle(fontSize: 11, color: Colors.white54),
              ),
              trailing: const Icon(Icons.add, size: 18, color: Color(0xFF38BDF8)),
              onTap: () {
                Navigator.pop(ctx);
                onSelectTemplate(tpl);
              },
            ),
          ),
        ],
      ),
    ),
  );
}

/// Removing a car also forgets its WiCAN pairing and walk-up settings, so it
/// is never a single tap.
Future<bool> _confirmRemove(BuildContext context, VehicleProfile v) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (dctx) => AlertDialog(
      title: Text('Remove ${v.displayName}?'),
      content: const Text(
        'Its WiCAN pairing, walk-up settings and battery history are removed from this phone. '
        'The WiCAN itself and its scripts are not changed.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.danger, foregroundColor: Colors.white),
          onPressed: () => Navigator.pop(dctx, true),
          child: const Text('Remove'),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// Asks for a nickname for another car of model [model]. Null = skipped.
Future<String?> promptNickname(BuildContext context, String model) async {
  final ctrl = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (dctx) => AlertDialog(
      title: const Text('Nickname this car?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'You already have a $model. A nickname keeps the two apart on the home screen '
            'and in unlock notifications.',
            style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('nickname_prompt_field'),
            controller: ctrl,
            autofocus: true,
            maxLength: VehicleProfile.maxNicknameLength,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Nickname',
              hintText: 'e.g. Sarah\'s Corolla',
              counterText: '',
            ),
            onSubmitted: (t) => Navigator.pop(dctx, t),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Skip')),
        FilledButton(onPressed: () => Navigator.pop(dctx, ctrl.text), child: const Text('Save')),
      ],
    ),
  );
  return VehicleProfile.cleanNickname(result);
}
