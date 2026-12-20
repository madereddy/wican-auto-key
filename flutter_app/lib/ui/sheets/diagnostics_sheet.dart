import 'package:flutter/material.dart';

Future<void> showDiagnosticsSheet({
  required BuildContext context,
  required bool connected,
  required String? initialJson,
  required List<String> logs,
  required Future<String?> Function(String path) onPingPath,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF141518),
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _DiagnosticsSheetBody(
      connected: connected,
      initialJson: initialJson,
      logs: logs,
      onPingPath: onPingPath,
    ),
  );
}

class _DiagnosticsSheetBody extends StatefulWidget {
  final bool connected;
  final String? initialJson;
  final List<String> logs;
  final Future<String?> Function(String path) onPingPath;

  const _DiagnosticsSheetBody({
    required this.connected,
    required this.initialJson,
    required this.logs,
    required this.onPingPath,
  });

  @override
  State<_DiagnosticsSheetBody> createState() => _DiagnosticsSheetBodyState();
}

class _DiagnosticsSheetBodyState extends State<_DiagnosticsSheetBody> {
  String? _json;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _json = widget.initialJson;
  }

  Future<void> _ping(String path) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final res = await widget.onPingPath(path);
      if (mounted && res != null) {
        setState(() => _json = res);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      maxChildSize: 0.92,
      builder: (ctx, scrollCtrl) => ListView(
        controller: scrollCtrl,
        padding: const EdgeInsets.all(20),
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Diagnostics & BLE Frame Log',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
              if (_loading)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: widget.connected && !_loading ? () => _ping('/api/info') : null,
                child: const Text('GET /api/info'),
              ),
              FilledButton.tonal(
                onPressed: widget.connected && !_loading ? () => _ping('/api/status') : null,
                child: const Text('GET /api/status'),
              ),
              FilledButton.tonal(
                onPressed: widget.connected && !_loading ? () => _ping('/api/scripts') : null,
                child: const Text('GET /api/scripts'),
              ),
              FilledButton.tonal(
                onPressed: widget.connected && !_loading ? () => _ping('/api/autopid/data') : null,
                child: const Text('GET /api/autopid/data'),
              ),
            ],
          ),
          if (_json != null) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(10),
              ),
              child: SelectableText(
                _json!,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
          ],
          const SizedBox(height: 16),
          const Text(
            'Event & BLE Frame Log',
            style: TextStyle(fontSize: 13, color: Colors.white60),
          ),
          const SizedBox(height: 8),
          if (widget.logs.isEmpty)
            const Text('No events logged yet.',
                style: TextStyle(fontSize: 12, color: Colors.white38))
          else
            ...widget.logs.take(30).map(
                  (l) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      l,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: Colors.white70,
                      ),
                    ),
                  ),
                ),
        ],
      ),
    );
  }
}
