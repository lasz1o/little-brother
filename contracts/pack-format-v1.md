# Packformat v1 (Vertrag Pipeline ↔ iOS)

Status: verbindlich für Phase 1. Änderungen nur mit ADR und neuer Formatversion (`manifest_version` bzw.
`pack_schema`, siehe §8). Aktuell: Manifest 1, Pack-Schema 2 (ADR 0001, `docs/adr/0001-pack-schema-2-hinweisfaehigkeit.md`).

## 1. Überblick

```text
pipeline  ──►  <generation>.lbpack   (SQLite, Pack-Schema 2, raw DEFLATE komprimiert)
          ──►  manifest.json         (signierter Umschlag um eine JSON-Nutzlast)
iOS       ──►  Umschlag prüfen → Nutzlast parsen → Pack laden → SHA-256 prüfen
              → begrenzt entpacken → SQLite prüfen → atomar aktivieren
```

Hosting ist statisch (Objektspeicher/CDN). Es gibt keine Abfrage mit Standort- oder Kamerabezug.

| Ressource | URL relativ zur konfigurierten Basis-URL |
|---|---|
| Manifest | `v1/packs/{country}/manifest.json` |
| Pack | `v1/packs/{country}/{pack.path}` |

Der Seed-Pack liegt im App-Bundle als `seed-{country}.manifest.json` plus `{pack.path}` im selben
Verzeichnis (Xcode kopiert Ressourcen flach ins Bundle-Root).

## 2. Signierter Umschlag

```json
{
  "format": "lb-signed-envelope",
  "version": 1,
  "purpose": "pack-manifest",
  "key_id": "lb-pack-dev-2026-10",
  "payload": "<Base64 (Standard, mit Padding) der exakten Nutzlast-Bytes>",
  "signature": "<Base64 der 64-Byte-Ed25519-Signatur>"
}
```

Signiert wird **nicht** das JSON des Umschlags und nicht eine neu serialisierte Nutzlast, sondern die
Nachricht

```text
message = "LBSIG1" || 0x00 || purpose (UTF-8) || 0x00 || payload_bytes
```

- Algorithmus: Ed25519 (RFC 8032). Öffentliche Schlüssel als 32 Byte roh, Base64-kodiert.
- `purpose` muss exakt dem erwarteten Zweck entsprechen (`pack-manifest`); damit kann eine Signatur
  für einen anderen Zweck (z. B. spätere Konfiguration) nicht als Manifest wiederverwendet werden.
- Der Client akzeptiert nur `key_id`s aus seiner eingebauten Vertrauensliste, die nicht widerrufen sind.
- Umschlag maximal 64 KiB.

## 3. Manifest-Nutzlast

UTF-8-JSON, unbekannte Felder werden ignoriert:

```json
{
  "manifest_version": 1,
  "country": "DE",
  "generation": 1760698800,
  "created_at": "2026-10-17T11:00:00Z",
  "source": {
    "name": "OpenStreetMap",
    "snapshot_at": "2026-10-16T20:21:02Z",
    "license": "ODbL-1.0",
    "attribution": "© OpenStreetMap-Mitwirkende",
    "snapshot_url": null
  },
  "pack": {
    "path": "DE-1760698800.lbpack",
    "format": "sqlite3+deflate-raw",
    "pack_schema": 2,
    "sha256": "<64 Hex-Zeichen klein, über die komprimierten Bytes>",
    "compressed_size": 1234567,
    "uncompressed_size": 7654321,
    "record_count": 54321
  }
}
```

- Zeitstempel: exakt `YYYY-MM-DDTHH:MM:SSZ` (UTC, ohne Sekundenbruchteile).
- `generation`: positive, streng monoton steigende Ganzzahl je Land (Pipeline: Unix-Sekunden des Builds).
- `pack.path`: nur `[A-Za-z0-9._-]`, kein `/`, kein `..`, Endung `.lbpack`.
- `manifest_version` ≠ 1 oder `pack.pack_schema` > unterstützte Version → „App-Update nötig“, kein Datenverlust.
  Ältere Pack-Schemata liest die App weiter (§8).

## 4. Pack-Datei

- SQLite-Datenbank nach `contracts/pack-schema-v2.sql`, `journal_mode=DELETE`, nach dem Befüllen `VACUUM`.
  `contracts/pack-schema-v1.sql` beschreibt ältere Packs, die die App weiter lesen kann (§8).
- Komprimiert als **raw DEFLATE (RFC 1951, ohne zlib-/gzip-Header)**. Python: `zlib.compressobj(9, zlib.DEFLATED, -15)`;
  Apple: `COMPRESSION_ZLIB` (Compression-Framework) bzw. `NSData.decompressed(using: .zlib)`.
- `pack_meta` muss zu den Manifestwerten passen (`country_code`, `generation`, `pack_schema`, `record_count`).

### 4.1 Hinweisfähigkeit (`camera.hint_policy`, ab Schema 2)

`hint_policy` sagt, ob eine Kamera Hinweise auslösen darf. Werte stehen in `contracts/enums.json`:

| Wert | Name | Bedeutung |
|---|---|---|
| 0 | `allowed` | Die Pipeline kennt keinen Umgebungsgrund gegen Hinweise. |
| 1 | `suppressed_near_enforcement` | ≤ 100 m an einem Blitzer bzw. Enforcement-Gerät (§ 23 Abs. 1c StVO). |
| 99 | `suppressed_other` | Sammelwert für künftige Gründe; zugleich der App-Fallback für unbekannte Werte. |

- **Nur `0` erlaubt Hinweise.** Jeder andere Wert, auch ein der App unbekannter, sperrt sie (fail-safe).
- Die Spalte ist ein **zusätzlicher** Ausschlussgrund. `zone=traffic`, `alpr=yes` und der Status sperren
  weiterhin unabhängig davon; die App leitet diese Gründe selbst aus den jeweiligen Spalten ab.
- `zone` trägt immer den OSM-Wert. Die Pipeline überschreibt ihn nicht mehr, um Hinweise zu sperren.
- Die Spalte hat bewusst keinen `DEFAULT`: Jeder Schreiber muss die Sperre ausdrücklich setzen.

## 5. Client-Prüfreihenfolge und harte Grenzen

1. Umschlag ≤ 64 KiB, Format/Version/Zweck prüfen, `key_id` vertrauenswürdig und nicht widerrufen.
2. Signatur über `message` prüfen. Erst danach Nutzlast parsen.
3. Nutzlast validieren: Land erwartet, `generation` > aktive Generation (außer Seed-Erstinstallation
   bzw. gleiche Generation = „aktuell“), Pfad gültig, Größen innerhalb der Client-Grenzen.
4. Pack laden (nur Basis-Host, keine Redirects auf andere Hosts), Länge = `compressed_size`, SHA-256 prüfen.
5. Begrenzt entpacken: Abbruch bei mehr als `uncompressed_size` Bytes oder über der Client-Grenze.
6. Neue Datei schreibgeschützt öffnen, `PRAGMA quick_check`, `pack_meta` gegen Manifest, `COUNT(*)` gegen `record_count`.
7. Aktivieren: Zeiger auf die neue Generation atomar schreiben, Leser umschalten, alte Generation danach löschen.
   Bei jedem Fehler bleibt die vorherige Generation aktiv.

Client-Grenzen (unabhängig vom Manifest): komprimiert ≤ 50 MiB, entpackt ≤ 256 MiB, ≤ 2.000.000 Datensätze.

Die höchste akzeptierte Generation wird außerhalb der Pack-Datei gespeichert; ein Manifest mit
kleinerer Generation wird abgelehnt (Downgrade-/Replay-Schutz).

## 6. Kamera-IDs

OSM-Kameras erhalten eine deterministische UUIDv5:

```text
namespace = 56fd9733-30d7-4375-a2dc-2cc9cba5c104
name      = "osm:node:<OSM-Node-ID>"   (UTF-8)
id        = uuid5(namespace, name), kanonisch kleingeschrieben
```

Damit bleiben IDs ohne Serverdatenbank über Builds stabil. Ein späteres Backend übernimmt diese IDs
für OSM-stämmige Kameras unverändert.

## 7. Schlüssel

- Signierschlüssel liegen nie im Repository. Entwicklung: `pipeline keygen` schreibt nach `~/.config/littlebrother/keys/`.
- Die App enthält eine Liste vertrauenswürdiger öffentlicher Schlüssel (`key_id` → Base64) und eine Widerrufsliste.
- Rotation: neuen Schlüssel per App-Update ausliefern, danach mit ihm signieren, alten widerrufen.
  Eine Schlüsselhierarchie (Root signiert Schlüsselbund) ist für Phase 2 vorgesehen, siehe ADR 0003.
- Testvektoren: `contracts/fixtures/` (nur Testschlüssel, niemals produktiv vertrauen).

## 8. Versionierung und Kompatibilität

Zwei Versionen, getrennt nach dem, was sie beschreiben:

| Version | Beschreibt | Aktuell |
|---|---|---|
| `manifest_version` | Umschlag und Manifest-Nutzlast (§2, §3) | 1 |
| `pack.pack_schema` (= `pack_meta.pack_schema`) | Tabellen, Spalten und deren Bedeutung in der SQLite-Datei (§4) | 2 |

Regeln:

1. **Jede Änderung an der SQLite-Datei erhöht `pack_schema`**, auch eine rein additive Spalte. Eine App
   ignoriert unbekannte Spalten still; trägt die neue Spalte eine Sperre oder ändert sie die Bedeutung einer
   alten Spalte, würde eine ältere App sie falsch auswerten. „Unbekannte Felder werden ignoriert“ gilt nur
   für das Manifest-JSON (§3), nie für Pack-Spalten.
2. Die Pipeline schreibt immer genau das aktuelle Schema.
3. Die App liest **jedes Schema von 1 bis zu ihrem unterstützten**. Für Spalten, die ein älteres Schema
   nicht hat, gilt der hier dokumentierte Wert (Tabelle unten). Ein Pack mit höherem Schema ergibt
   „App-Update nötig“; die bisherige Generation bleibt aktiv.
4. Prüfwerkzeuge der Pipeline (`lbpipeline verify`, Vorgänger-Pack im Build, Seed-Export) akzeptieren
   ebenfalls 1 bis zum aktuellen Schema, damit ein älterer veröffentlichter Pack Vergleichsbasis bleibt.
5. Enum-Werte werden nie umnummeriert (`enums.json`). Neue Werte brauchen ein ADR. In `hint_policy` braucht
   ein neuer Wert keinen Schemasprung, weil ältere Apps jeden unbekannten Wert als gesperrt lesen (§4.1).
   In den übrigen Gruppen landet ein unbekannter Wert beim Fallback (`unknown` bzw. `other`); ob das
   genügt, entscheidet das ADR.

| Schema | Seit | Änderung | Wert beim Lesen älterer Packs |
|---|---|---|---|
| 1 | 17.10.2026 | Ausgangsstand (`pack-schema-v1.sql`). Hinweissperre nahe Blitzern damals über `zone=traffic`. | – |
| 2 | 30.10.2026 | `camera.hint_policy` (ADR 0001, `pack-schema-v2.sql`). `zone` trägt wieder den OSM-Wert. | Schema 1: `hint_policy = 0`. Die alte Sperre bleibt über `zone=traffic` wirksam. |
