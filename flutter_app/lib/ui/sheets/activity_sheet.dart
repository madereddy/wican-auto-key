// SPDX-License-Identifier: MPL-2.0
//
// Activity history: what was sent to the car, what did not happen, and why.
import 'package:flutter/material.dart';

import '../../services/activity_log.dart';
import '../theme/app_theme.dart';
import '../widgets/sheet_chrome.dart';

Future<void> showActivitySheet({
  required BuildContext context,
  required String vehicleName,
  required ActivityLog log,
  required Future<void> Function() onClear,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.94,
      builder: (ctx, scroll) => ActivitySheetBody(
        scrollController: scroll,
        vehicleName: vehicleName,
        log: log,
        now: DateTime.now(),
        onClear: () async {
          await onClear();
          if (ctx.mounted) Navigator.of(ctx).pop();
        },
      ),
    ),
  );
}

(IconData, Color) activityLook(ActivityKind k) => switch (k) {
      ActivityKind.lock => (Icons.lock_rounded, AppColors.armed),
      ActivityKind.unlock => (Icons.lock_open_rounded, AppColors.amber),
      ActivityKind.panic => (Icons.campaign_rounded, AppColors.danger),
      ActivityKind.other => (Icons.check_rounded, Colors.white70),
      ActivityKind.notDone => (Icons.block_rounded, AppColors.danger),
      ActivityKind.checkCar => (Icons.help_outline_rounded, AppColors.amber),
      ActivityKind.info => (Icons.info_outline_rounded, AppColors.textSecondary),
    };

/// "6:42 PM", or "18:42" when the phone uses a 24-hour clock.
String clockTime(BuildContext context, DateTime t) => MaterialLocalizations.of(context)
    .formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));

/// "Today" / "Yesterday" / "Fri, Dec 4".
String dayLabel(BuildContext context, DateTime t, DateTime now) {
  final days = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(t.year, t.month, t.day)).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  return MaterialLocalizations.of(context).formatMediumDate(t);
}

class ActivitySheetBody extends StatelessWidget {
  final ScrollController? scrollController;
  final String vehicleName;
  final ActivityLog log;
  final DateTime now;
  final VoidCallback onClear;

  const ActivitySheetBody({
    super.key,
    this.scrollController,
    required this.vehicleName,
    required this.log,
    required this.now,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    String? day;
    for (final e in log.entries) {
      final label = dayLabel(context, e.at, now);
      if (label != day) {
        day = label;
        rows.add(Padding(
          padding: const EdgeInsets.fromLTRB(2, 18, 2, 6),
          child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        ));
      }
      rows.add(ActivityRow(entry: e));
    }
    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      children: [
        SheetHeader(
          title: 'Activity',
          subtitle: '$vehicleName · What was sent, and why something did not happen. '
              'The car does not report its doors back.',
        ),
        if (log.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Text(
              'Nothing yet. Locks, unlocks and walk-ups will show up here, including the ones that were refused.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.4, color: AppColors.textSecondary),
            ),
          ),
        ...rows,
        const SizedBox(height: 14),
        const Text(
          'Kept on this phone only, for up to 60 days.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
        if (!log.isEmpty) Center(child: TextButton(onPressed: onClear, child: const Text('Clear history'))),
      ],
    );
  }
}

class ActivityRow extends StatelessWidget {
  final ActivityEntry entry;
  const ActivityRow({super.key, required this.entry});

  @override
  Widget build(BuildContext context) {
    final (icon, color) = activityLook(entry.kind);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 19, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(entry.title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500)),
                if (entry.detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(entry.detail,
                      style: const TextStyle(fontSize: 12.5, height: 1.35, color: AppColors.textSecondary)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            clockTime(context, entry.at),
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
