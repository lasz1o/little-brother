# LittleBrother

**Big Brother schaut zu – LittleBrother zeigt dir, wo.**  
*Native, offline-first iPhone app showing known public surveillance cameras in Germany from OpenStreetMap – with local proximity alerts, no account, no tracking, and no ads.*

- **App Store:** [LittleBrother im App Store](https://apps.apple.com/de/app/id6828369675) (iPhone, ab iOS 26.5, Deutschland)
- **Website:** [little-brother.de](https://little-brother.de)
- **Daten & ODbL-Download:** [little-brother.de/daten](https://little-brother.de/daten)
- **Code-Lizenz:** [Apache-2.0](LICENSE) ([NOTICE](NOTICE)) · **Kameradaten:** [ODbL 1.0](LICENSES/DATA-ODbL-1.0.md) · **Markenhinweis:** [TRADEMARKS.md](TRADEMARKS.md)

---

## Grundsätze

- **Lokal statt Tracking:** Karte, Umgebungsliste, Hinweise und die experimentelle Kamerabrillen-Suche laufen vollständig auf dem iPhone. Standort- oder Bluetooth-Daten werden niemals automatisch übertragen.
- **Kein Konto, kein Tracking, keine Werbung:** Keine Analyse-SDKs, kein Fingerprinting, kein Login.
- **Verifizierte Kamerapacks:** Datenpakete werden aus OpenStreetMap erzeugt, mit **Ed25519** signiert und per **SHA-256** sowie Downgrade-Schutz auf dem Gerät geprüft.
- **Schutzfilter:** Private Hauskameras, militärische Bereiche und Blitzer-Umgebungen werden bereits in der Datenpipeline gefiltert bzw. für Hinweise gesperrt.
- **Zweisprachig & barrierefrei:** Vollständig auf Deutsch und Englisch, optimiert für Dynamic Type und VoiceOver.

## Projektstruktur

| Pfad | Inhalt |
|---|---|
| `LittleBrother/` | iOS-App-Target (SwiftUI, MapKit, Core Location, CoreBluetooth, UserNotifications) |
| `Packages/LittleBrotherKit/` | Swift Package mit `LBDomain` (Fachkern), `LBData` (Signatur-/Hash-Prüfung, SQLite/R-Tree), `LBAppCore` (Feature-Modelle, Hinweis-Engine) und `LBLiveActivity` |
| `LittleBrotherLiveActivity/` | Widget-Extension für die Live Activity der Unterwegs-Sitzung (Sperrbildschirm & Dynamic Island) |
| `LiveActivityShared/` | Gemeinsamer Code für App und Extension (`LiveActivityIntent`) |
| `LittleBrotherUITests/` | Automatisierte UI-, Sprach- und Barrierefreiheitstests im Fixture-Modus |
| `pipeline/` | Python-Datenpipeline (`lbpipeline`): OSM-Extrakt → Schutzfilter → signierter `.lbpack` |
| `contracts/` | Packformat, SQLite-Schemata, Enums und Cross-Language-Testvektoren (Python ↔ Swift) |
| `Config/` | Info.plist-Konfiguration und GPX-Simulation |
| `docs/` | [ADRs](docs/adr/), [Pipeline-Betrieb](docs/operations/pipeline.md) und [Pack-Signierung](docs/operations/pack-signing.md) |
| `.github/workflows/` | Workflow der täglichen Datenpipeline (in diesem Repository nur manuell startbar, ohne Zeitplan) |

## Voraussetzungen

- macOS mit Xcode (Swift 6) und einem iOS-Simulator (Deployment Target: iOS 26.5+)
- Für die Datenpipeline: [uv](https://docs.astral.sh/uv/) und Python 3.14

## App bauen & starten

1. `LittleBrother.xcodeproj` in Xcode öffnen.
2. Für eigene Builds auf physischen Geräten eigene Bundle-ID und eigenes Signing-Team setzen (siehe [TRADEMARKS.md](TRADEMARKS.md)).
3. Scheme `LittleBrother` wählen und im Simulator starten.

Der enthaltene Seed-Pack (`LittleBrother/Resources/SeedPack/`) liefert einen Offline-Datenstand für Deutschland. Neuere Datenstände lädt die App als signierte Packs von `https://packs.little-brother.de` (Build-Setting `LB_PACK_BASE_URL`). Ist das Build-Setting leer, bleibt es beim Seed-Pack.

### Launch-Argumente für Entwicklung & UI-Tests

| Argument | Wirkung |
|---|---|
| `-LBFixtureMode` | Synthetische Kameras um Berlin-Mitte, fester Standort, kein Netzwerk |
| `-LBFixtureDense` | Dichter Bestand zum Prüfen der Cluster-Aggregation (mit `-LBFixtureMode`) |
| `-LBFixtureStale` | Simulierter veralteter Datenstand (mit `-LBFixtureMode`) |
| `-LBFixtureGlasses <sz>` | Simulierte BLE-Kamerabrillen-Suche (`none`, `meta`, `definite`, `uncertain`, `bluetoothOff`, `denied`, `notDetermined`) |
| `-LBFixtureHideDebugTools` | Blendet Entwicklerwerkzeuge der Debug-Builds aus (für die Store-Screenshots) |

## Experimentelle Kamerabrillen-Suche

Ab Version 1.1 enthält LittleBrother einen eigenen Tab **Brillen**, der auf Wunsch im Vordergrund nach bekannten Bluetooth-Low-Energy-Werbesignalen von Kamerabrillen sucht – ohne Karte, ohne Richtungsangabe, ohne Verlauf und ohne Hintergrundsuche.

- **Grenzen:** Getragene Brillen funken oft nur beim Einschalten, Koppeln oder Herausnehmen aus dem Etui. „Nichts gefunden“ schließt keine Brille aus, und ein Signal belegt keine aktive Aufnahme.
- **Signaturkatalog:** Die Erkennungsregeln liegen versioniert in [`Packages/LittleBrotherKit/Sources/LBDomain/Resources/glasses-signatures-v1.json`](Packages/LittleBrotherKit/Sources/LBDomain/Resources/glasses-signatures-v1.json).
- **Freiwillige Berichte:** Nach einer Suche lässt sich optional ein stark gekürzter technischer Bericht (ohne Ort, Uhrzeit, Geräteadresse oder Klartext-Namen; Nutzdaten auf 8 Bytes gekürzt) per Vorlage [`.github/ISSUE_TEMPLATE/brillen-bericht.md`](.github/ISSUE_TEMPLATE/brillen-bericht.md) als GitHub-Issue, per Mail oder über die Zwischenablage teilen.

## Tests ausführen

```sh
# 1. Swift-Package-Tests (Domain, Pack-Verifikation, SQLite/R-Tree, Hinweis-Engine)
swift test --package-path Packages/LittleBrotherKit

# 2. Datenpipeline-Tests & Linting
(cd pipeline && uv sync && uv run pytest && uv run ruff check && uv run ruff format --check)

# 3. iOS-App- und UI-Tests im Simulator (UDID eines verfügbaren iPhone-Simulators einsetzen)
xcodebuild test \
  -project LittleBrother.xcodeproj \
  -scheme LittleBrother \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UDID>'
```

## Eigene Kamerapacks erzeugen

```sh
cd pipeline
uv sync
uv run lbpipeline keygen --key-id lb-pack-dev-local --out-dir ~/.config/littlebrother/keys
uv run lbpipeline build \
  --input data/germany-latest.osm.pbf \
  --state data/germany-updates-state.txt \
  --poly data/germany.poly \
  --key ~/.config/littlebrother/keys/lb-pack-dev-local.key \
  --key-id lb-pack-dev-local \
  --out out/DE
```

Eingabedaten (Geofabrik-Extrakt), Build-Ausgaben und private Signierschlüssel liegen **niemals** im Repository. Details zum Format und zur Schlüsselverwaltung stehen in [`contracts/pack-format-v1.md`](contracts/pack-format-v1.md), [`docs/operations/pipeline.md`](docs/operations/pipeline.md) und [`docs/operations/pack-signing.md`](docs/operations/pack-signing.md).

## Lizenzen, Marken & Sicherheit

- **Quellcode:** [Apache-Lizenz 2.0](LICENSE)
- **Kameradaten / Seed-Pack:** © OpenStreetMap-Mitwirkende, [ODbL 1.0](LICENSES/DATA-ODbL-1.0.md). Die Basiskarte stammt aus Apple MapKit (getrennte Quelle; keine Speicherung von Apple-Kartendaten).
- **Name & App-Icon:** Vom freien Code-Fork ausgenommen – Details in [TRADEMARKS.md](TRADEMARKS.md).
- **Sicherheitslücken:** Bitte vertraulich melden – siehe [SECURITY.md](SECURITY.md).
