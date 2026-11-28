# Pack-Signierschlüssel

Stand: 28.11.2026 · gilt für Packformat v1 (`contracts/pack-format-v1.md` §2, §7)

Jedes Manifest ist mit Ed25519 signiert. Die App vertraut nur Schlüsseln aus
`LittleBrother/App/TrustedPackKeys.swift`, die nicht widerrufen sind. Wer einen dort eingetragenen
privaten Schlüssel besitzt, kann allen installierten Apps beliebige Kameradaten unterschieben. Die
Schlüssel werden entsprechend behandelt.

## Grundregeln

- Private Schlüssel liegen **nie** im Repository, in CI-Logs, Tickets oder Chats. `.gitignore` schließt
  `*.key` und `*.pem` zusätzlich aus.
- `lbpipeline keygen` verweigert Ziele in einem Git-Arbeitsverzeichnis und überschreibt keine
  vorhandene Datei. `lbpipeline build` verweigert Schlüsseldateien im Repository oder mit Rechten
  weiter als `600`.
- Die Testschlüssel in `contracts/fixtures/test-keys.json` sind öffentlich bekannt. Sie dürfen nie in
  `TrustedPackKeys` stehen.
- Die Key-ID ist Teil jedes Manifests. Schema: `lb-pack-<umgebung>-<JJJJ-MM>`, z. B.
  `lb-pack-dev-2026-10`, später `lb-pack-prod-2027-01`.

## Ablage

| Schlüssel | Ablage | Zugriff |
|---|---|---|
| Entwicklung (`lb-pack-dev-…`) | `~/.config/littlebrother/keys/<key-id>.key`, Verzeichnis `700`, Datei `600` | Entwicklerrechner |
| Produktion, aktiv | GitHub-Actions-Secret `LB_PACK_SIGNING_KEY` des täglichen Pipeline-Workflows; im Lauf als Datei `600` im temporären Verzeichnis des Runners, am Ende gelöscht | Pipeline-Workflow |
| Produktion, Ersatz | **offline**: verschlüsselter Datenträger bzw. Papier-Backup des Base64-Seeds an zwei getrennten Orten | nur für Rotation/Notfall |

Dateiformat: 32-Byte-Ed25519-Seed als Base64-Text mit Zeilenumbruch (roh 32 Byte wird ebenfalls
gelesen). Der öffentliche Schlüssel lässt sich jederzeit ableiten:

```sh
cd pipeline
uv run lbpipeline pubkey --key ~/.config/littlebrother/keys/lb-pack-dev-2026-10.key --key-id lb-pack-dev-2026-10
```

Liegt `$HOME` selbst in einem Git-Repository (Dotfiles), lehnt die Pipeline Schlüssel unter `~/.config`
ab. Dann ein Verzeichnis außerhalb wählen, z. B. `~/Library/Application Support/LittleBrother/keys`.

## Neuen Schlüssel erzeugen

```sh
cd pipeline
uv run lbpipeline keygen --key-id lb-pack-dev-2026-10 --out-dir ~/.config/littlebrother/keys
```

Ausgabe: Pfad der Schlüsseldatei, öffentlicher Schlüssel (Base64) und ein Swift-Snippet für
`TrustedPackKeys.trustStore`. Den öffentlichen Schlüssel einzutragen ist eine Codeänderung mit Review.

Aktuelle Schlüssel:

| Key-ID | Rolle | Öffentlicher Schlüssel (Base64) |
|---|---|---|
| `lb-pack-prod-2026-11` | Produktion (aktiv, GitHub Actions Secret & App-Seed) | `Ip9JzAxtui3uNdcG9m7wH4MTB10aITiUVk9Ym0+W39U=` |
| `lb-pack-backup-2026-11` | Produktion (Ersatz, offline verwahrt) | `F5GgALYYXfA0zXG7NVBgVcc1l3qP91nehF3aR86a3LI=` |

Der frühere Phase-1-Entwicklungsschlüssel `lb-pack-dev-2026-10` ist seit dem Wechsel auf den Produktions-Seed aus `trustedKeys` entfernt und in `revokedKeyIDs` eingetragen.

## Rotation (per App-Update)

Ein neuer Schlüssel wird erst vertraut, wenn eine App-Version ihn kennt. Deshalb immer in dieser
Reihenfolge:

1. **Neuen Schlüssel erzeugen** (`keygen`) und seinen öffentlichen Schlüssel **zusätzlich** in
   `TrustedPackKeys` eintragen. Der alte bleibt vertrauenswürdig.
2. **App-Update ausliefern** und abwarten, bis es breit installiert ist (Richtwert: Mehrheit der
   aktiven Installationen, mindestens zwei Wochen).
3. **Pipeline umstellen:** `--key`/`--key-id` auf den neuen Schlüssel, nächsten Build normal
   veröffentlichen. Das Änderungsgate vergleicht weiter gegen den letzten Build. Dessen Signatur kann
   die Pipeline mit dem neuen Schlüssel nicht prüfen; der Report vermerkt das als
   `previous_signature_checked: false`. Hash, Größen und Datenbank werden trotzdem geprüft.
4. **Alten Schlüssel widerrufen:** Key-ID in `TrustStore(revokedKeyIDs:)` aufnehmen und mit dem
   nächsten App-Update ausliefern. Danach den alten privaten Schlüssel vernichten.

Apps, die den neuen Schlüssel noch nicht kennen, lehnen neue Manifeste ab und behalten ihre letzte
gültige Generation. Das ist gewollt: Daten werden alt, aber nie unsigniert.

## Kompromittierung oder Verlust

- **Aktiver Schlüssel kompromittiert:** sofort keine Builds mehr mit ihm signieren. Auf den
  Ersatzschlüssel umstellen (er ist in der App schon vertrauenswürdig). Kompromittierte Key-ID per
  App-Update widerrufen, neuen Ersatzschlüssel erzeugen und ebenfalls per Update ausliefern. Bis zum
  Widerruf kann der Angreifer Manifeste mit höherer Generation signieren. Deshalb hat das App-Update
  dann höchste Priorität.
- **Aktiver Schlüssel verloren:** auf den Ersatzschlüssel umstellen, neuen Ersatz erzeugen, per Update
  ausliefern.
- **Beide verloren:** neue Schlüssel nur per App-Update. Bis dahin keine Pack-Updates; der Seed-Pack und
  bereits installierte Generationen bleiben nutzbar.

`TrustedPackKeys` enthält den Produktionsschlüssel (`lb-pack-prod-2026-11`) und den offline gelagerten
Ersatzschlüssel (`lb-pack-backup-2026-11`); der frühere Entwicklungsschlüssel `lb-pack-dev-2026-10`
ist widerrufen.

Eine Schlüsselhierarchie (Root signiert Schlüsselbund) ist für Phase 2 vorgesehen (ADR 0003, noch
nicht geschrieben).
