import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../models/entry.dart';
import '../models/reminder.dart';

class DatabaseService {
  static Database? _db;

  /// Test seam — each suite gets its own DB file so concurrent suites
  /// never race on shared rows.
  @visibleForTesting
  static String? dbFileNameOverride;

  /// Test seam — close and drop the cached handle so tests start clean.
  @visibleForTesting
  static Future<void> resetForTests() async {
    final db = _db;
    _db = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }

  static Future<Database> get database async {
    if (_db != null) return _db!;
    _db = await _initDb();
    return _db!;
  }

  static Future<Database> _initDb() async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, dbFileNameOverride ?? 'dispatch_diary.db');

    return await openDatabase(
      path,
      // v4.0.0 baseline: schema version stays ABOVE the v8 databases
      // the 3.9.x builds created, so devices roll back without data loss.
      version: 12,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE entries (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            tags TEXT,
            expected_total INTEGER,
            notes TEXT,
            attachments TEXT,
            trips TEXT,
            loading_sheet_trips TEXT,
            despatcher_name TEXT,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            day_key TEXT NOT NULL,
            month_key TEXT NOT NULL,
            year_key TEXT NOT NULL,
            deleted_at INTEGER
          )
        ''');

        await db.execute('''
          CREATE TABLE reminders (
            id TEXT PRIMARY KEY,
            entryId TEXT NOT NULL,
            at INTEGER NOT NULL,
            text TEXT NOT NULL,
            done INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE dispatch_decisions (
            uid TEXT PRIMARY KEY,
            decision TEXT NOT NULL,
            reason TEXT,
            at INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE dispatch_recent (
            key TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            customer TEXT,
            label TEXT,
            at INTEGER NOT NULL
          )
        ''');

        await db.execute(
          'CREATE INDEX idx_entries_day_key ON entries(day_key)',
        );
        await db.execute(
          'CREATE INDEX idx_entries_updated_at ON entries(updated_at)',
        );
        await db.execute(
          'CREATE INDEX idx_entries_deleted_at ON entries(deleted_at)',
        );
        await db.execute('''
          CREATE TABLE IF NOT EXISTS scan_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            created_at INTEGER NOT NULL,
            screen TEXT NOT NULL,
            event TEXT NOT NULL,
            uid TEXT,
            registration TEXT,
            document_no TEXT,
            detail TEXT,
            pushed INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS diagnostics (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            at INTEGER NOT NULL,
            severity TEXT NOT NULL,
            source TEXT,
            message TEXT NOT NULL,
            stack TEXT,
            context TEXT,
            pushed INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS country_loads (
            day_key TEXT PRIMARY KEY,
            data TEXT NOT NULL,
            updated_at INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS country_plan (
            day_key TEXT PRIMARY KEY,
            data TEXT NOT NULL,
            updated_at INTEGER NOT NULL
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE entries ADD COLUMN deleted_at INTEGER');
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_entries_deleted_at ON entries(deleted_at)',
          );
        }
        if (oldVersion < 3) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS dispatch_decisions (
              uid TEXT PRIMARY KEY,
              decision TEXT NOT NULL,
              at INTEGER NOT NULL
            )
          ''');
        }
        if (oldVersion < 4) {
          await db.execute(
            'ALTER TABLE dispatch_decisions ADD COLUMN reason TEXT',
          );
        }
        if (oldVersion < 5) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS dispatch_recent (
              key TEXT PRIMARY KEY,
              kind TEXT NOT NULL,
              customer TEXT,
              label TEXT,
              at INTEGER NOT NULL
            )
          ''');
        }
        if (oldVersion < 6) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS scan_logs (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              created_at INTEGER NOT NULL,
              screen TEXT NOT NULL,
              event TEXT NOT NULL,
              uid TEXT,
              registration TEXT,
              document_no TEXT,
              detail TEXT,
              pushed INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_scan_logs_pushed ON scan_logs(pushed)',
          );
        }
        // DB1: schema versions 7-9 are intentionally ABSENT. They were
        // created by the failed 3.9.x line (staged_documents v7,
        // cash_scans v8, the v9 baseline bump) and were dropped in the
        // v4.0.0 reset. The device database jumps straight to 10 — no
        // migration of those tables is wanted or needed.
        if (oldVersion < 10) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS diagnostics (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              at INTEGER NOT NULL,
              severity TEXT NOT NULL,
              source TEXT,
              message TEXT NOT NULL,
              stack TEXT,
              context TEXT,
              pushed INTEGER NOT NULL DEFAULT 0
            )
          ''');
        }
        // v11: Country Loads day sheets (one per day, JSON blob).
        if (oldVersion < 11) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS country_loads (
              day_key TEXT PRIMARY KEY,
              data TEXT NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
        }
        // v12: Country Loads PLAN — pending INVs not yet dedicated to a
        // REG (preload phase, Sir Kiddow 2026-12-08).
        if (oldVersion < 12) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS country_plan (
              day_key TEXT PRIMARY KEY,
              data TEXT NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
        }
      },
    );
  }

  // ── Scanner diagnostics log (local-first, then Supabase) ───────────────────

  static Future<int> insertScanLog({
    required String screen,
    required String event,
    String? uid,
    String? registration,
    String? documentNo,
    String? detail,
  }) async {
    final db = await database;
    return db.insert('scan_logs', {
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'screen': screen,
      'event': event,
      'uid': uid,
      'registration': registration,
      'document_no': documentNo,
      'detail': detail,
      'pushed': 0,
    });
  }

  static Future<List<Map<String, dynamic>>> unpushedScanLogs({
    int limit = 100,
  }) async {
    final db = await database;
    return db.query(
      'scan_logs',
      where: 'pushed = 0',
      orderBy: 'id ASC',
      limit: limit,
    );
  }

  static Future<void> markScanLogsPushed(List<int> ids) async {
    if (ids.isEmpty) return;
    final db = await database;
    final placeholders = List.filled(ids.length, '?').join(',');
    await db.rawUpdate(
      'UPDATE scan_logs SET pushed = 1 WHERE id IN ($placeholders)',
      ids,
    );
  }

  static Future<void> pruneScanLogs({int keep = 500}) async {
    final db = await database;
    await db.rawDelete(
      'DELETE FROM scan_logs WHERE pushed = 1 AND id NOT IN '
      '(SELECT id FROM scan_logs ORDER BY id DESC LIMIT ?)',
      [keep],
    );
  }

  // ── Entry Operations ────────────────────────────────────────────────────────

  static Future<List<Entry>> getAllEntries() async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'entries',
      where: 'deleted_at IS NULL',
      orderBy: 'created_at DESC',
    );
    return maps.map((m) => Entry.fromMap(m)).toList();
  }

  static Future<List<Entry>> getAllEntriesIncludingDeleted() async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'entries',
      orderBy: 'created_at DESC',
    );
    return maps.map((m) => Entry.fromMap(m)).toList();
  }

  static Future<List<Entry>> getAllTombstonedEntries() async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'entries',
      where: 'deleted_at IS NOT NULL',
    );
    return maps.map((m) => Entry.fromMap(m)).toList();
  }

  static Future<List<Entry>> getEntriesByDay(String dayKey) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'entries',
      where: 'day_key = ? AND deleted_at IS NULL',
      whereArgs: [dayKey],
      orderBy: 'created_at DESC',
    );
    return maps.map((m) => Entry.fromMap(m)).toList();
  }

  static Future<Entry?> getEntryById(String id) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'entries',
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [id],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return Entry.fromMap(maps.first);
  }

  static Future<void> insertOrUpdateEntry(Entry entry) async {
    final db = await database;
    await db.insert(
      'entries',
      entry.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> insertOrUpdateBatch(List<Entry> entries) async {
    if (entries.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final entry in entries) {
      batch.insert(
        'entries',
        entry.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  /// Mark an entry as deleted locally (soft-delete tombstone).
  /// The tombstone is later pushed to the cloud so other devices converge.
  static Future<void> softDeleteEntry(String id) async {
    final db = await database;
    await db.update(
      'entries',
      {'deleted_at': DateTime.now().millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Hard delete — used only for tombstone pruning after remote confirmation.
  static Future<void> deleteEntry(String id) async {
    final db = await database;
    await db.delete('entries', where: 'id = ?', whereArgs: [id]);
  }

  static Future<List<Entry>> searchEntries(String query) async {
    final db = await database;
    final q = '%${query.trim().toLowerCase()}%';
    final List<Map<String, dynamic>> maps = await db.query(
      'entries',
      where:
          '(LOWER(title) LIKE ? OR LOWER(tags) LIKE ? OR LOWER(notes) LIKE ? OR LOWER(loading_sheet_trips) LIKE ?) AND deleted_at IS NULL',
      whereArgs: [q, q, q, q],
      orderBy: 'created_at DESC',
    );
    return maps.map((m) => Entry.fromMap(m)).toList();
  }

  static Future<List<String>> getAllTags() async {
    final entries = await getAllEntries();
    final Set<String> tagSet = {};
    for (final e in entries) {
      tagSet.addAll(e.tags);
    }
    final list = tagSet.toList()..sort();
    return list;
  }

  // ── Settings Operations ─────────────────────────────────────────────────────

  static Future<String?> getSetting(String key) async {
    final db = await database;
    final maps = await db.query(
      'settings',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return maps.first['value'] as String?;
  }

  static Future<void> saveSetting(String key, String value) async {
    final db = await database;
    await db.insert('settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ── Reminders Operations ────────────────────────────────────────────────────

  static Future<List<Reminder>> getAllReminders() async {
    final db = await database;
    final maps = await db.query('reminders', orderBy: 'at ASC');
    return maps.map((m) => Reminder.fromMap(m)).toList();
  }

  static Future<void> saveReminder(Reminder reminder) async {
    final db = await database;
    await db.insert(
      'reminders',
      reminder.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> updateReminder(Reminder reminder) async {
    final db = await database;
    await db.update(
      'reminders',
      reminder.toMap(),
      where: 'id = ?',
      whereArgs: [reminder.id],
    );
  }

  static Future<void> deleteReminder(String id) async {
    final db = await database;
    await db.delete('reminders', where: 'id = ?', whereArgs: [id]);
  }

  static Future<void> deleteRemindersForEntry(String entryId) async {
    final db = await database;
    await db.delete('reminders', where: 'entryId = ?', whereArgs: [entryId]);
  }

  // ── Dispatch Inspect Decisions (local, per-tyre approve/scrap) ─────────────

  /// Returns uid → 'APPROVE' or 'SCRAP|reason' (reason may be absent).
  static Future<Map<String, String>> getDispatchDecisions() async {
    final db = await database;
    final maps = await db.query('dispatch_decisions');
    return {
      for (final m in maps)
        m['uid'] as String:
            m['decision'] == 'SCRAP' && m['reason'] != null
            ? 'SCRAP|${m['reason']}'
            : m['decision'] as String,
    };
  }

  static Future<void> saveDispatchDecision({
    required String uid,
    required String decision,
    String? reason,
  }) async {
    final db = await database;
    await db.insert(
      'dispatch_decisions',
      {
        'uid': uid,
        'decision': decision,
        'reason': reason,
        'at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> clearDispatchDecision(String uid) async {
    final db = await database;
    await db.delete('dispatch_decisions', where: 'uid = ?', whereArgs: [uid]);
  }

  // ── Dispatch Recent Lookups (local, newest first) ─────────────────────────

  static Future<List<Map<String, dynamic>>> getRecentLookups({int limit = 10}) async {
    final db = await database;
    return db.query(
      'dispatch_recent',
      orderBy: 'at DESC',
      limit: limit,
    );
  }

  static Future<void> saveRecentLookup({
    required String key,
    required String kind,
    String? customer,
    String? label,
  }) async {
    final db = await database;
    await db.insert(
      'dispatch_recent',
      {
        'key': key,
        'kind': kind,
        'customer': customer,
        'label': label,
        'at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ── Diagnostics (error pipeline) ───────────────────────────────────────

  static Future<int> insertDiagnostic({
    required int at,
    required String severity,
    String? source,
    required String message,
    String? stack,
    String? context,
  }) async {
    final db = await database;
    return db.insert('diagnostics', {
      'at': at,
      'severity': severity,
      'source': source,
      'message': message,
      'stack': stack,
      'context': context,
      'pushed': 0,
    });
  }

  static Future<List<Map<String, Object?>>> unpushedDiagnostics() async {
    final db = await database;
    return db.query(
      'diagnostics',
      where: 'pushed = 0',
      orderBy: 'at ASC',
      limit: 100,
    );
  }

  static Future<void> markDiagnosticsPushed(List<int> ids) async {
    final db = await database;
    final placeholders = List.filled(ids.length, '?').join(', ');
    await db.rawUpdate(
      'UPDATE diagnostics SET pushed = 1 WHERE id IN ($placeholders)',
      ids,
    );
  }

  static Future<List<Map<String, Object?>>> listDiagnostics({
    int limit = 100,
  }) async {
    final db = await database;
    return db.query(
      'diagnostics',
      orderBy: 'at DESC',
      limit: limit,
    );
  }

  static Future<void> clearDiagnostics() async {
    final db = await database;
    await db.delete('diagnostics');
  }

  /// Keep the last [keep] pushed rows; drop the rest.
  static Future<void> pruneDiagnostics({int keep = 500}) async {
    final db = await database;
    await db.rawDelete(
      'DELETE FROM diagnostics WHERE pushed = 1 AND id NOT IN '
      '(SELECT id FROM diagnostics ORDER BY at DESC LIMIT ?)',
      [keep],
    );
  }

  // ── Country Loads (one JSON sheet per day — v11) ──────────────────────────

  static Future<String?> getCountryLoadsData(String dayKey) async {
    final db = await database;
    final maps = await db.query(
      'country_loads',
      where: 'day_key = ?',
      whereArgs: [dayKey],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return maps.first['data'] as String?;
  }

  static Future<void> saveCountryLoadsData(String dayKey, String data) async {
    final db = await database;
    await db.insert(
      'country_loads',
      {
        'day_key': dayKey,
        'data': data,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Legacy day-sheet removal — after migration into per-REG entries.
  static Future<void> deleteCountryLoadsData(String dayKey) async {
    final db = await database;
    await db.delete('country_loads', where: 'day_key = ?', whereArgs: [dayKey]);
  }

  // ── Country Loads PLAN (pending INVs, not yet on a REG — v12) ─────────

  static Future<String?> getCountryPlanData(String dayKey) async {
    final db = await database;
    final maps = await db.query(
      'country_plan',
      where: 'day_key = ?',
      whereArgs: [dayKey],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return maps.first['data'] as String?;
  }

  static Future<void> saveCountryPlanData(String dayKey, String data) async {
    final db = await database;
    await db.insert(
      'country_plan',
      {
        'day_key': dayKey,
        'data': data,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> deleteCountryPlanData(String dayKey) async {
    final db = await database;
    await db.delete('country_plan', where: 'day_key = ?', whereArgs: [dayKey]);
  }
}
