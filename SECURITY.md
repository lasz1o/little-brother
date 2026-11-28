# Sicherheitshinweise (Security Policy)

## Unterstützte Versionen

Sicherheitskorrekturen erscheinen jeweils für die aktuelle Hauptversion aus dem
Branch `main` sowie das jüngste App-Store- bzw. TestFlight-Release.

## Sicherheitslücke melden

Bitte melde Sicherheitsprobleme **nicht** über ein öffentliches GitHub-Issue,
sondern vertraulich über:

- **GitHub Security Advisories:**
  <https://github.com/lasz1o/little-brother/security/advisories/new>
- **Projekt-Website / Kontakt:**
  <https://little-brother.de/support>

Hilfreich sind eine kurze Beschreibung des Problems, betroffene Dateien oder
Build-Nummern sowie Schritte zur Reproduktion.

## Geltungsbereich (Scope)

Besonders relevant sind Meldungen zu:

- Verifikation und Entpacken signierter Kamerapacks (`Ed25519`, SHA-256,
  Decompression-Limits, Downgrade-Schutz, SQLite-Parsing),
- versehentlichem Abfluss von Standortdaten in Logs, Netzwerkanfragen oder
  Live Activities,
- Build- und Daten-Pipeline (`pipeline/`).

Private Signierschlüssel für Kamerapacks werden niemals in diesem Repository
gespeichert (siehe `docs/operations/pack-signing.md`).
