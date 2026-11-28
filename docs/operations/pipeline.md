# Datenpipeline – Betrieb

Stand: 28.11.2026 · Code: `pipeline/` (Python 3.14, pyosmium 4.3.1, uv) · Vertrag: `contracts/pack-format-v1.md`
Schlüssel: `docs/operations/pack-signing.md`

Die Pipeline macht aus dem Geofabrik-Extrakt Deutschland einen signierten Kamerapack. Sie läuft
einmal täglich um 04:15 UTC als GitHub-Actions-Workflow, außerdem außerplanmäßig nach einem Takedown
(manueller Start). Der Workflow lädt den Extrakt jedes Mal neu, holt den zuletzt veröffentlichten Stand
für die Gates aus Cloudflare R2, baut, prüft mit `verify` und veröffentlicht nach R2. Die Befehle unten
beschreiben denselben Ablauf auf einem eigenen Rechner. Einen eigenen Alarm enthält der Workflow nicht
(siehe „Überwachung und Alarm“).

## Einrichtung (einmalig)

```sh
cd pipeline
uv sync                                   # legt .venv an (Python 3.14.8, Versionen aus uv.lock)
mkdir -p data && cd data                  # pipeline/data/ ist gitignored
curl -fLO https://download.geofabrik.de/europe/germany-latest.osm.pbf
curl -fLO https://download.geofabrik.de/europe/germany-latest.osm.pbf.md5 && md5sum -c germany-latest.osm.pbf.md5   # macOS: md5 -r
curl -fLO https://download.geofabrik.de/europe/germany.poly
curl -fL  https://download.geofabrik.de/europe/germany-updates/state.txt -o germany-updates-state.txt
```

Signierschlüssel siehe `pack-signing.md`. Der Job-Benutzer braucht nur Lesezugriff auf seine
Schlüsseldatei (`600`).

Verzeichnisse auf dem Pipeline-Rechner:

| Pfad | Inhalt |
|---|---|
| `pipeline/data/` | PBF (≈ 4,9 GB), `germany.poly`, `germany-updates-state.txt` |
| `pipeline/out/DE/` | Ergebnis des letzten Builds (`manifest.json`, `DE-<gen>.lbpack`, `report.json`) |
| `pipeline/out/published/DE/` | Kopie dessen, was zuletzt hochgeladen wurde – Vergleichsbasis der Gates |
| `pipeline/config/denylist.csv` | Takedowns (im Repository, mit Review) |

## Täglicher Ablauf

```sh
cd pipeline
D=data; KEY=/pfad/zum/lb-pack-prod-….key; KEY_ID=lb-pack-prod-…; PUB=<Base64>

# 1. PBF fortschreiben (liest Server und Stand aus dem PBF-Kopf; Rückgabe 1 = noch nicht aktuell)
for i in 1 2 3; do uv run pyosmium-up-to-date -v "$D/germany-latest.osm.pbf" && break; [ $? -eq 1 ] || exit 1; done

# 2. state.txt aus dem aktualisierten Kopf schreiben (build prüft, dass beide übereinstimmen)
uv run lbpipeline state --input "$D/germany-latest.osm.pbf" --out "$D/germany-updates-state.txt"

# 3. Bauen, mit Gates gegen den zuletzt veröffentlichten Stand
uv run lbpipeline build --input "$D/germany-latest.osm.pbf" --state "$D/germany-updates-state.txt" \
  --poly "$D/germany.poly" --denylist config/denylist.csv \
  --key "$KEY" --key-id "$KEY_ID" --previous-pack out/published/DE --out out/DE

# 4. Unabhängig prüfen, wie die App es tut
uv run lbpipeline verify --dir out/DE --public-key "$PUB" --key-id "$KEY_ID"

# 5. Hochladen (siehe Hosting), danach Vergleichsbasis fortschreiben
rsync -a --delete out/DE/ out/published/DE/
```

`pyosmium-up-to-date` überschreibt die PBF nur bei Erfolg. Ohne Zwischenstände reicht ein Lauf pro Tag;
bei längeren Pausen holt die Schleife bis zu 3 × 1 GB Diffs nach. Wenn die PBF älter als etwa eine
Woche ist, lieber neu herunterladen.

### Exit-Codes von `lbpipeline`

| Code | Bedeutung | Reaktion |
|---|---|---|
| 0 | veröffentlicht nach `--out` | hochladen |
| 1 | Fehler (Eingabe fehlt oder unlesbar, Schlüssel, Denylist fehlerhaft, `state.txt` ≠ PBF-Kopf, vorheriger Pack ungültig, Generation nicht steigend) | Alarm, nichts hochladen |
| 2 | Aufruffehler | Alarm |
| 3 | Qualitätsgate angehalten; `--out` unverändert, Report in `out/DE.halted-report.json` | Alarm, manuelle Prüfung |

### Qualitätsgates (Kurzfassung)

| Gate | Halt bei | Freigabe |
|---|---|---|
| `change_net` | Nettoänderung > 2 % gegenüber `--previous-pack` | `--accept-changes` nach Prüfung |
| `change_added` / `change_removed` | > 500 Neuanlagen bzw. Löschungen | `--accept-changes` nach Prüfung |
| `location_quality` | > 1 % der Kandidaten mit ungültiger Koordinate oder außerhalb von `germany.poly` | keine; Ursache beheben |
| `records_present` | 0 Datensätze | keine |
| `signature_roundtrip` | Umschlag, Signatur, SHA-256, Größen, Entpacken, `quick_check`, `pack_meta` | keine |
| `attribution` | Lizenz/Attribution fehlt | keine |
| `record_roundtrip` | zurückgelesene Datensätze weichen ab | keine |

Ein angehaltener Build wird nie halb veröffentlicht: Die Pipeline baut in einem Staging-Verzeichnis
neben `--out` und tauscht erst nach allen Gates. `--accept-changes` ist eine bewusste menschliche
Entscheidung (z. B. nach einem OSM-Massenimport, der geprüft wurde). Bei Verdacht auf Vandalismus nicht
freigeben, sondern abwarten, bis OSM revertiert hat, oder betroffene Objekte über die Denylist
zurückhalten.

## Schutzfilter

Drei Filter brauchen die Umgebung einer Kamera und laufen nach allen tagbasierten Filtern, nach
Polygon und Denylist (Code: `pipeline/src/lbpipeline/protection.py`). Schwellen stehen als Konstanten
im Code und mit allen Zählwerten in `report.json` → `protection`.

| Filter | Regel | Wirkung | Begründung |
|---|---|---|---|
| Militär (`military_area`) | Kamera innerhalb oder höchstens **100 m** entfernt von `landuse=military` oder `military=*` (Fläche, Linie oder Punkt). Nicht: `military=no`/`bombcrater` und Objekte mit `historic`, `ruins`, `disused`, `abandoned` (≠ `no`) bzw. `building=ruins` | Ausschluss | § 109g StGB (sicherheitsgefährdendes Abbilden). Weltkriegsbunker und Schützengräben sind keine militärischen Einrichtungen. Luftschutz- und Hochbunker ohne Historik-Tag bleiben vorsorglich im Filter |
| Wohngebäude (`residential_private`) | Kamera innerhalb, auf dem Umriss oder höchstens **2 m** entfernt von `building=house\|detached\|semidetached_house\|terrace\|residential\|apartments\|bungalow\|farm\|houseboat\|static_caravan` (Way oder Multipolygon; Innenhöfe zählen nicht als innen) **und** kein öffentlicher Betreiber | Ausschluss | `surveillance=public` beschreibt die überwachte Fläche, nicht den Betreiber; Hauskameras sind personenbezogen (Apple 5.1.1(viii)). Bis 2 m liegen fast nur Wand-, Decken- und Klingelkameras, danach nehmen Mast- und Laternenkameras auf dem Gehweg zu |
| Blitzer-Nähe | Kamera höchstens **100 m** von `highway=speed_camera`, einem Node mit `enforcement`, einem Node-Mitglied einer `type=enforcement`-Relation oder einem als Blitzer ausgeschlossenen Kamera-Node | bleibt im Pack, `hint_policy` wird `suppressed_near_enforcement`; `zone` behält den OSM-Wert | § 23 Abs. 1c StVO; Verkehrs-Taggings sind lückenhaft. Eigener Ausschlussgrund seit Pack-Schema 2 (ADR 0001): Die App löst dafür nie Hinweise aus (`WarningPolicy.nearSpeedEnforcement`), zusätzlich zu `zone=traffic` und ALPR. 100 m = Standard-Hinweisradius |

**Öffentlicher Betreiber** heißt: `operator:type` enthält `public`, `government`, `municipal`, `state`
oder `federal`, oder `operator` nennt eine Behörde bzw. Gebietskörperschaft (Polizei, Ministerium,
Bundes-/Landes-/Ordnungs-/Bezirks-/Landratsamt, Staatsanwaltschaft, „Stadt X“, „Gemeinde X“,
„Landkreis X“, „Freistaat X“, „Land X“). Unternehmen in öffentlicher Hand (Wohnungsbau-, Verkehrs-,
Bahngesellschaften) zählen bewusst nicht. `operator` wird nur für diese Prüfung gelesen und gelangt nie
in Pack oder Report.

**Ablauf und Aufwand:** Die Pipeline liest die Umgebung gezielt statt alle Flächen Deutschlands zu
assemblieren: (1) getaggte Objekte per C++-Filter, von Wohngebäuden nur ID und ersten Node,
(2) Koordinaten dieser ersten Nodes, Gebäude bleiben nur in Rasterzellen (≈ 200 m) um Kamerakandidaten,
(3) Node-Listen der verbliebenen Gebäude und Relationsmitglieder, (4) deren Koordinaten. Militärobjekte
und Blitzer werden vollständig gelesen (wenige Tausend). Das kostet fünf zusätzliche Durchläufe durch
die PBF, im DE-Lauf auf einem ruhigen Mac (10 Kerne, 16 GB) gut 2 Minuten bei ≈ 2,5 GB Spitzenspeicher,
unter starker Fremdlast bis ≈ 12 Minuten.

**Erster Build mit Schutzfiltern:** Gegenüber einem Pack ohne Filter entfallen ≈ 1.300 Kameras; die
Änderungsgates halten an. Nach Prüfung des Reports (0 neu, Entfernungen = `military_area` +
`residential_private`) einmalig mit `--accept-changes` freigeben.

**Grenzen:** Ein Wohngebäude, dessen erster Node mehr als ≈ 190 m von der Kamera entfernt ist, wird nicht
gelesen (sehr lange Gebäudekomplexe); im DE-Bestand lag der weiteste erste Node eines getroffenen Gebäudes
bei 141 m. Defekte Multipolygone (offene Ringe) können „innen“ falsch bewerten; der Randabstand wirkt
trotzdem. Gebäude als Relation vom Typ `building` zählen nur über Mitglieder mit Rolle `outline`.

## Hosting

Die Packs liegen statisch in Cloudflare R2 und sind unter `https://packs.little-brother.de` erreichbar,
der Basis-URL der App (`LB_PACK_BASE_URL`). Vorgaben: Hosting in der EU, HTTPS, ohne dauerhafte IP-Logs
(auch nicht beim CDN), keine Redirects auf andere Hosts, keine Query-Parameter, keine Cookies. Layout
relativ zur Basis-URL:

```text
v1/packs/DE/manifest.json              Cache-Control: no-cache (Revalidierung per ETag)
v1/packs/DE/DE-<generation>.lbpack     Cache-Control: public, max-age=31536000, immutable
```

Upload-Reihenfolge (so auch im Workflow):

1. Pack-Datei `DE-<generation>.lbpack` hochladen und per HEAD Größe prüfen.
2. **Zuletzt** `manifest.json` hochladen. Erst dieser Schritt macht die neue Generation sichtbar; ein
   Abbruch vorher schadet nicht.
3. Alte Pack-Dateien frühestens 48 h später löschen, damit laufende Downloads nicht ins Leere gehen.
   Mindestens die vorletzte Generation behalten.

`report.json` wird nicht veröffentlicht. Es bleibt beim Betreiber als Nachweis.

## Überwachung und Alarm

Alarm an den Betreiber, wenn

- der tägliche Job nicht oder mit Exit-Code ≠ 0 endet (insbesondere 3 = Gate angehalten),
- das **öffentlich abrufbare** Manifest älter als 48 h ist. Prüfung von außen, z. B.:

  ```sh
  curl -fsS https://packs.little-brother.de/v1/packs/DE/manifest.json | jq -r .payload | base64 -d | jq -r .created_at
  ```

- `report.json` Warnungen enthält (Pack > 25 MB komprimiert = Auslöser für ein Redesign;
  fällige Prüftermine der Denylist).

## Takedown (Denylist)

1. Zeile in `pipeline/config/denylist.csv` ergänzen: `node/<id>,<Grund ohne Personendaten>,<heute>,<Prüftermin>`.
2. Commit mit Review.
3. Außerplanmäßigen Build wie oben starten. Eine einzelne Entfernung passiert die Änderungsgates.
4. Nach Upload prüfen: `report.json` → `denylist.matched`.

Fehlerhafte Denylist-Zeilen brechen den Build ab (Exit 1), damit kein Takedown stillschweigend
verloren geht. Aus demselben Grund wendet `lbpipeline build` ohne `--denylist` die eingecheckte
`pipeline/config/denylist.csv` an; `report.json` → `denylist.file`/`entries` zeigt, welche Liste galt.
Fällige Prüftermine erscheinen als Warnung im Report.

## Seed-Pack für ein App-Release

Vor einem Release den aktuellen, verifizierten Build ins App-Bundle übernehmen:

```sh
uv run lbpipeline export-seed --dir out/published/DE --to ../LittleBrother/Resources/SeedPack --public-key "$PUB"
```

Kopiert `manifest.json` als `seed-DE.manifest.json` und die Pack-Datei, entfernt ältere `.lbpack`
im Ziel und prüft das Ziel erneut. Xcode kopiert beide Dateien flach ins Bundle-Root.

## Datenschutz im Betrieb

- Die Pipeline protokolliert nur Zählwerte, keine Koordinaten, Kamera-IDs oder Tag-Freitexte.
- `report.json` enthält je Tag höchstens die 50 häufigsten Rohwerte. Freitext-Ausreißer gehen nur als
  Summe ein.
- Übernommen werden nur Allowlist-Tags (Typ, Montage, Zone, Bereich, Richtung, ALPR, OSM-Referenz,
  -Version, -Zeitstempel). Betreiber, Namen, Kontakte und Beschreibungen gelangen nie in den Pack.
  `operator`/`operator:type` werden nur für den Wohngebäudefilter gelesen.
