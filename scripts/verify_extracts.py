"""Check the Andorra extracts against the independently compared full JSONL.

Usage: python scripts/verify_extracts.py VALIDATION_DIRECTORY
Run scripts/compare_reference.cjs separately to verify the source JSONL itself.
"""
import json
import sys
from decimal import Decimal
from fractions import Fraction
from pathlib import Path


SCALE = 10**9
BOX = ((1500000000, 1540000000), (42500000000, 42520000000))  # lon, lat


def require(condition, message):
    if not condition:
        raise ValueError(message)


def unique_keys(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), "duplicate JSON key")
    return result


def invalid_constant(value):
    raise ValueError(f"invalid JSON number: {value}")


decoder = json.JSONDecoder(parse_float=Decimal, parse_constant=invalid_constant,
                           object_pairs_hook=unique_keys)


def records(path):
    # Preserve terminators: universal newline translation would hide a bare CR.
    with path.open(encoding="utf-8", newline="") as stream:
        for number, line in enumerate(stream, 1):
            require(not line.endswith("\r"), f"{path.name}:{number}: bare CR in JSONL")
            row = decoder.decode(line)
            require(isinstance(row, dict) and type(row.get("id")) is int,
                    f"{path.name}:{number}: expected an entity with integer ID")
            yield row


def position(coords, label):
    require(isinstance(coords, list) and len(coords) == 2, f"{label}: expected [lon, lat]")
    result = []
    for value, limit in zip(coords, (180, 90)):
        require(type(value) in (int, Decimal) and -limit <= value <= limit,
                f"{label}: invalid coordinate")
        nano = int(value * SCALE)
        require(Decimal(nano).scaleb(-9) == value, f"{label}: off the nanodegree grid")
        result.append(nano)
    return tuple(result)


def inside(point, box):
    return all(lo <= x <= hi for x, (lo, hi) in zip(point, box))


def clip_segment(a, b, box):
    # Enumerate endpoints and exact edge crossings in traversal order. Round
    # only the resulting interval, with half-grid ties toward positive infinity.
    params = {0, 1}
    for x, y, edges in zip(a, b, box):
        if x != y:
            params.update(Fraction(edge - x, y - x) for edge in edges)
    hits = []
    for t in sorted(params):
        if 0 <= t <= 1:
            point = tuple(x + (y - x) * t for x, y in zip(a, b))
            if inside(point, box):
                hits.append(tuple((2 * q + 1) // 2 for q in point))
    return (hits[0], hits[-1]) if hits else None


def clipped_lines(points, box=BOX):
    lines, current = [], []
    touches = any(inside(p, box) for p in points)
    for a, b in zip(points, points[1:]):
        if not inside(a, box):  # even a return to the same rounded edge starts a new part
            current = []
        part = clip_segment(a, b, box)
        if part is None:
            continue
        touches = True
        start, end = part
        if start == end:
            continue
        if not current:
            current = [start]
            lines.append(current)
        current.append(end)
    return lines, touches


def same_tags(actual, expected):
    # Tag order is preserved by the encoder, unlike ordinary JSON field order.
    return isinstance(actual, dict) and list(actual.items()) == list(expected.items())


def valid_members(members):
    return isinstance(members, list) and all(
        isinstance(m, dict) and m.get("type") in ("node", "way", "relation")
        and type(m.get("ref")) is int and isinstance(m.get("role"), str)
        for m in members)


def features(path, expected):
    obj = decoder.decode(path.read_text(encoding="utf-8"))
    require(isinstance(obj, dict) and obj.get("type") == "FeatureCollection"
            and isinstance(obj.get("features"), list), f"{path.name}: invalid FeatureCollection")
    actual = obj["features"]
    require(len(actual) == len(expected), f"{path.name}: expected {len(expected)}, got {len(actual)}")
    for feature, (row, kind, coords) in zip(actual, expected):
        label = f"{path.name}: {row['type']} {row['id']}"
        require(isinstance(feature, dict) and feature.get("type") == "Feature", f"{label}: not a Feature")
        props = feature.get("properties")
        require(isinstance(props, dict) and type(props.get("osm_id")) is int
                and props["osm_id"] == row["id"] and props.get("osm_type") == row["type"]
                and same_tags(props.get("tags"), row["tags"]), f"{label}: incorrect identity, order or tags")
        geom = feature.get("geometry")
        require(isinstance(geom, dict) and geom.get("type") == kind, f"{label}: expected {kind}")
        raw = geom.get("coordinates")
        if kind == "Point":
            require(position(raw, label) == coords, f"{label}: incorrect point")
            continue
        parts = [raw] if kind == "LineString" else raw
        require(isinstance(parts, list) and len(parts) == len(coords), f"{label}: incorrect part count")
        for i, (part, wanted) in enumerate(zip(parts, coords)):
            require(isinstance(part, list) and len(part) >= 2, f"{label}: invalid line {i}")
            line = [position(p, label) for p in part]
            require(len(set(line)) >= 2, f"{label}: zero-length line {i}")
            require(line == wanted, f"{label}: incorrect clipped vertices or direction in part {i}")


def main(directory):
    root = Path(directory)
    nodes, cafes, ways, routes = {}, [], [], []
    for row in records(root / "andorra.jsonl"):
        tags = row["tags"]
        require(isinstance(tags, dict) and all(isinstance(v, str) for v in tags.values()), "invalid tags")
        if row["type"] == "node":
            point = position([row["lon"], row["lat"]], row["id"])
            # NodeIndex resolves ways to the first occurrence. Point extracts
            # still include every matching source entity, even with a repeated ID.
            nodes.setdefault(row["id"], point)
            if tags.get("amenity") == "cafe":
                cafes.append((row, "Point", point))
        elif row["type"] == "way":
            if tags.get("highway") == "residential":
                ways.append(row)
        elif row["type"] == "relation":
            if tags.get("type") == "route":
                routes.append(row)
        else:
            raise ValueError("unknown entity type")
    require(nodes, "empty node baseline")
    features(root / "cafes.geojson", cafes)
    roads, degenerate = [], []
    for way in ways:
        refs = way["refs"]
        require(isinstance(refs, list) and all(type(n) is int for n in refs), "invalid way refs")
        if any(n not in nodes for n in refs):
            continue
        lines, touches = clipped_lines([nodes[n] for n in refs])
        if lines:
            roads.append((way, "LineString" if len(lines) == 1 else "MultiLineString", lines))
        elif touches:
            degenerate.append(way["id"])
    features(root / "residential.geojson", roads)
    actual = list(records(root / "routes.jsonl"))
    require(len(actual) == len(routes), "incorrect route count")
    for row, expected in zip(actual, routes):
        require(valid_members(expected.get("members")) and valid_members(row.get("members"))
                and same_tags(row.get("tags"), expected["tags"]) and row == expected,
                f"incorrect route {expected['id']}")
    print(json.dumps({"cafes": len(cafes), "roads": len(roads), "routes": len(routes),
                      "degenerate_roads_omitted": degenerate, "status": "passed"}))


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except (KeyError, ValueError, OSError, IndexError) as error:
        sys.exit(f"extract validation failed: {error}")
