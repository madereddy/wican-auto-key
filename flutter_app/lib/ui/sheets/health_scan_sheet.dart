// SPDX-License-Identifier: MPL-2.0
//
// Check-engine codes in plain words, with past scans (services/trouble_codes.dart).
import 'package:flutter/material.dart';

import '../../services/trouble_codes.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';
import 'activity_sheet.dart' show clockTime, dayLabel;

typedef HealthScanResult = ({HealthScanLog log, String? error});

Future<void> showHealthScanSheet({
  required BuildContext context,
  required String vehicleName,
  required HealthScanLog log,

  /// Null when a scan cannot run (not paired, no script pack).
  required Future<HealthScanResult> Function()? onScan,
  String? cannotScan,
  Future<void> Function()? onClear,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      maxChildSize: 0.94,
      builder: (ctx, scroll) => HealthScanSheetBody(
        scrollController: scroll,
        vehicleName: vehicleName,
        initialLog: log,
        onScan: onScan,
        cannotScan: cannotScan,
        onClear: onClear,
      ),
    ),
  );
}

class HealthScanSheetBody extends StatefulWidget {
  final ScrollController? scrollController;
  final String vehicleName;
  final HealthScanLog initialLog;
  final Future<HealthScanResult> Function()? onScan;
  final String? cannotScan;
  final Future<void> Function()? onClear;

  const HealthScanSheetBody({
    super.key,
    this.scrollController,
    required this.vehicleName,
    required this.initialLog,
    required this.onScan,
    this.cannotScan,
    this.onClear,
  });

  @override
  State<HealthScanSheetBody> createState() => _HealthScanSheetBodyState();
}

class _HealthScanSheetBodyState extends State<HealthScanSheetBody> {
  late HealthScanLog _log = widget.initialLog;
  bool _running = false;
  String? _error;

  Future<void> _scan() async {
    setState(() {
      _running = true;
      _error = null;
    });
    final r = await widget.onScan!();
    if (!mounted) return;
    setState(() {
      _running = false;
      _log = r.log;
      _error = r.error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    String when(DateTime t) => '${dayLabel(context, t, now)}, ${clockTime(context, t)}';
    final latest = _log.latest;
    // An ignition-off scan says nothing about the car: keep the last real one.
    final shown = _log.lastAnswered;
    final past = _log.past;

    return ListView(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      children: [
        SheetHeader(
          title: 'Check Engine',
          subtitle: '${widget.vehicleName} · Reads the engine computer\'s codes. '
              'It does not cover ABS or airbag lights and never clears anything.',
        ),
        const SizedBox(height: 16),
        if (latest == null)
          const Text(
            'No scan yet. Turn the ignition on (engine on or off), then scan.',
            style: TextStyle(fontSize: 14, height: 1.4, color: AppColors.textSecondary),
          )
        else ...[
          if (latest.noAnswer)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text(
                'The engine did not answer the scan on ${when(latest.at)}. Turn the ignition on and scan again.',
                style: const TextStyle(fontSize: 13.5, height: 1.4, color: AppColors.amber),
              ),
            ),
          if (shown != null) ...[
            Text(
              shown.headline,
              key: const Key('health_headline'),
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.5,
                color: shown.allCodes.isEmpty && shown.complete ? AppColors.armed : AppColors.amber,
              ),
            ),
            const SizedBox(height: 2),
            Text('Scanned ${when(shown.at)}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
            if (!shown.complete)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Part of the answer was missing, so there may be more codes. Scan again.',
                  style: TextStyle(fontSize: 13, height: 1.35, color: AppColors.amber),
                ),
              ),
            for (final c in shown.stored.codes) _CodeRow(c, 'Confirmed'),
            for (final c in shown.pendingOnly) _CodeRow(c, 'Seen once, not confirmed yet'),
          ],
        ],
        const SizedBox(height: 16),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(_error!, style: const TextStyle(fontSize: 13.5, height: 1.4, color: AppColors.amber)),
          ),
        if (widget.onScan != null)
          FilledButton(
            key: const Key('health_scan_run'),
            onPressed: _running ? null : _scan,
            child: Text(_running ? 'Scanning…' : 'Scan now'),
          )
        else if (widget.cannotScan != null)
          Text(widget.cannotScan!,
              style: const TextStyle(fontSize: 13.5, height: 1.4, color: AppColors.textSecondary)),
        if (past.isNotEmpty) ...[
          const SizedBox(height: 24),
          const Text('Earlier codes, gone in the last scan',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          for (final p in past) _CodeRow(p.code, 'Last seen ${when(p.lastSeen)}', quiet: true),
        ],
        if (!_log.isEmpty && widget.onClear != null)
          Center(
            child: TextButton(
              onPressed: _running
                  ? null
                  : () async {
                      await widget.onClear!();
                      if (mounted) setState(() => _log = const HealthScanLog());
                    },
              child: const Text('Forget saved scans'),
            ),
          ),
      ],
    );
  }
}

class _CodeRow extends StatelessWidget {
  final String code;
  final String note;
  final bool quiet;
  const _CodeRow(this.code, this.note, {this.quiet = false});

  @override
  Widget build(BuildContext context) {
    final urgent = quiet ? null : urgentAdvice(code);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: MediaQuery.textScalerOf(context).scale(66),
            child: Text(code,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: quiet ? AppColors.textSecondary : AppColors.textPrimary,
                )),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(describeTroubleCode(code),
                    style: TextStyle(
                        fontSize: 14, height: 1.3, color: quiet ? AppColors.textSecondary : AppColors.textPrimary)),
                const SizedBox(height: 2),
                Text(note, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                if (urgent != null) ...[
                  const SizedBox(height: 4),
                  Text(urgent, style: const TextStyle(fontSize: 13, height: 1.35, color: AppColors.danger)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
