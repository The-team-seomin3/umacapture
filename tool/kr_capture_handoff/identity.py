"""Bind explicit, reviewed Windows observations to the Linux producer inputs."""
from contextlib import closing
import io
import json
from pathlib import Path
import sqlite3
import zipfile

from tool.kr_representative_identity.prepare_role_evidence import nonempty, position_state, sha256


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def encode(value):
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, allow_nan=False) + "\n").encode()


def archive(files):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w") as z:
        for name, data in sorted(files.items()):
            member = zipfile.ZipInfo(name)
            member.create_system = 3
            member.external_attr = 0o100600 << 16
            z.writestr(member, data)
    raw = stream.getvalue()
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require({name: z.read(name) for name in z.namelist()} == files, "ZIP readback failed")
    return raw


def provenance(plan, batch, version, card_hash):
    evidence = plan["provenance"]
    require(evidence["batch"] == batch and nonempty(evidence["basis"]), "Missing batch-specific basis")
    require(evidence["recognizer_version"] == version, "Recognizer version mismatch")
    mode = evidence["mode"]
    if mode == "owner":
        require(nonempty(evidence["approval"]), "Missing explicit owner approval")
    elif mode == "session":
        require(evidence["before"] == evidence["after"] == card_hash, "Session list mismatch")
    elif mode == "installation":
        require(evidence["continuous_fresh_process"] is True and evidence["baseline_list"] == card_hash,
                "Installation continuity not verified")
        require(evidence["baseline_model"] == sha256(Path(plan["character_model"]).read_bytes()),
                "Installation model mismatch")
    else:
        raise ValueError("Unknown provenance route")
    return evidence


def package(plan, batch, exports, comparisons):
    cards = Path(plan["card_list"]).read_bytes()
    card_hash = sha256(cards)
    require(card_hash == plan["card_list_sha256"], "Card list digest mismatch")
    ordered = json.loads(cards)
    require(isinstance(ordered, list) and ordered, "Ordered list required")
    lookup = Path(plan["lookup"]).resolve(strict=True)
    lookup_hash = plan["lookup_sha256"]

    def check_lookup():
        require(not any(Path(str(lookup) + s).exists() for s in ("-wal", "-shm", "-journal"))
                and sha256(lookup.read_bytes()) == lookup_hash, "Expected pinned standalone lookup")

    check_lookup()
    reviewed = plan["observations"]
    require(set(reviewed) == set(exports), "Observation coverage mismatch")
    files, mapping, observations, details = {}, {}, [], []
    with closing(sqlite3.connect(lookup.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        require(db.execute("PRAGMA quick_check").fetchall() == [("ok",)], "Lookup integrity failed")
        require(db.execute("SELECT sqlite_schema_version, source_region FROM master_snapshot").fetchall()
                == [(2, "KR")], "Expected KR schema-2 snapshot")
        for i, (source, raw) in enumerate(sorted(exports.items()), 1):
            require(len(raw) <= 512 * 1024, "Record exceeds inventory limit")
            record = json.loads(raw)
            require(record["metadata"]["format_version"] == "2.0.0", "Unsupported Scout record format")
            evidence = provenance(plan, batch, record["metadata"]["recognizer_version"], card_hash)
            row = reviewed[source]
            key = "sha256:" + sha256(raw)
            require(row["record_sha256"] == sha256(raw), "Review the current export digest")
            state, reason = position_state(record["trainee"], row, len(ordered))
            require(state == "confirmed", reason)
            pos = row["position"]
            card = ordered[pos]["gid"]
            require(type(card) is int and card > 0, "Invalid card ID")
            actual = db.execute(
                "SELECT c.chara_id,n.name_ko,p.outfit_name_ko FROM character_card c "
                "JOIN character n USING(chara_id) JOIN card_profile p USING(card_id) WHERE c.card_id=?",
                (card,),
            ).fetchall()
            labels = row["character_name_ko"], row["outfit_name_ko"]
            require(len(actual) == 1 and all(map(nonempty, labels)) and actual[0][1:] == labels,
                    "Reviewed header does not match KR lookup")
            chara = actual[0][0]
            require(type(chara) is int and chara > 0, "Invalid character ID")
            mapping[pos] = dict(position=pos, card_id=card, chara_id=chara, basis=evidence["basis"])
            observation = dict(capture_key=key, position=pos, basis=row["basis"])
            if row.get("factor_tab_prediction") is not None:
                observation["factor_tab_prediction"] = row["factor_tab_prediction"]
            observations.append(observation)
            files[f"capture-{i:02}/record-kr.json"] = raw
            groups = record["factors"]
            details.append(dict(source_sha256=source, capture_key=key, position=pos,
                                captured_date=record["metadata"]["captured_date"],
                                groups={g: len(rows) for g, rows in groups.items()},
                                sid_zero=sum(r["id"] == 0 for rows in groups.values() for r in rows)))
    check_lookup()
    records = archive(files)
    require(len(records) <= 8 * 1024 * 1024, "Inventory archive too large")
    pins = dict(schema_version=1, card_list_sha256=card_hash)
    bridge = dict(**pins, kr_lookup_sha256=lookup_hash, entries=list(mapping.values()))
    obs = dict(**pins, records_sha256=sha256(records), entries=observations)
    receipt = dict(**pins, batch=batch, records_sha256=sha256(records), lookup_sha256=lookup_hash,
                   provenance=evidence, entries=details, comparison=comparisons,
                   nonfactor_values="Preserved, not validated for consumption", evaluator="pending")
    return archive({"records.zip": records, "character_card_info.json": cards, "bridge.json": encode(bridge),
                    "observations.json": encode(obs), "owner-identity-receipt.json": encode(receipt)})
