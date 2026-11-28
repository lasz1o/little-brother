from __future__ import annotations

import json

from lbpipeline.contracts import PACK_SCHEMA, camera_id, contracts_dir, enum_names, enum_value, enums, pack_schema_sql


def test_uuid5_matches_contract_examples(test_keys: dict) -> None:
    for name, expected in test_keys["uuid5_examples"].items():
        node_id = int(name.removeprefix("osm:node:"))
        assert camera_id(node_id) == expected
        assert camera_id(node_id) == camera_id(node_id).lower()


def test_enums_are_loaded_verbatim_from_contract() -> None:
    raw = json.loads((contracts_dir() / "enums.json").read_text(encoding="utf-8"))
    expected = {group: values for group, values in raw.items() if not group.startswith("_")}
    assert enums() == expected
    for group, values in expected.items():
        for name, number in values.items():
            assert enum_value(group, name) == number
            assert enum_names(group)[number] == name


def test_schema_is_contract_file() -> None:
    sql = pack_schema_sql()
    assert sql == (contracts_dir() / f"pack-schema-v{PACK_SCHEMA}.sql").read_text(encoding="utf-8")
    assert "CREATE TABLE camera" in sql and "camera_rtree USING rtree" in sql
    assert "hint_policy INTEGER NOT NULL" in sql and "hint_policy INTEGER NOT NULL DEFAULT" not in sql
    assert "hint_policy" not in pack_schema_sql(1)


def test_hint_policy_group() -> None:
    """Nur `allowed` = 0 lässt Hinweise zu; `suppressed_other` ist der Sammel- und Fallbackwert (ADR 0001)."""
    assert enums()["hint_policy"] == {"allowed": 0, "suppressed_near_enforcement": 1, "suppressed_other": 99}
