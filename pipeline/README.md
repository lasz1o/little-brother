# lbpipeline

Datenpipeline für LittleBrother: Geofabrik-Extrakt Deutschland → gefilterte OSM-Kameras →
SQLite-Pack (raw DEFLATE) + Ed25519-signiertes Manifest + `report.json`.

- Vertrag: `../contracts/pack-format-v1.md`, `../contracts/pack-schema-v2.sql` (ältere: `pack-schema-v1.sql`), `../contracts/enums.json`
- Betrieb: `../docs/operations/pipeline.md` · Schlüssel: `../docs/operations/pack-signing.md`

```sh
uv sync
uv run lbpipeline --help          # keygen, pubkey, build, verify, export-seed, state
uv run pytest                     # ohne große PBF; LBPIPELINE_DATA_DIR=… aktiviert den Test mit germany.poly
uv run ruff check && uv run ruff format --check
```

`data/` (Eingaben) und `out/` (Builds) sind gitignored. Signierschlüssel liegen nie im Repository.
