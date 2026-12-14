import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/haptics.dart';
import '../../data/services/diagnostics_service.dart';
import '../../data/services/supabase_service.dart';

/// The diagnostics viewer — every captured error, in detail, with
/// send-now / share / clear. The dev team's window into the device.
class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key});

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  List<Map<String, Object?>> _rows = [];
  bool _loading = true;
  bool _sending = false;
  List<Map<String, dynamic>> _insights = [];
  bool _insightsFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadInsights();
  }

  /// Scan analytics — computed IN SUPABASE from the pushed scan logs
  /// (Sir Kiddow, 2026-12-14).
  Future<void> _loadInsights() async {
    try {
      final data = await SupabaseService.client
          .rpc('get_scan_analytics', params: {'p_days': 7});
      if (!mounted) return;
      setState(() {
        _insights = [
          for (final row in (data as List? ?? const []))
            if (row is Map) Map<String, dynamic>.from(row),
        ];
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _insightsFailed = true);
    }
  }

  Future<void> _load() async {
    final rows = await DiagnosticsService.list();
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _loading = false;
    });
  }

  Future<void> _sendNow() async {
    AppHaptics.medium();
    setState(() => _sending = true);
    await DiagnosticsService.flush();
    if (!mounted) return;
    setState(() => _sending = false);
    AppHaptics.success();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Diagnostics sent to the cloud')),
    );
  }

  Future<void> _share() async {
    AppHaptics.medium();
    final buffer = StringBuffer('Dispatch Diary diagnostics\n\n');
    for (final row in _rows) {
      buffer.writeln(
        '[${_formatAt(row['at'] as int?)}] ${row['severity']} '
        '${row['source'] ?? ''}: ${row['message']}',
      );
      if (row['stack'] != null) buffer.writeln(row['stack']);
      buffer.writeln();
    }
    await SharePlus.instance.share(ShareParams(text: buffer.toString()));
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear diagnostics?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('KEEP'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('CLEAR'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await DiagnosticsService.clear();
    await _load();
  }

  String _formatAt(int? at) {
    if (at == null) return '?';
    final t = DateTime.fromMillisecondsSinceEpoch(at);
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    final s = t.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  Color _severityColor(String? severity) {
    switch (severity) {
      case 'fatal':
        return AppColors.error;
      case 'error':
        return AppColors.error;
      case 'warning':
        return AppColors.warning;
      default:
        return AppColors.textMuted;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Diagnostics'),
        actions: [
          IconButton(
            tooltip: 'Share',
            icon: const Icon(Icons.ios_share_rounded),
            onPressed: _rows.isEmpty ? null : _share,
          ),
          IconButton(
            tooltip: 'Send to cloud',
            icon: _sending
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.cloud_upload_rounded),
            onPressed: _sending ? null : _sendNow,
          ),
          IconButton(
            tooltip: 'Clear',
            icon: const Icon(Icons.delete_sweep_rounded),
            onPressed: _rows.isEmpty ? null : _clear,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _InsightsSection(
                  insights: _insights,
                  failed: _insightsFailed,
                ),
                Expanded(
                  child: _rows.isEmpty
              ? Center(
                  child: Text(
                    'No errors captured.\n'
                    'Unhandled failures and recorded events land here '
                    'with full detail.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppColors.dynamicTextMuted(context),
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: _rows.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final row = _rows[index];
                    return ExpansionTile(
                      tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                      leading: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: _severityColor(row['severity'] as String?),
                          shape: BoxShape.circle,
                        ),
                      ),
                      title: Text(
                        '${row['message']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                      subtitle: Text(
                        '${_formatAt(row['at'] as int?)} · '
                        '${row['severity']} · ${row['source'] ?? 'unknown'}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: SelectableText(
                              [
                                if (row['stack'] != null) row['stack']!,
                                if (row['context'] != null)
                                  'context: ${row['context']}',
                              ].join('\n\n'),
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11,
                                color: AppColors.dynamicTextSecondary(context),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
                ),
              ],
            ),
    );
  }
}

/// Scan analytics straight from Supabase (computed there, not on the
/// device — Sir Kiddow, 2026-12-14): per truck, the commits,
/// connection failures and duplicate scans over the last 7 days.
class _InsightsSection extends StatelessWidget {
  const _InsightsSection({required this.insights, required this.failed});

  final List<Map<String, dynamic>> insights;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.dynamicSurfaceRaised(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.dynamicBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.insights_rounded,
                  size: 16, color: AppColors.infoStrong(context)),
              const SizedBox(width: 6),
              const Text(
                'SCAN INSIGHTS · 7 DAYS',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (failed)
            Text(
              'Insights unavailable — check the cloud connection.',
              style: TextStyle(
                fontSize: 11.5,
                color: AppColors.dynamicTextMuted(context),
              ),
            )
          else if (insights.isEmpty)
            Text(
              'No scan data in the cloud yet.',
              style: TextStyle(
                fontSize: 11.5,
                color: AppColors.dynamicTextMuted(context),
              ),
            )
          else
            for (final row in insights.take(12)) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    SizedBox(
                      width: 52,
                      child: Text(
                        row['day']?.toString() ?? '—',
                        style: TextStyle(
                          fontSize: 10,
                          fontFamily: 'monospace',
                          color: AppColors.dynamicTextMuted(context),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        row['registration']?.toString().isNotEmpty == true
                            ? row['registration']!.toString()
                            : '—',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    Text(
                      '${row['commits'] ?? 0} ok',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.successStrong(context),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${row['connection_failures'] ?? 0} drop',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.warningStrong(context),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${row['duplicates'] ?? 0} dup',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.infoStrong(context),
                      ),
                    ),
                  ],
                ),
              ),
            ],
        ],
      ),
    );
  }
}
