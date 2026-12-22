// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:file_selector/file_selector.dart' show openFile;
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/vehicle_profile.dart';
import '../../services/app_backup.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';

/// Hands the backup file to the phone's share sheet (Drive, Files, email…).
Future<void> _shareFile(AppBackup backup) => SharePlus.instance.share(ShareParams(
      files: [XFile.fromData(utf8.encode(backup.encode()), mimeType: 'application/json')],
      fileNameOverrides: [backup.fileName],
      subject: 'WiCAN Auto-Key backup',
    ));

/// The text of a file the user picks, or null when they back out.
Future<String?> _pickFile() async {
  final file = await openFile();
  if (file == null) return null;
  if (await file.length() > AppBackup.maxBytes) {
    throw const BackupException('That file is too large to be a backup.');
  }
  try {
    return await file.readAsString();
  } on FormatException {
    throw const BackupException("That file isn't a WiCAN Auto-Key backup.");
  }
}

/// Save everything to a file, or bring it back. [onRestore] runs only after
/// the user has seen what will change and pressed Restore.
Future<void> showBackupSheet({
  required BuildContext context,
  required Future<AppBackup> Function() onCreate,
  required List<VehicleProfile> Function() currentCars,
  required Future<void> Function(RestorePlan plan) onRestore,
  Future<void> Function(AppBackup backup) share = _shareFile,
  Future<String?> Function() pick = _pickFile,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _BackupSheet(
      onCreate: onCreate,
      currentCars: currentCars,
      onRestore: onRestore,
      share: share,
      pick: pick,
    ),
  );
}

class _BackupSheet extends StatefulWidget {
  final Future<AppBackup> Function() onCreate;
  final List<VehicleProfile> Function() currentCars;
  final Future<void> Function(RestorePlan plan) onRestore;
  final Future<void> Function(AppBackup backup) share;
  final Future<String?> Function() pick;

  const _BackupSheet({
    required this.onCreate,
    required this.currentCars,
    required this.onRestore,
    required this.share,
    required this.pick,
  });

  @override
  State<_BackupSheet> createState() => _BackupSheetState();
}

class _BackupSheetState extends State<_BackupSheet> {
  bool _busy = false;
  String? _error;
  RestorePlan? _plan;

  Future<void> _guard(String failed, Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } on BackupException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = failed;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _save() => _guard('The backup could not be saved.', () async {
        await widget.share(await widget.onCreate());
      });

  Future<void> _choose() => _guard('That file could not be opened.', () async {
        final text = await widget.pick();
        if (text != null) _plan = RestorePlan.of(AppBackup.decode(text), widget.currentCars());
      });

  Future<void> _restore() => _guard('The backup could not be restored.', () async {
        await widget.onRestore(_plan!);
        if (mounted) Navigator.of(context).pop();
      });

  static String _names(List<VehicleProfile> cars) => cars.map((v) => v.displayName).join(', ');

  @override
  Widget build(BuildContext context) {
    const body = TextStyle(fontSize: 14, color: AppColors.textSecondary, height: 1.4);
    final plan = _plan;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(title: plan == null ? 'Backup & Restore' : 'Restore this backup?'),
            const SizedBox(height: 14),
            if (plan == null) ...[
              const Text(
                'A backup keeps your cars, walk-up calibration, settings, history and '
                'bring-up results. Save the file somewhere other than this phone.',
                style: body,
              ),
              const SizedBox(height: 10),
              const Text(
                'It holds no PIN, password or pairing. After a restore you pair each WiCAN '
                'again, repeat the driveway test and turn walk-up back on.',
                style: body,
              ),
            ] else ...[
              Text(
                'Saved ${MaterialLocalizations.of(context).formatMediumDate(plan.backup.createdAt.toLocal())}. '
                'Your settings are replaced, and history is added to what is here.',
                style: body,
              ),
              if (plan.restored.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('From the backup: ${_names(plan.restored)}. Pair each one again; walk-up starts off.',
                    style: body),
              ],
              if (plan.kept.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('Staying as they are on this phone: ${_names(plan.kept)}.', style: body),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, key: const Key('backup_error'), style: const TextStyle(color: AppColors.amber)),
            ],
            const SizedBox(height: 18),
            if (plan == null) ...[
              FilledButton(
                key: const Key('backup_save'),
                onPressed: _busy ? null : _save,
                child: const Text('Save a backup'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                key: const Key('backup_choose'),
                onPressed: _busy ? null : _choose,
                child: const Text('Restore from a file'),
              ),
            ] else ...[
              FilledButton(
                key: const Key('backup_restore'),
                onPressed: _busy ? null : _restore,
                child: const Text('Restore'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: _busy ? null : () => setState(() => _plan = null),
                child: const Text('Cancel'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
