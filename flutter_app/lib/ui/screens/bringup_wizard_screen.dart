// SPDX-License-Identifier: MPL-2.0
//
// First-time-at-the-car checklist (bring-up wizard). Walks through the pack's
// probes in order, runs each one, reads its output, records what the user saw,
// and builds one report to paste into an issue or a chat.
//
// Safety: a step's condition must be confirmed every time before it runs (it
// is never remembered), and once a `stopOnFail` step has failed every later
// step that can move something on the car stays locked.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../services/bringup/bringup_plan.dart';
import '../../services/bringup/bringup_session.dart';
import '../theme/app_theme.dart';

class BringupRunOutcome {
  final int httpStatus;
  final String output;

  /// Set when the app refused to run the script (not connected, gated, ...).
  final String? notRunReason;

  const BringupRunOutcome({this.httpStatus = 0, this.output = '', this.notRunReason});
}

typedef BringupScriptRunner = Future<BringupRunOutcome> Function(String script, {required bool readOnlyProbe});
/// Reads the 12 V battery. `notRunReason` is set when nothing was read.
typedef BringupBatteryReader = Future<({double? volts, String? notRunReason})> Function();

class BringupWizardScreen extends StatefulWidget {
  final String vehicleName;
  final BringupPlan plan;
  final BringupSession initialSession;
  final BringupScriptRunner runScript;
  final BringupBatteryReader readBattery;
  final ValueChanged<BringupSession> onSessionChanged;

  /// Opens "Is my WiCAN ready?", offered on the WiCAN settings step.
  final VoidCallback? onReadyCheck;
  final String? appVersion;

  const BringupWizardScreen({
    super.key,
    required this.vehicleName,
    required this.plan,
    required this.initialSession,
    required this.runScript,
    required this.readBattery,
    required this.onSessionChanged,
    this.onReadyCheck,
    this.appVersion,
  });

  @override
  State<BringupWizardScreen> createState() => _BringupWizardScreenState();
}

class _BringupWizardScreenState extends State<BringupWizardScreen> {
  late BringupSession _session = widget.initialSession;
  final Set<String> _confirmed = {};
  String? _expanded;
  String? _running;

  BringupPlan get _plan => widget.plan;

  @override
  void initState() {
    super.initState();
    _expanded = _plan.steps
        .firstWhere((s) => _session.recordOf(s.id).verdict == StepVerdict.pending,
            orElse: () => _plan.steps.first)
        .id;
  }

  void _update(String stepId, StepRecord record) {
    setState(() => _session = _session.withRecord(stepId, record));
    widget.onSessionChanged(_session);
  }

  void _advanceFrom(BringupStep step) {
    final r = _session.recordOf(step.id);
    if (r.verdict == StepVerdict.pass || r.verdict == StepVerdict.skipped) {
      final i = _plan.steps.indexOf(step);
      if (i >= 0 && i + 1 < _plan.steps.length) setState(() => _expanded = _plan.steps[i + 1].id);
    }
  }

  Future<void> _run(BringupStep step) async {
    setState(() => _running = step.id);
    // A condition holds for one run only.
    _confirmed.remove(step.id);
    try {
      final prev = _session.recordOf(step.id);
      StepCheck check;
      String output;
      if (step.kind == StepKind.battery) {
        final read = await widget.readBattery();
        if (read.notRunReason != null) {
          _snack(read.notRunReason!);
          return;
        }
        final v = read.volts;
        check = batteryRule(v, step);
        output = v == null ? '' : '${v.toStringAsFixed(2)} V';
      } else {
        final outputs = <String>[];
        var status = 200;
        for (final script in [step.script!, ...step.moreScripts]) {
          final res = await widget.runScript(script, readOnlyProbe: step.readOnlyProbe);
          if (res.notRunReason != null) {
            _snack(res.notRunReason!);
            return; // an incomplete step is not saved
          }
          outputs.add(res.output);
          status = res.httpStatus;
          if (status < 200 || status >= 300 || res.output.contains('BLOCKED')) break;
        }
        output = outputs.join('\n');
        check = step.check(output, status, (id) => _session.recordOf(id).output) ??
            (status >= 200 && status < 300
                ? const StepCheck(StepVerdict.pass, 'Ran.')
                : StepCheck(StepVerdict.fail, 'The run failed (HTTP $status).'));
      }
      final verdict = combineVerdict(check.verdict, null, hasObservation: step.observation != null);
      _update(
        step.id,
        prev.copyWith(
          verdict: verdict,
          ruleVerdict: check.verdict,
          summary: check.summary,
          output: output,
          clearObserved: true,
          at: DateTime.now(),
        ),
      );
      _advanceFrom(step);
    } catch (e) {
      _snack('Failed: $e');
    } finally {
      if (mounted) setState(() => _running = null);
    }
  }

  void _observe(BringupStep step, bool yes) {
    final r = _session.recordOf(step.id);
    final verdict = combineVerdict(r.ruleVerdict, yes, hasObservation: true);
    _update(step.id, r.copyWith(verdict: verdict, observed: yes, at: r.at ?? DateTime.now()));
    _advanceFrom(step);
  }

  void _skip(BringupStep step) {
    final r = _session.recordOf(step.id);
    _update(step.id, r.copyWith(verdict: StepVerdict.skipped, at: DateTime.now()));
    _advanceFrom(step);
  }

  String _report() => buildBringupReport(
        plan: _plan,
        session: _session,
        vehicleName: widget.vehicleName,
        appVersion: widget.appVersion,
      );

  Future<void> _copyReport() async {
    await Clipboard.setData(ClipboardData(text: _report()));
    _snack('Report copied. Paste it into an issue or a chat.');
  }

  Future<void> _shareReport() => SharePlus.instance.share(ShareParams(text: _report(), subject: _plan.title));

  Future<void> _reset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Start over?'),
        content: const Text('Clears every step\'s result, output and notes for this car.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _session = BringupSession(vehicleId: _session.vehicleId, packId: _session.packId);
      _confirmed.clear();
      _expanded = _plan.steps.first.id;
    });
    widget.onSessionChanged(_session);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final done = _session.doneCount(_plan);
    final stop = _session.blockingFailure(_plan);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.black,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Bring-Up Checklist',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            Text(widget.vehicleName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white54)),
          ],
        ),
        actions: [
          IconButton(
            key: const ValueKey('copy_report'),
            tooltip: 'Copy report',
            icon: const Icon(Icons.copy_all_rounded),
            onPressed: _copyReport,
          ),
          IconButton(
            key: const ValueKey('share_report'),
            tooltip: 'Share report',
            icon: const Icon(Icons.ios_share_rounded),
            onPressed: _shareReport,
          ),
          IconButton(
            tooltip: 'Start over',
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: _reset,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Text(_plan.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(_plan.intro, style: const TextStyle(color: AppColors.textSecondary)),
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: _plan.steps.isEmpty ? 0 : done / _plan.steps.length,
            minHeight: 4,
            borderRadius: BorderRadius.circular(4),
          ),
          const SizedBox(height: 6),
          Text('$done of ${_plan.steps.length} steps done',
              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          if (stop != null) ...[
            const SizedBox(height: 12),
            _Banner(
              key: const ValueKey('stop_banner'),
              color: AppColors.danger,
              icon: Icons.block_rounded,
              text: 'Stopped at "${stop.title}". Steps that can move the car stay locked until it passes. '
                  'Copy the report and send it in.',
            ),
          ],
          const SizedBox(height: 12),
          for (var i = 0; i < _plan.steps.length; i++) _stepCard(i, _plan.steps[i]),
        ],
      ),
    );
  }

  Widget _stepCard(int index, BringupStep step) {
    final r = _session.recordOf(step.id);
    final open = _expanded == step.id;
    final lock = _session.lockReason(_plan, step);
    final running = _running == step.id;
    final canRun = step.kind != StepKind.manual &&
        lock == null &&
        _running == null &&
        (step.precondition == null || _confirmed.contains(step.id));
    final askObservation = step.observation != null &&
        (step.kind == StepKind.manual || r.ruleVerdict != null);

    return Card(
      key: ValueKey('step_${step.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            onTap: () => setState(() => _expanded = open ? null : step.id),
            leading: _VerdictIcon(r.verdict, index + 1),
            title: Text(step.title),
            subtitle: Text(
              r.summary.isNotEmpty ? r.summary : step.why,
              maxLines: open ? 6 : 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            trailing: Icon(open ? Icons.expand_less : Icons.expand_more),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (r.summary.isNotEmpty) ...[
                    Text(step.why, style: const TextStyle(fontSize: 12, color: AppColors.textTertiary)),
                    const SizedBox(height: 8),
                  ],
                  for (final line in step.instructions)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('• $line', style: const TextStyle(fontSize: 13)),
                    ),
                  if (step.id == 'settings' && widget.onReadyCheck != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: OutlinedButton(
                        key: const ValueKey('ready_check'),
                        onPressed: _running == null ? widget.onReadyCheck : null,
                        child: const Text('Is my WiCAN ready?'),
                      ),
                    ),
                  if (step.computerNote != null) ...[
                    const SizedBox(height: 6),
                    _Banner(color: AppColors.link, icon: Icons.computer_rounded, text: step.computerNote!),
                  ],
                  if (step.actuates) ...[
                    const SizedBox(height: 6),
                    const _Banner(
                      color: AppColors.amber,
                      icon: Icons.warning_amber_rounded,
                      text: 'This step runs a script that can move something on the car if the check is wrong. '
                          'Stand by the car with the key fob.',
                    ),
                  ],
                  if (lock != null) ...[
                    const SizedBox(height: 6),
                    _Banner(color: AppColors.danger, icon: Icons.lock_rounded, text: lock),
                  ],
                  if (step.precondition != null && step.kind != StepKind.manual)
                    CheckboxListTile(
                      key: ValueKey('confirm_${step.id}'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      dense: true,
                      value: _confirmed.contains(step.id),
                      onChanged: lock != null
                          ? null
                          : (v) => setState(() => v == true ? _confirmed.add(step.id) : _confirmed.remove(step.id)),
                      title: Text('Confirmed: ${step.precondition}'),
                    ),
                  if (step.kind != StepKind.manual)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: FilledButton.icon(
                        key: ValueKey('run_${step.id}'),
                        onPressed: canRun ? () => _run(step) : null,
                        icon: running
                            ? const SizedBox(
                                width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : Icon(step.kind == StepKind.battery
                                ? Icons.battery_charging_full_rounded
                                : Icons.play_arrow_rounded),
                        label: Text(step.kind == StepKind.battery
                            ? 'Read 12 V'
                            : (r.at == null ? 'Run ${step.script}' : 'Run ${step.script} again')),
                      ),
                    ),
                  if (r.output.trim().isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceHigh,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: SelectableText(
                        r.output.trim(),
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                      ),
                    ),
                  ],
                  if (askObservation) ...[
                    const SizedBox(height: 10),
                    Text(step.observation!, style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        _ChoiceButton(
                          key: ValueKey('yes_${step.id}'),
                          label: 'Yes',
                          selected: r.observed == true,
                          onPressed: () => _observe(step, true),
                        ),
                        const SizedBox(width: 8),
                        _ChoiceButton(
                          key: ValueKey('no_${step.id}'),
                          label: 'No',
                          selected: r.observed == false,
                          onPressed: () => _observe(step, false),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  _NotesField(
                    key: ValueKey('notes_${step.id}'),
                    initial: r.notes,
                    onChanged: (t) => _update(step.id, _session.recordOf(step.id).copyWith(notes: t)),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: ValueKey('skip_${step.id}'),
                      onPressed: _running == null ? () => _skip(step) : null,
                      child: const Text('Skip this step'),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _VerdictIcon extends StatelessWidget {
  final StepVerdict verdict;
  final int number;
  const _VerdictIcon(this.verdict, this.number);

  @override
  Widget build(BuildContext context) {
    switch (verdict) {
      case StepVerdict.pass:
        return const Icon(Icons.check_circle_rounded, color: AppColors.armed);
      case StepVerdict.warn:
        return const Icon(Icons.error_outline_rounded, color: AppColors.amber);
      case StepVerdict.fail:
        return const Icon(Icons.cancel_rounded, color: AppColors.danger);
      case StepVerdict.skipped:
        return const Icon(Icons.remove_circle_outline_rounded, color: AppColors.textTertiary);
      case StepVerdict.pending:
        return CircleAvatar(
          radius: 12,
          backgroundColor: AppColors.surfaceHigh,
          child: Text('$number', style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        );
    }
  }
}

class _Banner extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String text;
  const _Banner({super.key, required this.color, required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 12))),
          ],
        ),
      );
}

class _ChoiceButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onPressed;
  const _ChoiceButton({super.key, required this.label, required this.selected, required this.onPressed});

  @override
  Widget build(BuildContext context) => selected
      ? FilledButton(onPressed: onPressed, child: Text(label))
      : OutlinedButton(onPressed: onPressed, child: Text(label));
}

class _NotesField extends StatefulWidget {
  final String initial;
  final ValueChanged<String> onChanged;
  const _NotesField({super.key, required this.initial, required this.onChanged});

  @override
  State<_NotesField> createState() => _NotesFieldState();
}

class _NotesFieldState extends State<_NotesField> {
  late final TextEditingController _c = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _c,
        onChanged: widget.onChanged,
        minLines: 1,
        maxLines: 4,
        style: const TextStyle(fontSize: 13),
        decoration: const InputDecoration(
          isDense: true,
          labelText: 'Notes (what you saw, timings, BYTE/BIT, ...)',
          border: OutlineInputBorder(),
        ),
      );
}
