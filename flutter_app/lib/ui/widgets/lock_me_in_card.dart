import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Big, high-contrast "Lock me in" prompt shown right after the doors were
/// unlocked, so locking takes one tap once she is in the seat (no hunting for
/// the small lock control in the dark).
///
/// It reflects the last command the app sent; the WiCAN has no door sensor.
class LockMeInCard extends StatelessWidget {
  final String vehicleName;
  final DateTime unlockedAt;
  final bool busy;
  final bool walkAwayRelockOn;
  final VoidCallback? onLock;
  final VoidCallback onDismiss;

  const LockMeInCard({
    super.key,
    required this.vehicleName,
    required this.unlockedAt,
    required this.onLock,
    required this.onDismiss,
    this.busy = false,
    this.walkAwayRelockOn = false,
  });

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: '$vehicleName unlocked. Lock me in.',
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 14),
        decoration: BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(AppRadii.card),
          border: Border.all(color: AppColors.amber.withValues(alpha: 0.6)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.lock_open_rounded, color: AppColors.amber, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$vehicleName unlocked at ${_hhmm(unlockedAt)}',
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Hide',
                  visualDensity: VisualDensity.compact,
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close_rounded, size: 18, color: AppColors.textSecondary),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 28, right: 8, bottom: 10),
              child: Text(
                walkAwayRelockOn
                    ? 'Get in, then lock. If you walk away instead, it relocks by itself.'
                    : 'Get in, then lock.',
                style: const TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.icon(
                key: const ValueKey('lock_me_in_button'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
                onPressed: busy ? null : onLock,
                icon: busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.lock_rounded),
                label: const Text('Lock me in'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
