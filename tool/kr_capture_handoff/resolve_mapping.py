"""Resolve a privately designated Scout mapping without importing any records."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
from urllib.request import urlopen


CATALOG = Path(__file__).resolve().parents[2] / "data/factor-mappings"
REMOTE = "https://raw.githubusercontent.com/The-team-seomin3/umacapture"
LIMIT = 4 * 1024 * 1024


def require(condition, message):
    if not condition:
        raise ValueError(message)


def unique(items):
    result = dict(items)
    require(len(result) == len(items), "Duplicate JSON key")
    return result


def document(raw):
    obj = json.loads(raw.decode("utf-8"), object_pairs_hook=unique)
    require(isinstance(obj, dict), "Expected a JSON object")
    return obj


def read_catalog(path, revision):
    if revision is None:
        return (CATALOG / path).read_bytes()
    with urlopen(f"{REMOTE}/{revision}/data/factor-mappings/{path}", timeout=20) as response:
        data = response.read(LIMIT + 1)
    require(len(data) <= LIMIT, "Catalog download too large")
    return data


def schema_one(obj):
    return isinstance(obj, dict) and type(obj.get("schema_version")) is int and obj["schema_version"] == 1


def lookup(namespace, revision):
    index = document(read_catalog("index.json", revision))
    require(schema_one(index) and isinstance(index.get("mappings"), list), "Invalid mapping index")
    matches = []
    for item in index["mappings"]:
        require(schema_one(item), "Unsupported mapping schema")
        region, version = item["region"], item["recognizer_version"]
        require(item["mapping_namespace"] == f"umacapture/{region}/recognizer@{version}",
                "Inconsistent index namespace")
        if item["mapping_namespace"] == namespace:
            matches.append(item["path"])
    require(len(matches) == 1, "Missing or ambiguous module in catalog")
    path = matches[0]
    require(isinstance(path, str) and re.fullmatch(r"(?:[A-Za-z0-9_-]+/)+factor-sid-map\.json", path),
            "Invalid catalog path")
    return read_catalog(path, revision)


def verify(raw, namespace, digest):
    require(hashlib.sha256(raw).hexdigest() == digest, "Mapping digest mismatch")
    data = document(raw)
    require(schema_one(data) and set(data) == {"schema_version", "mapping_namespace", "entries"}
            and data["mapping_namespace"] == namespace and isinstance(data["entries"], list),
            "Wrong mapping namespace or schema")
    sids, ids = set(), set()
    for row in data["entries"]:
        require(isinstance(row, dict) and set(row) == {"sid", "representative_factor_id"}, "Invalid entry")
        sid, gid = row["sid"], row["representative_factor_id"]
        require(type(sid) is int and 0 <= sid < 2**63 and sid not in sids
                and type(gid) is int and 0 < gid < 2**63 and gid not in ids, "Invalid or duplicate ID")
        sids.add(sid)
        ids.add(gid)
    require(0 in sids, "Missing SID 0")


def resolve(namespace, digest, cache, revision=None):
    require(re.fullmatch(r"umacapture/[A-Za-z0-9_-]+/recognizer@[^\s@]+", namespace),
            "Expected a versioned recognizer namespace")
    require(re.fullmatch("[0-9a-f]{64}", digest), "Expected independent SHA-256 pin")
    require(revision is None or re.fullmatch("[0-9a-f]{40}", revision), "Expected a full commit SHA")
    target = cache.absolute() / (digest + ".json")
    if not target.exists():
        raw = lookup(namespace, revision)
        verify(raw, namespace, digest)
        target.parent.mkdir(parents=True, exist_ok=True)
        # Install a complete file without replacing a concurrent writer's entry.
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as staged:
            temp = Path(staged.name)
        try:
            temp.write_bytes(raw)
            try:
                os.link(temp, target)
            except FileExistsError:
                pass
        finally:
            temp.unlink()
    require(not target.is_symlink() and target.is_file(), "Invalid cache entry")
    verify(target.read_bytes(), namespace, digest)
    return {"mapping": str(target), "mapping_sha256": digest,
            "mapping_id": "sha256:" + digest, "mapping_namespace": namespace}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--namespace", required=True)
    parser.add_argument("--expected-mapping-sha256", required=True)
    parser.add_argument("--cache-dir", type=Path, required=True)
    parser.add_argument("--revision", help="Fetch on a cache miss from this full public umacapture commit")
    args = parser.parse_args()
    try:
        print(json.dumps(resolve(args.namespace, args.expected_mapping_sha256, args.cache_dir, args.revision)))
    except (ValueError, KeyError, OSError) as error:
        sys.exit(f"Mapping resolution failed: {error}")


if __name__ == "__main__":
    main()
