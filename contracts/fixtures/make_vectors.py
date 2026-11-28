"""Erzeugt sprachübergreifende Testvektoren für contracts/fixtures (nur Testschlüssel)."""
import base64
import hashlib
import json
import sqlite3
import sys
import uuid
import zlib
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization

root = Path(sys.argv[1])
out = root / "contracts" / "fixtures"
(out / "pack").mkdir(parents=True, exist_ok=True)

NAMESPACE = uuid.UUID("56fd9733-30d7-4375-a2dc-2cc9cba5c104")
SEED = bytes(range(32))  # deterministischer TESTschlüssel – niemals produktiv
KEY_ID = "lb-test-vector-1"
key = Ed25519PrivateKey.from_private_bytes(SEED)
pub = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)

SEED2 = bytes(range(32, 64))
key2 = Ed25519PrivateKey.from_private_bytes(SEED2)
pub2 = key2.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def b64(b: bytes) -> str:
    return base64.b64encode(b).decode("ascii")


def message(purpose: str, payload: bytes) -> bytes:
    return b"LBSIG1\x00" + purpose.encode("utf-8") + b"\x00" + payload


def envelope(purpose: str, payload: bytes, signer=key, key_id=KEY_ID, sign_purpose=None) -> dict:
    sig = signer.sign(message(sign_purpose or purpose, payload))
    return {
        "format": "lb-signed-envelope",
        "version": 1,
        "purpose": purpose,
        "key_id": key_id,
        "payload": b64(payload),
        "signature": b64(sig),
    }


def dump(name: str, obj) -> None:
    (out / name).write_text(json.dumps(obj, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


# --- Mini-Pack mit drei Kameras -------------------------------------------------------
PACK_SCHEMA = 2
schema = (root / "contracts" / f"pack-schema-v{PACK_SCHEMA}.sql").read_text(encoding="utf-8")
GENERATION = 1000
db_path = out / "pack" / "fixture.sqlite"
if db_path.exists():
    db_path.unlink()
con = sqlite3.connect(db_path)
con.executescript(schema)
cams = [
    # node, lat, lon, type, mount, zone, area, direction, alpr, hint_policy
    # 101: Zone town, aber nahe einem Blitzer (hint_policy suppressed_near_enforcement, ADR 0001).
    (101, 52.520008, 13.404954, 2, 1, 1, 1, None, 0, 1),
    (102, 52.521000, 13.406000, 1, 2, 3, 1, 90.0, 1, 0),
    (103, 48.137154, 11.576124, 0, 0, 0, 2, None, 0, 0),
]
for i, (node, lat, lon, ctype, mount, zone, area, direction, alpr, hint_policy) in enumerate(cams, start=1):
    cid = str(uuid.uuid5(NAMESPACE, f"osm:node:{node}"))
    con.execute(
        "INSERT INTO camera (row_id,id,latitude,longitude,status,camera_type,mount_type,zone,area,"
        "direction_degrees,alpr,source_kind,source_ref,source_version,source_updated_at,confirmation_count,"
        "last_confirmed_at,hint_policy) VALUES (?,?,?,?,1,?,?,?,?,?,?,1,?,3,1760000000,0,NULL,?)",
        (i, cid, lat, lon, ctype, mount, zone, area, direction, alpr, f"node/{node}", hint_policy),
    )
    con.execute("INSERT INTO camera_rtree VALUES (?,?,?,?,?)", (i, lat, lat, lon, lon))
meta = {
    "pack_schema": str(PACK_SCHEMA),
    "country_code": "DE",
    "generation": str(GENERATION),
    "created_at": "2026-10-17T11:00:00Z",
    "source_snapshot_at": "2026-10-16T20:21:02Z",
    "record_count": str(len(cams)),
    "license": "ODbL-1.0",
    "attribution": "© OpenStreetMap-Mitwirkende",
}
con.executemany("INSERT INTO pack_meta VALUES (?,?)", meta.items())
con.commit()
con.execute("VACUUM")
con.close()
raw = db_path.read_bytes()
db_path.unlink()
comp = zlib.compressobj(9, zlib.DEFLATED, -15)
packed = comp.compress(raw) + comp.flush()
pack_name = f"DE-{GENERATION}.lbpack"
(out / "pack" / pack_name).write_bytes(packed)

manifest_payload = {
    "manifest_version": 1,
    "country": "DE",
    "generation": GENERATION,
    "created_at": "2026-10-17T11:00:00Z",
    "source": {
        "name": "OpenStreetMap",
        "snapshot_at": "2026-10-16T20:21:02Z",
        "license": "ODbL-1.0",
        "attribution": "© OpenStreetMap-Mitwirkende",
        "snapshot_url": None,
    },
    "pack": {
        "path": pack_name,
        "format": "sqlite3+deflate-raw",
        "pack_schema": PACK_SCHEMA,
        "sha256": hashlib.sha256(packed).hexdigest(),
        "compressed_size": len(packed),
        "uncompressed_size": len(raw),
        "record_count": len(cams),
    },
}
payload = json.dumps(manifest_payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
dump("pack/manifest.json", envelope("pack-manifest", payload))

# --- Negativvektoren ----------------------------------------------------------------
tampered = bytearray(payload)
tampered[payload.index(b'"generation":') + 13] ^= 0x01
bad_payload = envelope("pack-manifest", payload)
bad_payload["payload"] = b64(bytes(tampered))
dump("envelope-tampered-payload.json", bad_payload)

dump("envelope-wrong-purpose.json", envelope("pack-manifest", payload, sign_purpose="config"))
dump("envelope-unknown-key.json", envelope("pack-manifest", payload, signer=key2, key_id="lb-test-vector-unknown"))
dump("envelope-wrong-key-same-id.json", envelope("pack-manifest", payload, signer=key2))

dump(
    "test-keys.json",
    {
        "_comment": "NUR für Tests. Diese Schlüssel sind öffentlich bekannt und dürfen nie produktiv vertraut werden.",
        "trusted": {KEY_ID: b64(pub)},
        "untrusted": {"lb-test-vector-unknown": b64(pub2)},
        "private_seeds_for_tests_only": {KEY_ID: b64(SEED), "lb-test-vector-unknown": b64(SEED2)},
        "uuid5_examples": {f"osm:node:{n}": str(uuid.uuid5(NAMESPACE, f"osm:node:{n}")) for n in (101, 102, 103)},
    },
)
print("ok", len(raw), len(packed), hashlib.sha256(packed).hexdigest())
