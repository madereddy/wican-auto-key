import 'package:flutter/material.dart';

import '../../models/telemetry_models.dart';
import '../../services/accel_timer.dart';

class AccelTimerCard extends StatelessWidget {
  final AccelRunSnapshot run;
  final UnitSystem units;
  final VoidCallback onArmOrReset;
  final bool compact;

  const AccelTimerCard({
    super.key,
    required this.run,
    required this.units,
    required this.onArmOrReset,
    this.compact = false,
  });

  String _fmtSec(Duration? d) {
    if (d == null) return '--.-- s';
    return '${(d.inMilliseconds / 1000.0).toStringAsFixed(2)} s';
  }

  (String, Color) _badge() {
    switch (run.state) {
      case AccelTimerState.waitingForStop:
        return ('STOP TO ARM', Colors.white54);
      case AccelTimerState.armedAtStop:
        return ('ARMED • LAUNCH', const Color(0xFF22C55E));
      case AccelTimerState.running:
        return ('TIMING', const Color(0xFF38BDF8));
      case AccelTimerState.completed:
        return ('COMPLETE', const Color(0xFFF59E0B));
    }
  }

  @override
  Widget build(BuildContext context) {
    final (badgeText, badgeColor) = _badge();
    final mainTime = run.state == AccelTimerState.completed
        ? _fmtSec(run.finalTime)
        : (run.state == AccelTimerState.running ? _fmtSec(run.elapsed) : '0.00 s');

    return Container(
      padding: EdgeInsets.all(compact ? 12 : 14),
      decoration: BoxDecoration(
        color: const Color(0xFF13151C),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: run.state == AccelTimerState.running
              ? const Color.fromRGBO(56, 189, 248, 0.45)
              : const Color(0xFF222530),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.timer_outlined, size: 15, color: Color(0xFF38BDF8)),
              const SizedBox(width: 6),
              Text(
                run.targetLabel(units),
                style: const TextStyle(
                  fontSize: 11,
                  letterSpacing: 1.2,
                  color: Colors.white60,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: badgeColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      badgeText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: badgeColor,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                ),
                onPressed: onArmOrReset,
                child: Text(
                  run.state == AccelTimerState.waitingForStop ? 'Arm' : 'Reset',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 6 : 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    mainTime,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: compact ? 26 : 30,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.8,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${run.splitLabel(units)}: ${_fmtSec(run.splitTime)}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: Colors.white60,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'BEST: ${_fmtSec(run.bestTime)}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF22C55E),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
