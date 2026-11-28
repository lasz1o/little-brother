# ADR 0001 – Pack-Schema 2: eigenes Feld für die Hinweisfähigkeit

Status: **angenommen** · Datum: 30.10.2026 · Betrifft: `contracts/` (Vertrag Pipeline ↔ iOS), Pipeline, App
Nummer 0003 bleibt für die Schlüsselhierarchie reserviert (`contracts/pack-format-v1.md` §7).

## Kontext

Kameras ≤ 100 m von Blitzern bzw. Enforcement-Geräten dürfen keinen Hinweis auslösen (§ 23 Abs. 1c StVO).
Pack-Schema 1 hat dafür kein Feld. Die Pipeline hat deshalb `zone` auf `traffic` gesetzt, weil die App
für diese Zone nie Hinweise auslöst (`WarningPolicy.exclusion(for:)`). Folgen im DE-Pack (gen 1793316697):

- 252 Kameras im Blitzer-Umkreis, davon 134 vorher hinweisfähig; die App zeigt dort „Verkehr“ statt der
  getaggten Zone,
- der Zonenfilter der Karte und die Report-Statistik zählen sie als Verkehrskameras (Zone `traffic` 1.617
  statt der getaggten Menge).

`contracts/pack-format-v1.md` erlaubt Änderungen nur mit ADR und neuer Formatversion. Eine Regel „additive
Spalten sind kompatibel“ gibt es nicht; „unbekannte Felder werden ignoriert“ gilt nur für das Manifest-JSON.

## Entscheidung

1. Neue Spalte `camera.hint_policy INTEGER NOT NULL` (ohne `DEFAULT`) in `contracts/pack-schema-v2.sql`.
2. Neue Enum-Gruppe `hint_policy` in `contracts/enums.json`: `allowed` = 0, `suppressed_near_enforcement` = 1,
   `suppressed_other` = 99. Nur `0` erlaubt Hinweise; jeder andere und jeder unbekannte Wert sperrt sie.
   Die App bildet unbekannte Werte auf `suppressed_other` ab (fail-safe).
3. `zone` trägt wieder den OSM-Wert. `hint_policy` ist ein **zusätzlicher** Ausschlussgrund; `zone=traffic`,
   `alpr=yes` und der Status sperren in der App unverändert. `hint_policy` trägt nur Gründe, die die Pipeline
   aus der Umgebung ableitet.
4. **`pack_schema` 1 → 2**, `manifest_version` bleibt 1, Format (`sqlite3+deflate-raw`) und Umschlag bleiben.
5. Kompatibilitätsregel (neu in `pack-format-v1.md` §8): Jede Änderung an der SQLite-Datei erhöht
   `pack_schema`. Die App liest Schema 1 bis zum unterstützten; fehlende Spalten älterer Schemata erhalten den
   dokumentierten Wert (Schema 1: `hint_policy = 0`, die alte Sperre wirkt dort über `zone=traffic`). Die
   Prüfwerkzeuge der Pipeline akzeptieren ebenfalls 1 bis zum aktuellen Schema.

## Verworfene Alternative: additive Spalte in Schema 1

Technisch würde eine ältere App (TestFlight 1.0.0) einen solchen Pack annehmen, weil sie nur benannte Spalten
abfragt. Sobald `zone` aber wieder den OSM-Wert trägt, würde sie bei den 134 Kameras Hinweise auslösen – ein
Verstoß gegen die § 23-Regel. Heute wäre das nur zufällig ungefährlich (kein Hosting, jede App sieht nur ihren
eigenen Seed). Mit dem ersten Netz-Update wäre der Fehler nicht mehr reparierbar. Schema 2 nutzt
stattdessen den vorgesehenen Schutz: `pack_schema` > unterstützt → „App-Update nötig“, alte Generation bleibt.

## Folgen

- **Datenschutz:** keine neuen Daten; die Spalte ist aus OSM-Umgebungsdaten abgeleitet und enthält nur eine Zahl.
- **Lizenz:** unverändert ODbL; abgeleitetes Merkmal wie die übrigen Spalten.
- **Sicherheit:** Fail-safe für unbekannte Werte; Spalte ohne `DEFAULT`, damit kein Schreiber die Sperre still
  auslässt. Signatur, Grenzen und Prüfreihenfolge unverändert.
- **Migration:** keine. Heute gibt es nur Seed-Verteilung. Die TestFlight-Builds 1.0.0 (20261029.1 und
  20261030.1) tragen Schema-1-Seeds (gen 1793280090 bzw. 1793316697); der neue Build bringt einen Schema-2-Seed
  mit höherer Generation (1793347276), den `bootstrap` beim Start übernimmt. Ältere Apps erhielten einen
  Schema-2-Pack nur aus dem Netz und melden dann „App-Update nötig“.
- **Neue Werte in `hint_policy`** brauchen ein ADR, aber keinen Schemasprung (ältere Apps lesen sie als gesperrt).
