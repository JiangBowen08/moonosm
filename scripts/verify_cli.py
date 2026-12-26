"""Exercise file CLI exit codes and output safety using synthetic PBF bytes.

Usage: python scripts/verify_cli.py [--moon PATH_TO_MOON]
No network, third-party Python packages, or external datasets are needed after
MoonBit's project dependencies have been installed.
"""
import argparse
import json
import os
import struct
import subprocess
import tempfile
import zlib
from decimal import Decimal
from pathlib import Path

if __package__:
    from .verify_extracts import features, position, records, require, same_tags
else:
    from verify_extracts import features, position, records, require, same_tags


def check_rows(path, expected):
    # Python equality alone accepts true as 1 and false as 0, including
    # coordinates, way references and relation members nested in containers.
    actual = list(records(path))
    for row in actual:
        if row["type"] == "node":
            position([row["lon"], row["lat"]], row["id"])
        elif row["type"] == "way":
            require(all(type(n) is int for n in row["refs"]), "invalid reference")
        elif row["type"] == "relation":
            require(all(type(m["ref"]) is int for m in row["members"]), "invalid member")
    require(actual == expected and all(same_tags(a["tags"], e["tags"]) for a, e in zip(actual, expected)),
            f"unexpected records in {path.name}: {actual}")


def field(number, value):
    """Length-delimited protobuf field; fixtures intentionally stay below 128B."""
    assert len(value) < 128 and 0 < number < 16
    return bytes([(number << 3) | 2, len(value)]) + value


def frame(kind, payload):
    return blob_frame(kind, field(1, payload))


def blob_frame(kind, blob):
    assert len(blob) < 128
    header = field(1, kind.encode("ascii")) + b"\x18" + bytes([len(blob)])
    return struct.pack(">I", len(header)) + header + blob


def main():
    if not __debug__:
        raise SystemExit("This regression suite requires assertions; disable Python optimization")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--moon", default="moon")
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    cases = []
    # The in-memory example is also used as JSONL on stdout. A second
    # newline after encode_jsonl would create an invalid empty record.
    demo = subprocess.run([args.moon, "run", "--target", "wasm", "examples/decode"],
                          cwd=str(root), capture_output=True, timeout=180)
    assert demo.returncode == 0, demo.stderr
    assert demo.stdout.splitlines() == [b'{"type":"node","id":1,"lat":0,"lon":0,"tags":{}}'], demo.stdout
    cases.append({"case": "decode example emits one JSONL record", "exit_code": demo.returncode})
    with tempfile.TemporaryDirectory(prefix="moonosm-cli-") as directory:
        work = Path(directory).resolve()
        output = work / "output.jsonl"
        invalid = work / "invalid.pbf"
        invalid.write_bytes(bytes([0, 0, 0, 8, 1]))
        valid = work / "node.pbf"
        # HeaderBlock.required_features = OsmSchema-V0.6. PrimitiveBlock has an
        # empty string table and one ordinary Node: sint64 id=1, lat=lon=0.
        primitive = bytes.fromhex("0a020a0012080a06080240004800")
        valid.write_bytes(frame("OSMHeader", field(4, b"OsmSchema-V0.6"))
                          + frame("OSMData", primitive))
        sentinel = b"existing output must survive rejected input\n"

        def run(name, arguments, expected_exit, diagnostic=None, example="decode_file"):
            command = [args.moon, "run", "--target", "wasm",
                       f"examples/{example}", "--"] + [str(a) for a in arguments]
            result = subprocess.run(command, cwd=str(root), stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    encoding="utf8", errors="replace", timeout=180)
            assert result.returncode == expected_exit, (name, result.returncode, result.stdout)
            if diagnostic:
                assert diagnostic in result.stdout, (name, result.stdout)
            cases.append({"case": name, "exit_code": result.returncode})

        run("missing both paths", [], 2, "usage:")
        run("missing output path", [valid], 2, "usage:")
        output.write_bytes(sentinel)
        run("reject excess argument", [valid, output, "extra"], 2, "usage:")
        assert output.read_bytes() == sentinel
        run("invalid PBF preserves existing output", [invalid, output], 1, "failed to decode")
        assert output.read_bytes() == sentinel
        output.unlink()
        run("invalid PBF creates no output", [invalid, output], 1, "failed to decode")
        assert not output.exists()
        run("valid ordinary node", [valid, output], 0, "nodes=1 ways=0 relations=0")
        first = {"type": "node", "id": 1, "lat": 0, "lon": 0, "tags": {}}
        check_rows(output, [first])
        original = valid.read_bytes()
        # A checksum failure in a later frame must not point back to byte zero.
        damaged = bytearray(zlib.compress(primitive))
        damaged[-1] ^= 1
        broken = work / "late-corruption.pbf"
        broken.write_bytes(original + blob_frame("OSMData", bytes([16, len(primitive)]) + field(3, damaged)))
        for example in ("decode_file", "extract"):
            tail = ["jsonl", "all", "-", "-"] if example == "extract" else []
            output.write_bytes(sentinel)
            run(f"{example}: locate late corruption", [broken, output] + tail, 1,
                f"invalid payload at byte {len(original)}: invalid zlib Blob data (OSMData frame)", example)
            assert output.read_bytes() == sentinel
            assert not (work / (output.name + ".moonosm.tmp")).exists()
            for label, dest in [("same", valid), ("alias", str(work) + "/./" + valid.name)]:
                run(f"{example}: {label} input", [valid, dest] + tail, 2,
                    "different files", example)
                assert valid.read_bytes() == original
            # A hard link has a different canonical name. Replacing the entry
            # must leave the PBF reachable at its original name unchanged.
            link = work / (example + ".jsonl")
            os.link(valid, link)
            run(f"{example}: replace hard link", [valid, link] + tail, 0, example=example)
            assert valid.read_bytes() == original
            check_rows(link, [first])
            output.write_bytes(sentinel)
            run(f"{example}: replace normal output", [valid, output] + tail, 0, example=example)
            check_rows(output, [first])
        output.write_bytes(sentinel)
        staging = work / (output.name + ".moonosm.tmp")
        staging.write_bytes(sentinel)
        run("preserve pre-existing staging file", [valid, output], 1)
        assert staging.read_bytes() == sentinel and output.read_bytes() == sentinel
        staging.unlink()
        directory = work / "not-a-file"
        directory.mkdir()
        run("failed replacement cleans staging file", [valid, directory], 1)
        assert directory.is_dir() and not (work / "not-a-file.moonosm.tmp").exists()
        for value in ("no", "91"):
            run(f"extract: invalid bound {value}", [valid, output, "jsonl", "all", "-", "-",
                value, "0", "1", "1"], 2, "invalid bounds", "extract")
            assert output.read_bytes() == sentinel
        # Only the pair (-, -) disables filtering. A single dash is literal.
        tagged = work / "dash.pbf"
        strings = b"".join(field(1, value) for value in (b"", b"name", b"-", b"key"))
        group = b"".join(field(1, bytes([8, node_id * 2, 16, key, 24, value, 64, 0, 72, 0]))
                         for node_id, key, value in ((1, 1, 2), (2, 2, 3)))
        tagged.write_bytes(frame("OSMHeader", field(4, b"OsmSchema-V0.6"))
                           + frame("OSMData", field(1, strings) + field(2, group)))
        tagged_rows = {1: dict(first, tags={"name": "-"}), 2: dict(first, id=2, tags={"-": "key"})}
        for key, value, ids in [("name", "-", [1]), ("-", "key", [2]), ("-", "-", [1, 2])]:
            run(f"extract: tag {key} {value}", [tagged, output, "jsonl", "nodes", key, value],
                0, example="extract")
            check_rows(output, [tagged_rows[i] for i in ids])
        # Mixed node/way/relation fixture. Only the relation has type=route.
        mixed = work / "mixed.pbf"
        strings = b"".join(field(1, v) for v in (b"", b"type", b"route", b"stop"))
        nodes = field(1, bytes.fromhex("08 02 40 00 48 00")) + field(1, bytes.fromhex("08 04 40 00 48 02"))
        way = field(3, bytes.fromhex("08 03 42 02 02 02"))
        relation = field(4, bytes.fromhex("08 04 10 01 18 02 40 03 48 02 50 00"))
        primitive = field(1, strings) + b"".join(field(2, g) for g in (nodes, way, relation))
        mixed.write_bytes(frame("OSMHeader", field(4, b"OsmSchema-V0.6")) + frame("OSMData", primitive))
        mixed_rows = {
            1: first, 2: dict(first, id=2, lon=Decimal("0.0000001")),
            3: {"type": "way", "id": 3, "tags": {}, "refs": [1, 2]},
            4: {"type": "relation", "id": 4, "tags": {"type": "route"},
                "members": [{"type": "node", "ref": 1, "role": "stop"}]},
        }
        shapes = {1: ("Point", (0, 0)), 2: ("Point", (100, 0)),
                  3: ("LineString", [[(0, 0), (100, 0)]])}
        run("extract: usage", [], 2, "all includes relations only for JSONL without bounds", "extract")
        for fmt in ("jsonl", "geojson"):
            for bounds in ([], ["-1", "-1", "1", "1"]):
                includes_relations = fmt == "jsonl" and not bounds
                for kind, tags in [("all", ["-", "-"]), ("all", ["type", "route"]),
                                   ("relations", ["type", "route"])]:
                    label = f"extract: {fmt} {kind} {tags[0]} bounded={bool(bounds)}"
                    args_tail = [mixed, output, fmt, kind] + tags + bounds
                    output.write_bytes(sentinel)
                    if kind == "relations" and not includes_relations:
                        run(label, args_tail, 2, "unsupported", "extract")
                        assert output.read_bytes() == sentinel
                        continue
                    ids = [1, 2, 3] if tags[0] == "-" else []
                    if includes_relations:
                        ids.append(4)
                    run(label, args_tail, 0, f"selected={len(ids)} ", "extract")
                    if fmt == "jsonl":
                        check_rows(output, [mixed_rows[i] for i in ids])
                    else:
                        features(output, [(mixed_rows[i], *shapes[i]) for i in ids])
        # Granularity 1; from (128,40) to (128.000000001,41). Both
        # rectangles touch only the midpoint, on a half-nanodegree edge.
        corner = work / "corner.pbf"
        primitive = bytes.fromhex("0a020a0012240a1008024080c0fc82aa02488080a8d6b907"
                                  "0a1008044080e8d2bcb102488280a8d6b90712081a06080342020202880101")
        corner.write_bytes(frame("OSMHeader", field(4, b"OsmSchema-V0.6")) + frame("OSMData", primitive))
        for fmt, bounds in [("jsonl", "40.5 128 41 128.0000000005"),
                            ("geojson", "40 128.0000000005 40.5 129")]:
            run(f"extract: decimal corner {fmt}", [corner, output, fmt, "ways", "-", "-"] + bounds.split(),
                0, "selected=1 ", "extract")
            if fmt == "jsonl":
                check_rows(output, [mixed_rows[3]])
            else:
                features(output, [])
        # Duplicate keys could pass the A filter but parse as B downstream.
        duplicate = work / "duplicate.pbf"
        strings = b"".join(field(1, v) for v in (b"", b"name", b"A", b"B", b"name"))
        node = bytes.fromhex("08 02 12 02 01 04 1a 02 02 03 40 00 48 00")
        duplicate.write_bytes(frame("OSMHeader", field(4, b"OsmSchema-V0.6"))
                              + frame("OSMData", field(1, strings) + field(2, field(1, node))))
        for fmt in ("jsonl", "geojson"):
            output.write_bytes(sentinel)
            run(f"extract: reject duplicate keys in {fmt}",
                [duplicate, output, fmt, "nodes", "name", "A"], 1, "duplicate tag key", "extract")
            assert output.read_bytes() == sentinel
        assert valid.read_bytes() == original
    print(json.dumps({"status": "passed", "cases": cases}, ensure_ascii=False))


if __name__ == "__main__":
    main()
