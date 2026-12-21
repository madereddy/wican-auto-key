// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/vehicle_profile.dart';
import '../../services/vehicle_share_codec.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';

/// Shows a QR code (deep link), share-as-text and copy for a vehicle setup.
/// The payload never contains BLE ids, pairing state or secrets.
Future<void> showShareSetupSheet({
  required BuildContext context,
  required VehicleProfile vehicle,
}) {
  final link = VehicleShareCodec.toLink(vehicle);
  final payload = VehicleShareCodec.encode(vehicle);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SheetGrabber(),
            const SizedBox(height: 16),
            Text('Share ${vehicle.displayName}',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            const Text(
              'Scan with the other phone\'s camera, or send as text. Contains look & '
              'tuning only — no pairing, passwords or keys. Walk-up auto-unlock arrives OFF.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(10),
              color: Colors.white,
              child: QrImageView(
                key: const Key('share_qr'),
                data: link,
                size: 220,
                backgroundColor: Colors.white,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.ios_share, size: 18),
                    label: const Text('Share as text'),
                    onPressed: () => SharePlus.instance.share(ShareParams(
                      text: 'WiCAN Auto-Key setup for ${vehicle.displayName}:\n$link\n\n$payload',
                      subject: 'WiCAN Auto-Key: ${vehicle.displayName}',
                    )),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copy'),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: payload));
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx)
                            .showSnackBar(const SnackBar(content: Text('Setup copied')));
                      }
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

/// Import flow: paste (or pre-filled from a deep link) → preview → confirm.
/// Never imports without the user pressing "Add vehicle".
Future<void> showImportSetupDialog({
  required BuildContext context,
  required Set<String> existingIds,
  required ValueChanged<VehicleProfile> onImport,
  String? initialText,
}) {
  final ctrl = TextEditingController(text: initialText ?? '');
  VehicleSharePreview? preview;
  String? error;

  void parse(StateSetter set) {
    try {
      final p = VehicleShareCodec.decode(ctrl.text, existingIds: existingIds);
      set(() {
        preview = p;
        error = null;
      });
    } on VehicleShareException catch (e) {
      set(() {
        preview = null;
        error = e.message;
      });
    }
  }

  return showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      if (initialText != null && preview == null && error == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (ctx.mounted) parse(set);
        });
      }
      final p = preview?.profile;
      final px = p?.proximity;
      return AlertDialog(
        title: const Text('Import setup'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctrl,
                minLines: 2,
                maxLines: 4,
                onChanged: (_) => set(() {
                  preview = null;
                  error = null;
                }),
                decoration: const InputDecoration(
                  labelText: 'Paste shared setup',
                  hintText: 'wak1:… or wicanautokey://import?p=…',
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(error!,
                      key: const Key('import_error'),
                      style: const TextStyle(color: AppColors.danger, fontSize: 13)),
                ),
              if (p != null && px != null) ...[
                const SizedBox(height: 14),
                Text(p.displayName,
                    key: const Key('import_preview_name'),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                Text(p.subtitle, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                const SizedBox(height: 6),
                Text('Pack: ${preview!.berryPack ?? 'custom / standard veh_* contract'}',
                    style: const TextStyle(fontSize: 12)),
                Text(
                    'Unlock ${px.unlockRssiDbm} dBm • Away ${px.awayRssiDbm} dBm • '
                    '${px.awayCooldownSeconds}s cooldown • ${px.requiredConfirmSamples} samples',
                    key: const Key('import_preview_thresholds'),
                    style: const TextStyle(fontSize: 12)),
                const SizedBox(height: 8),
                const Text(
                  'Walk-up auto-unlock will be OFF. Pair this phone with the WiCAN and '
                  'calibrate before enabling it.',
                  style: TextStyle(fontSize: 12, color: AppColors.amber),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          if (p == null)
            FilledButton(onPressed: () => parse(set), child: const Text('Preview'))
          else
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                onImport(p);
              },
              child: const Text('Add vehicle'),
            ),
        ],
      );
    }),
  );
}
