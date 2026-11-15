#include "db/db.h"

#include <libgen.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "core/util.h"

#define SCHEMA_VERSION "4"

static int fail(struct db *db, char **err, const char *what) {
  *err = xasprintf("%s: %s", what, db->h ? sqlite3_errmsg(db->h) : "no database");
  return -1;
}

int db_exec(struct db *db, const char *sql, char **err) {
  char *msg = NULL;
  if (sqlite3_exec(db->h, sql, NULL, NULL, &msg) != SQLITE_OK) {
    *err = xasprintf("sql: %s", msg ? msg : "error");
    sqlite3_free(msg);
    return -1;
  }
  return 0;
}

int db_prepare(struct db *db, const char *sql, sqlite3_stmt **st, char **err) {
  if (sqlite3_prepare_v2(db->h, sql, -1, st, NULL) != SQLITE_OK) return fail(db, err, "prepare");
  return 0;
}

char *db_meta_get(struct db *db, const char *key) {
  sqlite3_stmt *st;
  char *out = NULL;
  if (sqlite3_prepare_v2(db->h, "SELECT value FROM meta WHERE key=?", -1, &st, NULL) != SQLITE_OK)
    return NULL;
  sqlite3_bind_text(st, 1, key, -1, SQLITE_STATIC);
  if (sqlite3_step(st) == SQLITE_ROW && sqlite3_column_text(st, 0))
    out = xstrdup((const char *)sqlite3_column_text(st, 0));
  sqlite3_finalize(st);
  return out;
}

int db_meta_set(struct db *db, const char *key, const char *val) {
  sqlite3_stmt *st;
  if (sqlite3_prepare_v2(db->h, "INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?)", -1, &st,
                         NULL) != SQLITE_OK)
    return -1;
  sqlite3_bind_text(st, 1, key, -1, SQLITE_STATIC);
  sqlite3_bind_text(st, 2, val, -1, SQLITE_STATIC);
  int rc = sqlite3_step(st) == SQLITE_DONE ? 0 : -1;
  sqlite3_finalize(st);
  return rc;
}

/* A schema change drops what the index derived (from the library, the
 * files, the readings) instead of migrating it; what nothing can derive
 * again stays: the sync folder's files, kv. */
static int reset_if_stale(struct db *db, char **err) {
  char *v = NULL;
  sqlite3_stmt *st;
  if (sqlite3_prepare_v2(db->h, "SELECT value FROM meta WHERE key='schema'", -1, &st, NULL) ==
      SQLITE_OK) {
    if (sqlite3_step(st) == SQLITE_ROW) v = xstrdup((const char *)sqlite3_column_text(st, 0));
    sqlite3_finalize(st);
  }
  int stale = v && strcmp(v, SCHEMA_VERSION) != 0;
  free(v);
  if (!stale) return 0;
  /* every view and table of the index: views first, then full-text tables
   * (which take their own tables with them: IF EXISTS passes over those) */
  sbuf sql = SBUF_INIT;
  if (sqlite3_prepare_v2(db->h,
                         "SELECT type, name FROM main.sqlite_master WHERE type IN ('table', 'view')"
                         " AND name NOT LIKE 'sqlite_%' AND name NOT IN ('staged', 'kv')"
                         " ORDER BY type = 'view' DESC, sql LIKE 'CREATE VIRTUAL%' DESC",
                         -1, &st, NULL) == SQLITE_OK) {
    while (sqlite3_step(st) == SQLITE_ROW)
      sb_printf(&sql, "DROP %s IF EXISTS \"%s\";", (const char *)sqlite3_column_text(st, 0),
                (const char *)sqlite3_column_text(st, 1));
    sqlite3_finalize(st);
  }
  int rc = sql.s ? db_exec(db, sql.s, err) : 0;
  sb_free(&sql);
  return rc;
}

/* ---- the journal: every operation on the library, one lifecycle
 * (design 25, 26, 27). It is lulibre's record of what it did, not derived
 * from anything, so it lives in a file of its own beside the index
 * ("<index>.journal.db") where rebuilding or deleting the index cannot
 * touch it. It is attached to each read-write connection as `history`. ----
 *
 * A row is one field of one book changed (old and new), or one structural
 * command (argv, as calibredb's arguments joined by tabs); a batch is one
 * operation. need: enum op_need; state: enum op_state. proposal, proposed
 * and source: where the value came from, for a decision taken in review.
 * undoes: the batch an undo puts back. */
static const char history_schema[] =
  "PRAGMA history.journal_mode=WAL;"
  "CREATE TABLE IF NOT EXISTS history.journal("
  " id INTEGER PRIMARY KEY, batch INTEGER NOT NULL, label TEXT, need INTEGER NOT NULL DEFAULT 0,"
  " store TEXT NOT NULL, state INTEGER NOT NULL, error TEXT, ts INTEGER,"
  " book INTEGER, field TEXT, old TEXT, new TEXT, argv TEXT,"
  " proposal INTEGER, proposed TEXT, source TEXT, undoes INTEGER);"
  /* a snapshot is a position in the journal; its values, those a copy of
   * calibre's database had that the journal didn't see (lulib._snapshots) */
  "CREATE TABLE IF NOT EXISTS history.snapshots("
  " id INTEGER PRIMARY KEY, name TEXT, ts INTEGER, upto INTEGER, auto INTEGER, retired INTEGER, note TEXT);"
  "CREATE TABLE IF NOT EXISTS history.snapshot_values(snap INTEGER, book INTEGER, field TEXT, value TEXT);"
  "CREATE INDEX IF NOT EXISTS history.journal_batch ON journal(batch);"
  "CREATE INDEX IF NOT EXISTS history.journal_book ON journal(book, field);";

/* ---- custom metadata: fields of your own beside calibre's (#partof,
 * #part ...), additive: calibre's database is never changed for them. In a
 * file of their own beside the index ("<index>.custom.db"), attached as
 * `custom`; written through lulibre.edit like any field, so journaled. ---- */
static const char custom_schema[] =
  "PRAGMA custom.journal_mode=WAL;"
  /* the fields: name as calibre writes a custom column's (#partof); type text,
   * number, date or list (several values) */
  "CREATE TABLE IF NOT EXISTS custom.fields("
  " name TEXT PRIMARY KEY, type TEXT NOT NULL DEFAULT 'text', help TEXT, created INTEGER);"
  /* the values: one row each (a list's in order) */
  "CREATE TABLE IF NOT EXISTS custom.data("
  " book INTEGER NOT NULL, field TEXT NOT NULL, ord INTEGER NOT NULL DEFAULT 0, value TEXT NOT NULL,"
  " source TEXT, ts INTEGER, PRIMARY KEY(book, field, ord)) WITHOUT ROWID;"
  "CREATE INDEX IF NOT EXISTS custom.data_field ON data(field, value);";

/* Review proposals, decisions and bounded field history live beside the index.
 * The index attaches this store for filters; Lua owns review operations. */
static const char wit_schema[] =
  "PRAGMA wit.journal_mode=WAL;"
  "CREATE TABLE IF NOT EXISTS wit.reviews(id INTEGER PRIMARY KEY, name TEXT, opened INTEGER NOT NULL DEFAULT 0);"
  "CREATE TABLE IF NOT EXISTS wit.wits("
  " id INTEGER PRIMARY KEY, review INTEGER NOT NULL DEFAULT 1, book INTEGER NOT NULL, field TEXT NOT NULL,"
  " value TEXT, source TEXT NOT NULL, alt INTEGER NOT NULL, score REAL, agree TEXT, disagree TEXT,"
  " file INTEGER, start INTEGER, stop INTEGER, ts INTEGER,"
  " hidden INTEGER NOT NULL DEFAULT 0, decision TEXT, edited TEXT, op TEXT,"
  " UNIQUE(review, book, field, alt));"
  /* :capture's patterns kept under a name */
  "CREATE TABLE IF NOT EXISTS wit.capture_rules(name TEXT PRIMARY KEY, source TEXT, spec TEXT);"
  /* what was worked out from a file, so that it is not worked out again
   * while the file is as it was read at stamp (lulib._kept) */
  "CREATE TABLE IF NOT EXISTS wit.kept("
  " file INTEGER NOT NULL, step TEXT NOT NULL, key TEXT NOT NULL, stamp INTEGER, data TEXT,"
  " PRIMARY KEY(file, step, key));";

/* A wits table from before reviews: its rows become the first review's. */
static const char wit_before_reviews[] =
  "ALTER TABLE wit.wits RENAME TO wits_old;"
  "CREATE TABLE wit.wits("
  " id INTEGER PRIMARY KEY, review INTEGER NOT NULL DEFAULT 1, book INTEGER NOT NULL, field TEXT NOT NULL,"
  " value TEXT, source TEXT NOT NULL, alt INTEGER NOT NULL, score REAL, agree TEXT, disagree TEXT,"
  " file INTEGER, start INTEGER, stop INTEGER, ts INTEGER,"
  " hidden INTEGER NOT NULL DEFAULT 0, decision TEXT, edited TEXT, op TEXT,"
  " UNIQUE(review, book, field, alt));"
  "INSERT INTO wit.wits(id, book, field, value, source, alt, score, agree, disagree, file, start, stop, ts)"
  " SELECT id, book, field, value, source, alt, score, agree, disagree, file, start, stop, ts FROM wit.wits_old;"
  "DROP TABLE wit.wits_old;";

static int wit_upgrade(struct db *db, char **err) {
  sqlite3_stmt *st = NULL;
  if (sqlite3_prepare_v2(db->h, "SELECT review FROM wit.wits LIMIT 0", -1, &st, NULL) != SQLITE_OK) {
    if (db_exec(db, wit_before_reviews, err)) return -1;
  } else sqlite3_finalize(st);
  st = NULL;
  if (sqlite3_prepare_v2(db->h, "SELECT op FROM wit.wits LIMIT 0", -1, &st, NULL) != SQLITE_OK) {
    if (db_exec(db, "ALTER TABLE wit.wits ADD COLUMN op TEXT;", err)) return -1;
  } else sqlite3_finalize(st);
  st = NULL;
  if (sqlite3_prepare_v2(db->h, "SELECT active FROM wit.wits LIMIT 0", -1, &st, NULL) != SQLITE_OK) {
    /* Preserve the candidate ids already referenced by the journal. Legacy
     * conflicting marks use the most recently opened review, then newest id;
     * all competing candidates remain available as alternatives. */
    const char *migration =
      "ALTER TABLE wit.wits ADD COLUMN active INTEGER NOT NULL DEFAULT 1;"
      "CREATE TABLE wit.field_choices(book INTEGER, field TEXT, candidate INTEGER, revision INTEGER NOT NULL DEFAULT 0,"
      " PRIMARY KEY(book,field));"
      "INSERT INTO wit.field_choices SELECT w.book,w.field,w.id,1 FROM wit.wits w"
      " LEFT JOIN wit.reviews r ON r.id=w.review WHERE w.decision='accept' AND w.id=("
      " SELECT w2.id FROM wit.wits w2 LEFT JOIN wit.reviews r2 ON r2.id=w2.review"
      " WHERE w2.book=w.book AND w2.field=w.field AND w2.decision='accept'"
      " ORDER BY COALESCE(r2.opened,0) DESC,w2.id DESC LIMIT 1);";
    if (db_exec(db, migration, err)) return -1;
  } else sqlite3_finalize(st);
  st = NULL;
  if (sqlite3_prepare_v2(db->h, "SELECT position FROM wit.review_arrivals LIMIT 0", -1, &st, NULL) != SQLITE_OK) {
    if (db_exec(db,
                "CREATE TABLE wit.review_arrivals(review INTEGER,book INTEGER,position INTEGER,PRIMARY "
                "KEY(review,book),UNIQUE(review,position));"
                "INSERT INTO wit.review_arrivals SELECT review,book,MIN(id) FROM wit.wits WHERE hidden=0 GROUP BY "
                "review,book;",
                err))
      return -1;
  } else
    sqlite3_finalize(st);
  st = NULL;
  if (sqlite3_prepare_v2(db->h, "SELECT review FROM wit.field_choices LIMIT 0", -1, &st, NULL) != SQLITE_OK) {
    const char *migration =
      "CREATE TABLE IF NOT EXISTS wit.sequences(name TEXT PRIMARY KEY,value INTEGER);"
      "INSERT OR IGNORE INTO wit.sequences VALUES('candidate',(SELECT COALESCE(MAX(id),0) FROM wit.wits));"
      "INSERT OR IGNORE INTO wit.sequences VALUES('review',(SELECT MAX(n) FROM (SELECT COALESCE(MAX(id),0) n FROM wit.reviews"
      " UNION ALL SELECT COALESCE(MAX(review),0) FROM wit.wits)));"
      "INSERT OR IGNORE INTO wit.reviews(id,opened) SELECT DISTINCT review,0 FROM wit.wits WHERE active;"
      "CREATE TABLE wit.field_history(id INTEGER PRIMARY KEY AUTOINCREMENT,book INTEGER,field TEXT,value TEXT,"
      " source TEXT,review INTEGER,UNIQUE(book,field,value));"
      "INSERT OR IGNORE INTO wit.field_history(book,field,value,source,review)"
      " SELECT w.book,w.field,COALESCE(w.edited,w.value),w.source,w.review FROM wit.wits w"
      " WHERE w.id IN (SELECT candidate FROM wit.field_choices) OR w.decision='accept' ORDER BY w.id;"
      "DELETE FROM wit.field_history WHERE id NOT IN (SELECT id FROM wit.field_history h2"
      " WHERE h2.book=field_history.book AND h2.field=field_history.field ORDER BY id DESC LIMIT 10);"
      "ALTER TABLE wit.field_choices RENAME TO shared_choices;"
      "CREATE TABLE wit.field_choices(review INTEGER,book INTEGER,field TEXT,candidate INTEGER,"
      " revision INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(review,book,field));"
      "INSERT OR IGNORE INTO wit.field_choices SELECT w.review,w.book,w.field,w.id,1 FROM wit.wits w"
      " JOIN wit.reviews r ON r.id=w.review WHERE w.decision='accept';"
      "INSERT OR REPLACE INTO wit.field_choices SELECT w.review,c.book,c.field,c.candidate,c.revision"
      " FROM wit.shared_choices c JOIN wit.wits w ON w.id=c.candidate JOIN wit.reviews r ON r.id=w.review;"
      "DROP TABLE wit.shared_choices;"
      "UPDATE wit.wits SET decision=NULL WHERE decision='accept';"
      "ALTER TABLE wit.wits ADD COLUMN origin_review INTEGER;"
      "DELETE FROM wit.wits WHERE review NOT IN (SELECT id FROM wit.reviews);";
    if (db_exec(db, migration, err)) return -1;
  } else sqlite3_finalize(st);
  st = NULL;
  if (sqlite3_prepare_v2(db->h, "SELECT origin_candidate FROM wit.wits LIMIT 0", -1, &st, NULL) != SQLITE_OK) {
    if (db_exec(db, "ALTER TABLE wit.wits ADD COLUMN origin_candidate INTEGER;", err)) return -1;
  } else sqlite3_finalize(st);
  return db_exec(
      db,
      "CREATE TABLE IF NOT EXISTS wit.review_guards(review INTEGER,book INTEGER,identifiers TEXT,"
      " cleared INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(review,book));"
      "CREATE TABLE IF NOT EXISTS wit.review_rejections(review INTEGER,candidate INTEGER,PRIMARY KEY(review,candidate));"
      "CREATE TABLE IF NOT EXISTS wit.sequences(name TEXT PRIMARY KEY,value INTEGER);"
      "INSERT OR IGNORE INTO wit.sequences VALUES('candidate',(SELECT COALESCE(MAX(id),0) FROM wit.wits));"
      "INSERT OR IGNORE INTO wit.sequences VALUES('review',(SELECT COALESCE(MAX(id),0) FROM wit.reviews));"
      "CREATE TABLE IF NOT EXISTS wit.review_fields("
      " review INTEGER,book INTEGER,field TEXT,live TEXT,revision INTEGER NOT NULL DEFAULT 0,"
      " PRIMARY KEY(review,book,field));"
      "CREATE TABLE IF NOT EXISTS wit.review_context(review INTEGER PRIMARY KEY,settings TEXT NOT NULL);"
      "CREATE TABLE IF NOT EXISTS wit.review_books(review INTEGER,book INTEGER,PRIMARY KEY(review,book));"
      "CREATE TABLE IF NOT EXISTS wit.review_roles(role TEXT PRIMARY KEY,review INTEGER NOT NULL);"
      "INSERT OR IGNORE INTO wit.reviews(id,opened) SELECT DISTINCT review,0 FROM wit.wits WHERE active;"
      "INSERT OR IGNORE INTO wit.review_fields(review,book,field) SELECT review,book,field FROM wit.wits WHERE active;"
      "CREATE INDEX IF NOT EXISTS wit.field_choices_candidate ON field_choices(candidate);"
      "CREATE INDEX IF NOT EXISTS wit.review_fields_book ON review_fields(book,review,field);"
      "CREATE INDEX IF NOT EXISTS wit.wits_active ON wits(review,book,active);"
      "CREATE INDEX IF NOT EXISTS wit.wits_field ON wits(book,field,active);",
      err);
}

/* Serialize the schema check with its upgrade so simultaneous processes cannot
 * both try to migrate the same legacy file. Existing candidates are retained. */
static int wit_prepare(struct db *db, char **err) {
  if (db_exec(db, wit_schema, err) || db_exec(db, "BEGIN IMMEDIATE", err)) return -1;
  if (wit_upgrade(db, err)) {
    db_exec(db, "ROLLBACK", NULL);
    return -1;
  }
  return db_exec(db, "COMMIT", err);
}

static char *side[3]; /* journal, custom, wit */
static const char *const side_names[] = {"journal", "custom", "wit"};

void db_side_set(const char *journal, const char *custom, const char *wit) {
  const char *paths[] = {journal, custom, wit};
  for (int i = 0; i < 3; i++) {
    free(side[i]);
    side[i] = paths[i] && paths[i][0] ? xstrdup(paths[i]) : NULL;
  }
}

char *db_side_path(const char *index, const char *what) {
  for (int i = 0; i < 3; i++)
    if (side[i] && !strcmp(what, side_names[i])) return xstrdup(side[i]);
  size_t n = strlen(index);
  if (n > 3 && !strcmp(index + n - 3, ".db")) return xasprintf("%.*s.%s.db", (int)(n - 3), index, what);
  return xasprintf("%s.%s.db", index, what);
}


/* mode: "rwc" (made if it is not there), "rw", "ro" */
static int attach(struct db *db, const char *path, const char *as, const char *mode, char **err);

static int attach_history(struct db *db, int create, char **err) {
  if (!strncmp(db->path, "file:", 5) || !strcmp(db->path, ":memory:")) return 0;
  char *path = db_side_path(db->path, "journal");
  int rc = attach(db, path, "history", create ? "rwc" : "rw", err);
  free(path);
  return rc;
}

/* A file beside the index (custom, wit), attached under its name. */
static int attach_beside(struct db *db, const char *what, const char *mode, char **err) {
  if (!strncmp(db->path, "file:", 5) || !strcmp(db->path, ":memory:")) return 0;
  char *path = db_side_path(db->path, what);
  int rc = attach(db, path, what, mode, err);
  free(path);
  return rc;
}

char *db_uri(const char *path, const char *mode) {
  size_t n = strlen(path);
  char *esc = xmalloc(3 * n + 1), *o = esc;
  for (const char *p = path; *p; p++) {
    if (*p == '%' || *p == '?' || *p == '#') o += sprintf(o, "%%%02x", (unsigned char)*p);
    else *o++ = *p;
  }
  *o = 0;
  char *uri = xasprintf("file:%s?mode=%s", esc, mode);
  free(esc);
  return uri;
}

static int attach(struct db *db, const char *path, const char *as, const char *mode, char **err) {
  char *uri = db_uri(path, mode);
  char *sql = xasprintf("ATTACH DATABASE ?1 AS %s", as);
  sqlite3_stmt *st = NULL;
  int rc = db_prepare(db, sql, &st, err);
  free(sql);
  if (!rc) {
    sqlite3_bind_text(st, 1, uri, -1, SQLITE_STATIC);
    if (sqlite3_step(st) != SQLITE_DONE) {
      *err = xasprintf("cannot open %s: %s", path, sqlite3_errmsg(db->h));
      rc = -1;
    }
    sqlite3_finalize(st);
  }
  free(uri);
  return rc;
}

int db_open(struct db *db, const char *path, char **err) {
  memset(db, 0, sizeof *db);
  db_functions_everywhere();
  char *tmp = xstrdup(path);
  mkdir_p(dirname(tmp));
  free(tmp);
  if (sqlite3_open_v2(path, &db->h,
                      SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI, NULL) !=
      SQLITE_OK) {
    *err = xasprintf("cannot open index %s: %s", path, db->h ? sqlite3_errmsg(db->h) : "?");
    db_close(db);
    return -1;
  }
  db->path = xstrdup(path);
  sqlite3_busy_timeout(db->h, DB_BUSY_MS);
  if (db_exec(db,
              "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;"
              "PRAGMA temp_store=MEMORY; PRAGMA cache_size=-32000;",
              err) ||
      reset_if_stale(db, err) || db_exec(db, db_schema, err) || attach_history(db, 1, err) ||
      db_exec(db, history_schema, err) || attach_beside(db, "custom", "rwc", err) ||
      db_exec(db, custom_schema, err) || attach_beside(db, "wit", "rwc", err) || wit_prepare(db, err)) {
    db_close(db);
    return -1;
  }
  db_meta_set(db, "schema", SCHEMA_VERSION);
  return 0;
}

int db_open_reader(struct db *db, const char *path, char **err) {
  memset(db, 0, sizeof *db);
  db_functions_everywhere();
  if (sqlite3_open_v2(path, &db->h, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, NULL) != SQLITE_OK) {
    *err = xasprintf("cannot open index %s: %s", path, db->h ? sqlite3_errmsg(db->h) : "?");
    db_close(db);
    return -1;
  }
  db->path = xstrdup(path);
  sqlite3_busy_timeout(db->h, DB_BUSY_MS);
  /* the custom fields and the wits, for filters on them (the files are
   * made by db_open) */
  if (attach_beside(db, "custom", "ro", err) || attach_beside(db, "wit", "ro", err)) {
    db_close(db);
    return -1;
  }
  return 0;
}

int db_open_writer(struct db *db, const char *path, char **err) {
  memset(db, 0, sizeof *db);
  db_functions_everywhere();
  if (sqlite3_open_v2(path, &db->h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_URI, NULL) != SQLITE_OK) {
    *err = xasprintf("cannot open index %s: %s", path, db->h ? sqlite3_errmsg(db->h) : "?");
    db_close(db);
    return -1;
  }
  db->path = xstrdup(path);
  sqlite3_busy_timeout(db->h, DB_BUSY_MS);
  if (db_exec(db, "PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY;", err) ||
      attach_history(db, 0, err) || attach_beside(db, "custom", "rw", err) ||
      attach_beside(db, "wit", "ro", err)) {
    db_close(db);
    return -1;
  }
  return 0;
}

void db_close(struct db *db) {
  if (db->h) sqlite3_close(db->h);
  db->h = NULL;
  free(db->path);
  db->path = NULL;
}
