-- LittleBrother Kamerapack, Pack-Schema 1.
-- Abgelöst durch pack-schema-v2.sql (ADR 0001). Bleibt als Referenz: Die App liest Packs mit
-- Schema 1 weiter (pack-format-v1.md §8), Tests bauen damit Altpacks.
-- Ein Pack ist eine schreibgeschützt geöffnete SQLite-Datei, die vollständig von der
-- Pipeline erzeugt wird. Der Client verändert sie nie; Updates ersetzen die ganze Datei.
-- Enum-Zahlenwerte: contracts/enums.json.

PRAGMA page_size = 4096;

CREATE TABLE pack_meta (
  key TEXT PRIMARY KEY NOT NULL,
  value TEXT NOT NULL
) WITHOUT ROWID;
-- Pflichtschlüssel: pack_schema ("1"), country_code ("DE"), generation (Ganzzahl als Text),
-- created_at, source_snapshot_at (ISO 8601 UTC "YYYY-MM-DDTHH:MM:SSZ"), record_count,
-- license ("ODbL-1.0"), attribution.

CREATE TABLE camera (
  row_id INTEGER PRIMARY KEY,               -- nur packintern; zwischen Generationen nicht stabil
  id TEXT NOT NULL UNIQUE,                  -- öffentliche UUID, kanonisch kleingeschrieben
  latitude REAL NOT NULL CHECK (latitude BETWEEN -90 AND 90),
  longitude REAL NOT NULL CHECK (longitude BETWEEN -180 AND 180),
  status INTEGER NOT NULL,
  camera_type INTEGER NOT NULL,
  mount_type INTEGER NOT NULL,
  zone INTEGER NOT NULL,
  area INTEGER NOT NULL,
  direction_degrees REAL CHECK (direction_degrees IS NULL OR (direction_degrees >= 0 AND direction_degrees < 360)),
  alpr INTEGER NOT NULL,
  source_kind INTEGER NOT NULL,
  source_ref TEXT NOT NULL,                 -- z. B. "node/123456"
  source_version INTEGER,
  source_updated_at INTEGER,                -- Unix-Sekunden UTC
  confirmation_count INTEGER NOT NULL DEFAULT 0 CHECK (confirmation_count >= 0),
  last_confirmed_at INTEGER                 -- Unix-Sekunden UTC
);

-- SQLite R*Tree braucht eine Integer-ID; Koordinaten werden als float32 nach außen gerundet
-- gespeichert. Nach dem Rechteck-Vorfilter immer mit camera.latitude/longitude exakt prüfen.
CREATE VIRTUAL TABLE camera_rtree USING rtree(
  row_id,
  min_lat, max_lat,
  min_lon, max_lon
);
