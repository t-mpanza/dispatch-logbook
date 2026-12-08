import 'package:dispatch_diary/data/services/database_service.dart';
import 'package:dispatch_diary/data/services/diagnostics_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The error-capture pipeline — detailed, useful errors land in SQLite
/// first (offline-safe) and ship to Supabase in batches.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseService.dbFileNameOverride = 'diagnostics_service_test.db';
    SharedPreferences.setMockInitialValues({});
  });

  setUp(() async {
    await DatabaseService.clearDiagnostics();
  });

  tearDown(() async {
    await DatabaseService.clearDiagnostics();
  });

  test('v10 migration created diagnostics', () async {
    final db = await DatabaseService.database;
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='diagnostics'",
    );
    expect(rows, isNotEmpty);
  });

  test('record stores severity, source, message, stack and context',
      () async {
    await DiagnosticsService.record(
      severity: 'error',
      source: 'scan_commit',
      message: 'Scan commit failed: timeout',
      stack: '#0 IbtScanApi.commitScan',
      context: {'uid': 'ABC', 'document_no': 'INV2392908'},
    );
    final rows = await DiagnosticsService.list();
    expect(rows.length, 1);
    expect(rows.single['severity'], 'error');
    expect(rows.single['source'], 'scan_commit');
    expect(rows.single['message'], contains('Scan commit failed'));
    expect(rows.single['stack'], contains('IbtScanApi'));
    expect(rows.single['context'], contains('INV2392908'));
  });

  test('list returns newest first', () async {
    await DiagnosticsService.record(severity: 'error', message: 'first');
    await DiagnosticsService.record(severity: 'fatal', message: 'second');
    final rows = await DiagnosticsService.list();
    expect(rows.first['message'], 'second');
  });

  test('clear empties the log', () async {
    await DiagnosticsService.record(severity: 'error', message: 'boom');
    await DiagnosticsService.clear();
    expect(await DiagnosticsService.list(), isEmpty);
  });
}
