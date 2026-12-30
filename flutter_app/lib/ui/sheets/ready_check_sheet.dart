// SPDX-License-Identifier: MPL-2.0
//
// "Is my WiCAN ready?": one tap reads the WiCAN's settings and lists what to
// change (rules: services/ready_check.dart). Read-only.
import 'package:flutter/material.dart';

import '../../services/ready_check.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';

typedef ReadyCheckResult = ({ReadyReport? report, String? error});

Future<void> showReadyCheckSheet({
  required BuildContext context,
  required String vehicleName,
  required bool paired,
  required Future<ReadyCheckResult> Function() onCheck,
  VoidCallback? onInstallScripts,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      maxChildSize: 0.94,
      builder: (ctx, scroll) => ReadyCheckSheetBody(
        scrollController: scroll,
        vehicleName: vehicleName,
        paired: paired,
        onCheck: onCheck,
        onInstallScripts: onInstallScripts == null
            ? null
            : () {
                Navigator.pop(ctx);
                onInstallScripts();
              },
      ),
    ),
  );
}

class ReadyCheckSheetBody extends StatefulWidget {
  final ScrollController? scrollController;
  final String vehicleName;
  final bool paired;
  final Future<ReadyCheckResult> Function() onCheck;
  final VoidCallback? onInstallScripts;

  const ReadyCheckSheetBody({
    super.key,
    this.scrollController,
    required this.vehicleName,
    required this.paired,
    required this.onCheck,
    this.onInstallScripts,
  });

  @override
  State<ReadyCheckSheetBody> createState() => _ReadyCheckSheetBodyState();
}

class _ReadyCheckSheetBodyState extends State<ReadyCheckSheetBody> {
  bool _running = false;
  ReadyCheckResult? _result;

  Future<void> _check() async {
    setState(() => _running = true);
    final r = await widget.onCheck();
    if (!mounted) return;
    setState(() {
      _running = false;
      _result = r;
    });
  }

  @override
  Widget build(BuildContext context) {
    final report = _result?.report;
    final error = _result?.error;
    return ListView(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      children: [
        SheetHeader(
          title: 'Is my WiCAN ready?',
          subtitle: '${widget.vehicleName} · Reads the WiCAN\'s settings and says what to change. '
              'It changes nothing and sends nothing to the car.',
        ),
        const SizedBox(height: 16),
        if (report != null) ...[
          Text(
            report.headline,
            key: const Key('ready_headline'),
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.5,
              color: report.ready ? AppColors.armed : AppColors.amber,
            ),
          ),
          const SizedBox(height: 8),
          for (final i in report.items) _ItemRow(i),
          if (report.canInstallScripts && widget.onInstallScripts != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('ready_install_scripts'),
                onPressed: _running ? null : widget.onInstallScripts,
                child: const Text('Install Scripts'),
              ),
            ),
          const SizedBox(height: 10),
        ],
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(error,
                key: const Key('ready_error'),
                style: const TextStyle(fontSize: 13.5, height: 1.4, color: AppColors.amber)),
          ),
        if (!widget.paired)
          const Text(
            'Pair this car\'s WiCAN first (Setup, WiCAN Adapter).',
            style: TextStyle(fontSize: 13.5, height: 1.4, color: AppColors.textSecondary),
          )
        else
          FilledButton(
            key: const Key('ready_check_run'),
            onPressed: _running ? null : _check,
            child: Text(_running
                ? 'Checking…'
                : _result == null
                    ? 'Check now'
                    : 'Check again'),
          ),
      ],
    );
  }
}

class _ItemRow extends StatelessWidget {
  final ReadyItem item;
  const _ItemRow(this.item);

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (item.level) {
      ReadyLevel.ok => (Icons.check_circle_rounded, AppColors.armed),
      ReadyLevel.warn => (Icons.info_outline_rounded, AppColors.link),
      ReadyLevel.fix => (Icons.error_rounded, AppColors.amber),
      ReadyLevel.unknown => (Icons.help_outline_rounded, AppColors.textSecondary),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                const SizedBox(height: 2),
                Text(item.detail,
                    style: const TextStyle(fontSize: 13, height: 1.35, color: AppColors.textSecondary)),
                if (item.fix.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(item.fix, style: const TextStyle(fontSize: 13, height: 1.35)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
