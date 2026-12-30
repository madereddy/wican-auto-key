// SPDX-License-Identifier: MPL-2.0
//
// Setup > Install Scripts: compares the WiCAN's scripts with the ones in the
// app, shows what would change, and installs after a tap
// (services/script_installer.dart).
import 'package:flutter/material.dart';

import '../../services/script_installer.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';

typedef CompareResult = ({InstallPlan? plan, String? error});

Future<void> showInstallScriptsSheet({
  required BuildContext context,
  required String vehicleName,
  String? cannotInstall,
  required Future<CompareResult> Function() onCompare,
  required Future<InstallResult> Function(InstallPlan plan, void Function(int done, int total) onProgress) onInstall,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.94,
      builder: (ctx, scroll) => InstallScriptsSheetBody(
        scrollController: scroll,
        vehicleName: vehicleName,
        cannotInstall: cannotInstall,
        onCompare: onCompare,
        onInstall: onInstall,
      ),
    ),
  );
}

class InstallScriptsSheetBody extends StatefulWidget {
  final ScrollController? scrollController;
  final String vehicleName;

  /// Why this car's scripts cannot be installed now; null when they can.
  final String? cannotInstall;
  final Future<CompareResult> Function() onCompare;
  final Future<InstallResult> Function(InstallPlan plan, void Function(int done, int total) onProgress) onInstall;

  const InstallScriptsSheetBody({
    super.key,
    this.scrollController,
    required this.vehicleName,
    this.cannotInstall,
    required this.onCompare,
    required this.onInstall,
  });

  @override
  State<InstallScriptsSheetBody> createState() => _InstallScriptsSheetBodyState();
}

class _InstallScriptsSheetBodyState extends State<InstallScriptsSheetBody> {
  bool _comparing = false;
  bool _installing = false;
  (int, int)? _progress;
  InstallPlan? _plan;
  InstallResult? _result;
  String? _error;

  Future<void> _compare() async {
    setState(() {
      _comparing = true;
      _plan = null;
      _result = null;
      _error = null;
    });
    final r = await widget.onCompare();
    if (!mounted) return;
    setState(() {
      _comparing = false;
      _plan = r.plan;
      _error = r.error;
    });
  }

  Future<void> _install(InstallPlan plan) async {
    setState(() {
      _installing = true;
      _progress = null;
    });
    final r = await widget.onInstall(plan, (done, total) {
      if (mounted) setState(() => _progress = (done, total));
    });
    if (!mounted) return;
    setState(() {
      _installing = false;
      _plan = null; // out of date now: compare again
      _result = r;
    });
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final result = _result;
    return ListView(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      children: [
        SheetHeader(
          title: 'Install Scripts',
          subtitle: '${widget.vehicleName} · Puts this car\'s scripts on its WiCAN over Bluetooth. '
              'Nothing is sent to the car, and no WiCAN setting changes.',
        ),
        const SizedBox(height: 16),
        if (widget.cannotInstall != null)
          _text(widget.cannotInstall!, color: AppColors.textSecondary)
        else ...[
          if (_error != null) _text(_error!, key: 'install_error', color: AppColors.amber),
          if (result != null)
            _text(result.message, key: 'install_result', color: result.ok ? AppColors.armed : AppColors.amber),
          if (result != null && result.ok)
            _text('Walk-up is off for this car. Do the Bring-Up Checklist, then turn it on again.'),
          if (plan != null) ..._planRows(plan),
          if (_installing) ...[
            LinearProgressIndicator(
                value: _progress == null || _progress!.$2 == 0 ? null : _progress!.$1 / _progress!.$2),
            const SizedBox(height: 10),
            _text(_progress == null
                ? 'Checking that this WiCAN can run them…'
                : 'Installing: ${_progress!.$1} of ${_progress!.$2}. Stay near the car and keep the app open.'),
          ] else if (plan != null && !plan.upToDate)
            FilledButton(
              key: const Key('install_run'),
              onPressed: () => _install(plan),
              child: Text(plan.otherPack != null
                  ? 'Replace with ${widget.vehicleName} scripts'
                  : 'Install ${plan.toWrite.length} script${plan.toWrite.length == 1 ? '' : 's'}'),
            )
          else
            FilledButton(
              key: const Key('install_compare'),
              onPressed: _comparing ? null : _compare,
              child: Text(_comparing
                  ? 'Reading the WiCAN…'
                  : plan == null && result == null && _error == null
                      ? 'Compare with the WiCAN'
                      : 'Compare again'),
            ),
        ],
      ],
    );
  }

  List<Widget> _planRows(InstallPlan plan) {
    final names = plan.states.keys.toList()..sort();
    final replaces = plan.states.containsValue(ScriptState.different);
    return [
      if (plan.otherPack != null)
        _text(
          'This WiCAN holds another car\'s scripts (${plan.otherPack}). Continue only if it is plugged into '
          '${widget.vehicleName}.',
          key: 'install_other_car',
          color: AppColors.danger,
        ),
      if (plan.upToDate) _text('All scripts are up to date.', key: 'install_up_to_date', color: AppColors.armed),
      if (!plan.upToDate && !_installing) ...[
        if (replaces && plan.otherPack == null)
          _text('Scripts marked "different" will be replaced. If you edited one on the WiCAN, that edit is lost.'),
        _text('Installing turns walk-up off for this car until you repeat the driveway test.'),
      ],
      if (plan.scriptingOff)
        _text('Scripting is off on this WiCAN, so no button works yet. On its web page open Scripts, Settings, '
            'turn Enabled on and press Submit.', key: 'install_scripting_off', color: AppColors.amber),
      for (final n in names) _ScriptRow(n, plan.states[n]!),
      const SizedBox(height: 14),
    ];
  }

  Widget _text(String s, {String? key, Color? color}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(s,
            key: key == null ? null : Key(key),
            style: TextStyle(fontSize: 13.5, height: 1.4, color: color ?? AppColors.textSecondary)),
      );
}

class _ScriptRow extends StatelessWidget {
  final String name;
  final ScriptState state;
  const _ScriptRow(this.name, this.state);

  @override
  Widget build(BuildContext context) {
    final (label, icon, color) = switch (state) {
      ScriptState.missing => ('New', Icons.add_circle_outline_rounded, AppColors.link),
      ScriptState.different => ('Different', Icons.change_circle_outlined, AppColors.amber),
      ScriptState.same => ('Up to date', Icons.check_circle_rounded, AppColors.armed),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(name, style: const TextStyle(fontSize: 13.5))),
          const SizedBox(width: 8),
          Text(label, style: TextStyle(fontSize: 12.5, color: color)),
        ],
      ),
    );
  }
}
