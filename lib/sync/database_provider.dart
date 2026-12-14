import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';

class DatabaseProvider {
  static DatabaseProvider? _instance;
  factory DatabaseProvider() => _instance ??= DatabaseProvider._();
  DatabaseProvider._();

  /// Collapses duplicate mappings for non-recurring events (NULL instance id)
  /// keeping the newest row - it points at the target the engine last created.
  /// Must run before [createNonRecurringUniqueIndex] or index creation fails.
  static const dedupeNonRecurringMappings = '''
    DELETE FROM sync_mappings
    WHERE source_instance_id IS NULL
      AND id NOT IN (
        SELECT MAX(id) FROM sync_mappings
        WHERE source_instance_id IS NULL
        GROUP BY profile_id, source_calendar_id, source_event_id
      )
  ''';

  /// SQLite treats NULLs as distinct in the plain UNIQUE constraint, so
  /// non-recurring mappings (NULL instance id) need their own partial index.
  static const createNonRecurringUniqueIndex = '''
    CREATE UNIQUE INDEX sync_mappings_nonrecurring
      ON sync_mappings(profile_id, source_calendar_id, source_event_id)
      WHERE source_instance_id IS NULL
  ''';

  Database? _db;
  static String? _testPath;

  static void setTestPath(String path) {
    _testPath = path;
    _instance = null;
  }

  Future<Database> get database async {
    _db ??= await _init();
    return _db!;
  }

  Future<Database> _init() async {
    final dbPath = await getDatabasesPath();
    final name = _testPath ?? 'calendar_sync.db';
    final path = join(dbPath, name);
    final db = await openDatabase(
      path,
      version: 12,
      singleInstance: false,
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA journal_mode=WAL');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE sync_mappings (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            profile_id TEXT NOT NULL DEFAULT '',
            source_calendar_id TEXT NOT NULL,
            source_event_id TEXT NOT NULL,
            source_instance_id TEXT,
            target_calendar_id TEXT NOT NULL,
            target_event_id TEXT NOT NULL,
            synced_at TEXT NOT NULL,
            canonical_time TEXT,
            UNIQUE(profile_id, source_calendar_id, source_event_id, source_instance_id)
          )
        ''');
        await db.execute('''
          CREATE TABLE sync_status (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            profile_id TEXT NOT NULL DEFAULT '',
            timestamp TEXT NOT NULL,
            synced INTEGER NOT NULL,
            deleted INTEGER NOT NULL,
            skipped INTEGER NOT NULL,
            updated INTEGER NOT NULL,
            errors INTEGER NOT NULL,
            error_details TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE sync_profiles (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL UNIQUE,
            source_calendar_id TEXT,
            target_calendar_id TEXT,
            event_name TEXT NOT NULL DEFAULT '',
            interval_minutes INTEGER NOT NULL DEFAULT 60,
          enabled INTEGER NOT NULL DEFAULT 1,
          copy_description INTEGER NOT NULL DEFAULT 0,
          copy_location INTEGER NOT NULL DEFAULT 0,
          omit_source_title INTEGER NOT NULL DEFAULT 0,
          sync_window_days INTEGER NOT NULL DEFAULT 30
          )
        ''');
        await db.execute('''
          CREATE TABLE sync_created_events (
            calendar_id TEXT NOT NULL,
            event_id TEXT NOT NULL,
            UNIQUE(calendar_id, event_id)
          )
        ''');
        await db.execute('''
          CREATE TABLE sync_locks (
            profile_id TEXT PRIMARY KEY,
            acquired_at TEXT NOT NULL
          )
        ''');
        await db.execute(createNonRecurringUniqueIndex);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('''
            CREATE TABLE sync_status (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              profile_id TEXT NOT NULL DEFAULT '',
              timestamp TEXT NOT NULL,
              synced INTEGER NOT NULL,
              deleted INTEGER NOT NULL,
              skipped INTEGER NOT NULL,
              errors INTEGER NOT NULL,
              updated INTEGER NOT NULL
            )
          ''');
        }
        if (oldVersion < 3) {
          await db.execute('ALTER TABLE sync_status ADD COLUMN updated INTEGER NOT NULL DEFAULT 0');
        }
        if (oldVersion < 4) {
          await db.execute('ALTER TABLE sync_mappings ADD COLUMN profile_id TEXT NOT NULL DEFAULT \'\'');
          await db.execute('ALTER TABLE sync_status ADD COLUMN profile_id TEXT NOT NULL DEFAULT \'\'');
          await db.execute('''
            CREATE TABLE sync_mappings_new (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              profile_id TEXT NOT NULL DEFAULT '',
              source_calendar_id TEXT NOT NULL,
              source_event_id TEXT NOT NULL,
              target_calendar_id TEXT NOT NULL,
              target_event_id TEXT NOT NULL,
              synced_at TEXT NOT NULL,
              UNIQUE(profile_id, source_calendar_id, source_event_id)
            )
          ''');
          await db.execute('INSERT INTO sync_mappings_new SELECT * FROM sync_mappings');
          await db.execute('DROP TABLE sync_mappings');
          await db.execute('ALTER TABLE sync_mappings_new RENAME TO sync_mappings');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS sync_profiles (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL UNIQUE,
              source_calendar_id TEXT,
              target_calendar_id TEXT,
              event_name TEXT NOT NULL DEFAULT '',
              interval_minutes INTEGER NOT NULL DEFAULT 60,
              enabled INTEGER NOT NULL DEFAULT 1
            )
          ''');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS sync_created_events (
              calendar_id TEXT NOT NULL,
              event_id TEXT NOT NULL,
              UNIQUE(calendar_id, event_id)
            )
          ''');
        }
        if (oldVersion < 5) {
          await db.execute('ALTER TABLE sync_mappings ADD COLUMN canonical_time TEXT');
        }
        if (oldVersion < 6) {
          await db.execute('ALTER TABLE sync_profiles ADD COLUMN copy_description INTEGER NOT NULL DEFAULT 0');
        }
        if (oldVersion < 7) {
          await db.execute('ALTER TABLE sync_profiles ADD COLUMN copy_location INTEGER NOT NULL DEFAULT 0');
        }
        if (oldVersion < 8) {
          await db.execute('ALTER TABLE sync_profiles ADD COLUMN omit_source_title INTEGER NOT NULL DEFAULT 0');
        }
        if (oldVersion < 9) {
          await db.execute('ALTER TABLE sync_profiles ADD COLUMN sync_window_days INTEGER NOT NULL DEFAULT 30');
          await db.execute('''
            CREATE TABLE sync_mappings_new (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              profile_id TEXT NOT NULL DEFAULT '',
              source_calendar_id TEXT NOT NULL,
              source_event_id TEXT NOT NULL,
              source_instance_id TEXT,
              target_calendar_id TEXT NOT NULL,
              target_event_id TEXT NOT NULL,
              synced_at TEXT NOT NULL,
              canonical_time TEXT,
              UNIQUE(profile_id, source_calendar_id, source_event_id, source_instance_id)
            )
          ''');
          await db.execute('''
            INSERT INTO sync_mappings_new
              (id, profile_id, source_calendar_id, source_event_id, source_instance_id, target_calendar_id, target_event_id, synced_at, canonical_time)
            SELECT
              id, profile_id, source_calendar_id, source_event_id, NULL, target_calendar_id, target_event_id, synced_at, canonical_time
            FROM sync_mappings
          ''');
          await db.execute('DROP TABLE sync_mappings');
          await db.execute('ALTER TABLE sync_mappings_new RENAME TO sync_mappings');
        }
        if (oldVersion < 10) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS sync_locks (
              profile_id TEXT PRIMARY KEY,
              acquired_at TEXT NOT NULL
            )
          ''');
        }
        if (oldVersion < 11) {
          await db.execute('ALTER TABLE sync_status ADD COLUMN error_details TEXT');
        }
        if (oldVersion < 12) {
          await db.execute(dedupeNonRecurringMappings);
          await db.execute(createNonRecurringUniqueIndex);
        }
      },
    );
    return db;
  }
}
