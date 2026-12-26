"""Positive fixtures and one-change negative controls for verify_extracts.py."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

if __package__:
    from .verify_cli import check_rows
    from .verify_extracts import decoder, position, records
else:
    from verify_cli import check_rows
    from verify_extracts import decoder, position, records


CHECKER = Path(__file__).with_name("verify_extracts.py")
CAFE, ROAD = {"amenity": "cafe", "name": "A"}, {"highway": "residential", "name": "B"}
A, B = [1.51, 42.51], [1.53, 42.51]
WEST, EAST = [1.50, 42.51], [1.54, 42.51]


def feature(kind, number, tags, geometry, coordinates):
    return {"type": "Feature", "properties": {"osm_type": kind, "osm_id": number, "tags": tags},
            "geometry": {"type": geometry, "coordinates": coordinates}}


class ExtractChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.points = {"type": "FeatureCollection", "features": [feature("node", 1, CAFE, "Point", A)]}
        self.roads = {"type": "FeatureCollection", "features": []}
        self.routes = [{"type": "relation", "id": 1, "tags": {"type": "route", "2": "b", "1": "a"},
                        "members": [{"type": "way", "ref": 1, "role": "forward"}]}]
        positions = [A, B, [1.49, 42.51], [1.55, 42.51], EAST, [1.510000001, 42.51]]
        self.rows = [{"type": "node", "id": i, "lon": x, "lat": y, "tags": CAFE if i == 1 else {}}
                     for i, (x, y) in enumerate(positions, 1)]
        self.way([1, 2], [A, B])
        self.rows.extend(self.routes)

    def way(self, refs, coords=None, kind="LineString"):
        number = 1 + sum(row["type"] == "way" for row in self.rows)
        self.rows.append({"type": "way", "id": number, "refs": refs, "tags": ROAD})
        if coords is not None:
            self.roads["features"].append(feature("way", number, ROAD, kind, coords))

    def check(self, accepted, optimized=False):
        for name, obj in [("cafes.geojson", self.points), ("residential.geojson", self.roads),
                          ("routes.jsonl", self.routes), ("andorra.jsonl", self.rows)]:
            data = json.dumps(obj) if name.endswith("geojson") else "".join(json.dumps(r) + "\n" for r in obj)
            (self.root / name).write_text(data, encoding="utf-8")
        cmd = [sys.executable] + (["-O"] if optimized else []) + [str(CHECKER), str(self.root)]
        p = subprocess.run(cmd, capture_output=True, timeout=30)
        if accepted:
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(json.loads(p.stdout)["status"], "passed")
        else:
            self.assertNotEqual(p.returncode, 0, p.stdout)
            self.assertNotIn(b'"passed"', p.stdout)

    def test_repeated_node_id(self):
        other = [1.52, 42.51]
        self.rows.append(dict(self.rows[0], lon=other[0]))
        self.points["features"].append(feature("node", 1, CAFE, "Point", other))
        self.check(True)
        self.roads["features"][0]["geometry"]["coordinates"][0] = other
        self.check(False)

    def test_cli_records(self):
        path = self.root / "records.jsonl"
        rows = [dict(self.rows[0], lon=0, lat=0, tags={"name": "a\u2028b"}),
                {"type": "way", "id": 1, "refs": [1, 2], "tags": {}}, self.routes[0]]
        text = "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows)
        path.write_text(text, encoding="utf8")
        check_rows(path, rows)
        for src, bad in [('"id": 1', '"id": true'), ('"id": 1', '"id": 1.0'),
                         ('"lon": 0', '"lon": false'), ('[1, 2]', '[true, 2]'),
                         (', "tags": {}', ''), ('"2": "b", "1": "a"', '"1": "a", "2": "b"'),
                         ('"ref": 1', '"ref": true'), ('"name":', '"name":"x","name":')]:
            with self.subTest(bad=bad):
                path.write_text(text.replace(src, bad, 1), encoding="utf8")
                with self.assertRaises(ValueError):
                    check_rows(path, rows)

    def test_jsonl_line_endings(self):
        path = self.root / "routes.jsonl"
        first, second = self.routes[0], dict(self.routes[0], id=2)
        a, b = (json.dumps(row).encode("utf-8") for row in (first, second))
        for sep in (b"\n", b"\r\n"):
            with self.subTest(sep=sep):
                path.write_bytes(a + sep + b + sep)
                self.assertEqual(list(records(path)), [first, second])
        path.write_bytes(a + b"\r\n" + b)
        self.assertEqual(list(records(path)), [first, second])
        for data in (a + b"\r" + b + b"\n", a + b"\r"):
            with self.subTest(data=data), self.assertRaises(ValueError):
                path.write_bytes(data)
                list(records(path))

    def test_tag_order(self):
        # Ordinary object fields need not be in the same order; tag pairs do.
        self.routes = [dict(reversed(list(self.routes[0].items())))]
        self.check(True)
        for obj in (self.routes[0], self.points["features"][0]["properties"],
                    self.roads["features"][0]["properties"]):
            tags = obj["tags"]
            with self.subTest(tags=tags):
                obj["tags"] = dict(reversed(list(tags.items())))
                self.check(False)
                obj["tags"] = tags

    def test_geojson_numbers_and_keys(self):
        with self.assertRaisesRegex(ValueError, "duplicate JSON key"):
            decoder.decode(r'{"features":[{"type":null,"t\u0079pe":"Feature"}]}')
        self.assertEqual(position(decoder.decode('[-180,9e1]'), 'point'), (-180000000000, 90000000000))
        for text in ('[true,0]', '[0,false]', '["0",0]', '[NaN,0]', '[1.00000000000000001,0]',
                     '[180.000000001,0]', '[0,-90.000000001]'):
            with self.assertRaises(ValueError):
                position(decoder.decode(text), "point")

    def test_points(self):
        for coords in ([], [A[0]], A + [0], [True, A[1]], [float("nan"), A[1]], [1.510000001, A[1]]):
            with self.subTest(coords=coords):
                self.points["features"][0]["geometry"]["coordinates"] = coords
                self.check(False)

    def test_roads(self):
        for coords in ([A, A], [[1.501, 42.501], [1.502, 42.502]], [B, A], [A, B, A], [A, A, B]):
            with self.subTest(coords=coords):
                self.roads["features"][0]["geometry"]["coordinates"] = coords
                self.check(False)

    def test_structure(self):
        first = self.points["features"][0]
        for obj, key, bad in ((self.roads, "type", "Feature"), (first, "type", "Point"),
                              (first["properties"], "osm_id", True), (first["properties"], "osm_type", "way"),
                              (first["properties"], "tags", {}), (self.points, "features", []),
                              (self.points, "features", [first, first])):
            with self.subTest(key=key, value=bad):
                original = obj[key]
                obj[key] = bad
                self.check(False)
                obj[key] = original

    def test_route_member(self):
        self.routes = json.loads(json.dumps(self.routes))
        for ref in (True, 2, 1.0):
            with self.subTest(ref=ref):
                self.routes[0]["members"][0]["ref"] = ref
                self.check(False)

    def test_route_member_schema(self):
        member = self.routes[0]["members"][0]
        for key, value in (("role", False), ("type", "road")):
            with self.subTest(key=key):
                original = member[key]
                member[key] = value
                self.check(False)
                member[key] = original

    def test_route_member_baseline_types(self):
        # A true or 1.0 baseline ref compares equal to the integer 1 in Python.
        self.routes = json.loads(json.dumps(self.routes))
        member = self.rows[-1]["members"][0]
        for ref in (True, 1.0):
            with self.subTest(ref=ref):
                member["ref"] = ref
                self.check(False)

    def test_clipped(self):
        self.way([3, 4], [WEST, EAST])
        self.way([1, 1, 2, 1], [A, B, A])
        self.way([1, 6], [A, [1.510000001, 42.51]])
        self.way([4, 5, 4])  # contact at a single boundary point
        self.way([2, 2])
        self.way([1, 99, 2])  # unresolved: never bridge the missing node
        self.way([1, 4, 2], [[A, EAST], [EAST, B]], "MultiLineString")
        self.check(True)
        geometry = self.roads["features"][-1]["geometry"]
        for coords in ([], [[A, EAST]], [[A, EAST], []], [[A, EAST], [EAST, B], [A, B]]):
            with self.subTest(coords=coords):
                geometry["coordinates"] = coords
                self.check(False)
        geometry.update(type="LineString", coordinates=[A, EAST, B])
        self.check(False)

    def test_suites_require_assertions(self):
        for name in ("verify_cli.py", "verify_geojson.py"):
            with self.subTest(name=name):
                p = subprocess.run([sys.executable, "-O", str(CHECKER.with_name(name))],
                                   capture_output=True, timeout=30)
                self.assertNotEqual(p.returncode, 0)
                self.assertIn(b"requires assertions", p.stderr)

    def test_optimized(self):
        self.check(True, optimized=True)
        self.roads["features"].clear()
        self.check(False, optimized=True)


if __name__ == "__main__":
    unittest.main()
