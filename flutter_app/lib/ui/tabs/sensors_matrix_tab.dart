import 'package:flutter/material.dart';

import '../../models/telemetry_models.dart';
import '../widgets/sparkline_chart.dart';

class SensorsMatrixTab extends StatefulWidget {
  final TelemetrySnapshot? snapshot;
  final UnitSystem units;
  final bool connected;
  final bool isSimulating;
  final bool busy;
  final String? lastDtcReport;
  final VoidCallback onRunHealthScan;
  final VoidCallback onToggleSimulation;

  const SensorsMatrixTab({
    super.key,
    required this.snapshot,
    required this.units,
    required this.connected,
    required this.isSimulating,
    required this.busy,
    required this.lastDtcReport,
    required this.onRunHealthScan,
    required this.onToggleSimulation,
  });

  @override
  State<SensorsMatrixTab> createState() => _SensorsMatrixTabState();
}

class _SensorsMatrixTabState extends State<SensorsMatrixTab> {
  SensorCategory? _selectedCategory;
  String _search = '';

  Color _colorForCategory(SensorCategory c) {
    switch (c) {
      case SensorCategory.thermal:
        return const Color(0xFFF59E0B);
      case SensorCategory.engine:
        return const Color(0xFF38BDF8);
      case SensorCategory.fuelAir:
        return const Color(0xFF22C55E);
      case SensorCategory.electrical:
        return const Color(0xFFA78BFA);
      case SensorCategory.drivetrain:
        return const Color(0xFF60A5FA);
      case SensorCategory.custom:
        return const Color(0xFF94A3B8);
    }
  }

  String _labelForCategory(SensorCategory c) {
    switch (c) {
      case SensorCategory.thermal:
        return 'Thermal';
      case SensorCategory.engine:
        return 'Engine';
      case SensorCategory.fuelAir:
        return 'Fuel & Air';
      case SensorCategory.electrical:
        return 'Electrical';
      case SensorCategory.drivetrain:
        return 'Drive';
      case SensorCategory.custom:
        return 'Custom';
    }
  }

  @override
  Widget build(BuildContext context) {
    // A growable copy: sorting the empty const list (no snapshot yet) throws.
    final allSensors = <SensorReading>[...?widget.snapshot?.sensors.values]
      ..sort((a, b) => a.category.index.compareTo(b.category.index));

    final filtered = allSensors.where((s) {
      if (_selectedCategory != null && s.category != _selectedCategory) {
        return false;
      }
      if (_search.isNotEmpty) {
        final q = _search.toLowerCase();
        return s.label.toLowerCase().contains(q) || s.rawKey.toLowerCase().contains(q);
      }
      return true;
    }).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Live OBD-II Sensors',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
            ),
            Text(
              '${allSensors.length} active',
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: Color(0xFF38BDF8),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // OBD-II Trouble Code Health Scan Card (runs veh_health_check.be)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF13151C),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFF232734)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.health_and_safety_outlined,
                      color: Color(0xFF22C55E), size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Check Engine / DTC Health Scan',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                  ),
                  FilledButton.tonal(
                    onPressed: widget.connected && !widget.busy
                        ? widget.onRunHealthScan
                        : null,
                    child: const Text('Scan DTCs'),
                  ),
                ],
              ),
              if (widget.lastDtcReport != null) ...[
                const SizedBox(height: 8),
                Text(
                  widget.lastDtcReport!,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: Colors.white70,
                  ),
                ),
              ] else
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'Runs veh_health_check on WiCAN PRO to scan stored & pending fault codes.',
                    style: TextStyle(fontSize: 11, color: Colors.white54),
                  ),
                ),
            ],
          ),
        ),

        const SizedBox(height: 12),

        // Search input
        TextField(
          onChanged: (v) => setState(() => _search = v.trim()),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'Filter sensors (coolant, cvt, trim, maf...)',
            prefixIcon: const Icon(Icons.search, size: 18),
            filled: true,
            fillColor: const Color(0xFF13151C),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: Color(0xFF232734)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: Color(0xFF232734)),
            ),
          ),
        ),

        const SizedBox(height: 10),

        // Category Filter Chips
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: const Text('All'),
                  selected: _selectedCategory == null,
                  onSelected: (_) => setState(() => _selectedCategory = null),
                ),
              ),
              ...SensorCategory.values.map(
                (cat) => Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(_labelForCategory(cat)),
                    selected: _selectedCategory == cat,
                    onSelected: (_) => setState(() => _selectedCategory = cat),
                  ),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 12),

        if (filtered.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: const Color(0xFF13151C),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF232734)),
            ),
            child: Column(
              children: [
                const Icon(Icons.sensors_off_outlined, size: 34, color: Colors.white30),
                const SizedBox(height: 10),
                Text(
                  allSensors.isEmpty
                      ? 'No live AutoPID sensors yet.\nEnable AutoPID in WiCAN PRO (or tap Demo Simulator to preview).'
                      : 'No sensors match "$_search".',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13, color: Colors.white54),
                ),
                if (allSensors.isEmpty && !widget.isSimulating) ...[
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: widget.onToggleSimulation,
                    child: const Text('Preview with Drive Simulator'),
                  ),
                ],
              ],
            ),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.24,
            ),
            itemCount: filtered.length,
            itemBuilder: (ctx, idx) {
              final s = filtered[idx];
              final color = _colorForCategory(s.category);
              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF13151C),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFF222530)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white70,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          s.formattedValue(widget.units),
                          style: const TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          s.displayUnit(widget.units),
                          style: const TextStyle(fontSize: 11, color: Colors.white54),
                        ),
                      ],
                    ),
                    const Spacer(),
                    SparklineChart(
                      values: s.historyMetric,
                      color: color,
                      height: 26,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'min ${s.displayMin(widget.units).toStringAsFixed(s.decimals)}',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 9,
                            color: Colors.white38,
                          ),
                        ),
                        Text(
                          'max ${s.displayMax(widget.units).toStringAsFixed(s.decimals)}',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 9,
                            color: Colors.white38,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}
