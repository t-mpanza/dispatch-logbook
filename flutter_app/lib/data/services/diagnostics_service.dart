import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'database_service.dart';
import 'supabase_service.dart';

/// The error-capture-and-send pipeline (Sir Kiddow, 2026-11-30).
///
/// Detailed, useful error messages — with stack traces and context — are
/// written to local SQLite FIRST (offline-safe), then shipped to Supabase
/// `error_logs` in batches, viewable from Settings → Diagnostics (share,
/// send now, clear). Nothing sensitive is ever logged.
class DiagnosticsService {
  DiagnosticsService._();

  static bool _flushing = false;
  static Timer? _flushTimer;
  static bool _installed = false;

  /// Install the global capture hooks — unhandled Flutter errors and
  /// platform errors are recorded AND still reported normally.
  static void install() {
    if (_installed) return;
    _installed = true;

    FlutterError.onError = (details) {
      unawaited(record(
        severity: 'error',
        source: 'flutter',
        message: details.exceptionAsString(),
        stack: details.stack?.toString(),
        context: jsonEncode({'library': details.library, 'silent': details.silent}),
      ));
      FlutterError.presentError(details);
    };

    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(record(
        severity: 'fatal',
        source: 'platform',
        message: error.toString(),
        stack: stack.toString(),
      ));
      // Per the dart:ui API doc: return TRUE = handled (engine stays
      // quiet); return FALSE = NOT handled, and the platform's fallback
      // crash reporting runs. We record AND return false so the default
      // crash behaviour is preserved.
      return false;
    };
  }

  /// Record one error. Local write is immediate; the Supabase flush is
  /// debounced and fire-and-forget — diagnostics must never slow a scan.
  static Future<void> record({
    required String severity,
    required String message,
    String? source,
    String? stack,
    Object? context,
  }) async {
    try {
      await DatabaseService.insertDiagnostic(
        at: DateTime.now().millisecondsSinceEpoch,
        severity: severity,
        source: source,
        message: message,
        stack: stack,
        // DB2: the context column is ALWAYS a JSON string — a plain
        // string becomes a JSON string literal, unambiguous downstream.
        context: context == null ? null : jsonEncode(context),
      );
      _scheduleFlush();
    } catch (e) {
      debugPrint('DiagnosticsService: local write failed: $e');
    }
  }

  /// Convenience: catch an error from a try/catch and record it with its
  /// stack, keeping the caller's `source` label.
  static Future<void> capture(
    String source,
    Object error,
    StackTrace stack, {
    Object? context,
  }) {
    return record(
      severity: 'error',
      source: source,
      message: error.toString(),
      stack: stack.toString(),
      context: context,
    );
  }

  static void _scheduleFlush() {
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(seconds: 5), () {
      unawaited(flush());
    });
  }

  /// Push the backlog to Supabase `error_logs`. Batch of 100, loop until
  /// drained. Never throws.
  static Future<void> flush() async {
    if (_flushing) return;
    _flushing = true;
    try {
      final userId = await SupabaseService.getUserId();
      if (userId == null) return; // offline — pruning still runs below
      final client = SupabaseService.client;

      for (var round = 0; round < 10; round++) {
        final rows = await DatabaseService.unpushedDiagnostics();
        if (rows.isEmpty) break;

        final pushed = <int>[];
        for (final row in rows) {
          try {
            await client.from('error_logs').insert({
              'created_at': DateTime.fromMillisecondsSinceEpoch(
                row['at'] as int,
              ).toUtc().toIso8601String(),
              'severity': row['severity'],
              'source': row['source'],
              'message': row['message'],
              'stack': row['stack'],
              'context': row['context'],
            });
            pushed.add(row['id'] as int);
          } catch (e) {
            debugPrint('DiagnosticsService: supabase insert failed: $e');
            break;
          }
        }
        if (pushed.isNotEmpty) {
          await DatabaseService.markDiagnosticsPushed(pushed);
        } else {
          break;
        }
      }
    } catch (e) {
      debugPrint('DiagnosticsService: flush failed: $e');
    } finally {
      _flushing = false;
      // D1: prune ALWAYS runs — an offline day must not grow the local
      // diagnostics table without bound.
      try {
        await DatabaseService.pruneDiagnostics();
      } catch (e) {
        debugPrint('DiagnosticsService: prune failed: $e');
      }
    }
  }

  static Future<List<Map<String, Object?>>> list({int limit = 100}) {
    return DatabaseService.listDiagnostics(limit: limit);
  }

  static Future<void> clear() => DatabaseService.clearDiagnostics();
}
