"""End-to-end GeoJSON validity checks with synthetic PBF and an optional GEOS oracle.

Run after installing project dependencies:
  python scripts/verify_geojson.py [--moon PATH] [--require-geos]
The fixtures use the public OSM PBF wire schema, not MoonOSM's serializer.
No external dataset or network is used. GEOS (via Shapely) is test-only.
"""
import argparse
import json
import random
import struct
import subprocess
import tempfile
from pathlib import Path

if __package__:
    from .verify_extracts import SCALE, clipped_lines, decoder, position
else:
    from verify_extracts import SCALE, clipped_lines, decoder, position


def varint(value):
    out = bytearray()
    while value >= 128:
        out.append((value & 127) | 128)
        value >>= 7
    out.append(value)
    return bytes(out)


def sint(value):
    return varint(value * 2 if value >= 0 else -value * 2 - 1)


def scalar(number, value):
    return varint(number << 3) + varint(value)


def data(number, value):
    return varint((number << 3) | 2) + varint(len(value)) + value


def frame(kind, payload):
    blob = data(1, payload)
    header = data(1, kind.encode('ascii')) + scalar(3, len(blob))
    return struct.pack('>I', len(header)) + header + blob


def fixture():
    # Exact integer nanodegrees, including coincident distinct node IDs, repeated
    # refs, valid closed/retraced lines, corner touches and a one-nanodegree line.
    paths = [[], [(0, 0)], [(0, 0), (0, 0)], [(0, 0)] * 5,
             [(0, 0), (10**9, 0), (0, 0)],
             [(0, 0), (0, 0), (10**9, 0), (10**9, 0)],
             [(0, 0), (1, 0)],
             [(-2*10**9, 0), (0, 2*10**9)],
             [(-2*10**9, 0), (0, 0), (2*10**9, 0)],
             [(0, 0), (2*10**9, 0), (2*10**9, 2*10**9), (0, 0)],
             [(179*10**9, 89*10**9), (179*10**9+1, 89*10**9)],
             [(0, 0), (0, 10**9), (0, 0)]]
    rng = random.Random(20261205)
    for i in range(500):
        points = [(rng.randint(-4, 4)*500000000, rng.randint(-4, 4)*500000000)
                  for _ in range(rng.randint(2, 9))]
        if i % 4 == 0:
            points = [points[0]] * len(points)
        elif i % 4 == 1:
            points.insert(1, points[0])
        elif i % 4 == 2:
            points.append(points[0])
        paths.append(points)
    strings = [b'', b'highway', b'residential', b'name', 'road "\u8def"\n'.encode('utf8')]
    table = b''.join(data(1, s) for s in strings)
    nodes, ways, expected = [], [], {}
    node_id = 0
    for i, points in enumerate(paths):
        refs = []
        for x, y in points:
            node_id += 1
            refs.append(node_id)
            nodes.append(varint(1 << 3) + sint(node_id) +
                         varint(8 << 3) + sint(y) + varint(9 << 3) + sint(x))
        if i == 3:
            refs = [refs[0]] * len(refs)
        way_id = 9007199254740993 + i
        packed_refs, previous = bytearray(), 0
        for ref in refs:
            packed_refs.extend(sint(ref - previous))
            previous = ref
        ways.append(scalar(1, way_id) + data(2, b'\x01\x03') +
                    data(3, b'\x02\x04') + data(8, bytes(packed_refs)))
        expected[way_id] = [(x / 10**9, y / 10**9) for x, y in points]
    # A missing reference must never result in an invented partial line.
    missing_id = 9007199254740993 + len(paths)
    ways.append(scalar(1, missing_id) + data(8, sint(1) + sint(node_id+999)))
    # OSM requires one entity type per PrimitiveGroup. Keep the same IDs,
    # coordinates, order, missing reference and all geometry expectations.
    node_group = b''.join(data(1, n) for n in nodes)
    way_group = b''.join(data(3, w) for w in ways)
    primitive = data(1, table) + data(2, node_group) + data(2, way_group) + scalar(17, 1)
    pbf = (frame('OSMHeader', data(4, b'OsmSchema-V0.6')) +
           frame('OSMData', primitive))
    return pbf, expected, node_id, missing_id


def main():
    if not __debug__:
        raise SystemExit("This regression suite requires assertions; disable Python optimization")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--moon', default='moon')
    parser.add_argument('--project', type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument('--require-geos', action='store_true')
    args = parser.parse_args()
    geos = None
    try:
        import shapely
        from shapely.geometry import LineString, shape, box
        from shapely.validation import explain_validity
        geos = shapely.__version__
    except ImportError:
        if args.require_geos:
            raise
    pbf, expected, node_count, missing_id = fixture()
    results = []
    with tempfile.TemporaryDirectory(prefix='moonosm-geometry-') as directory:
        work = Path(directory)
        source = work / 'fixture.osm.pbf'
        source.write_bytes(pbf)

        def export(name, kind, bounds=None):
            out = work / (name + '.geojson')
            command = [args.moon, 'run', '--target', 'wasm', 'examples/extract', '--',
                       str(source), str(out), 'geojson', kind, '-', '-']
            if bounds:
                command += [str(b) for b in bounds]
            result = subprocess.run(command, cwd=str(args.project), stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    encoding='utf8', errors='replace', timeout=180)
            assert result.returncode == 0, (name, result.returncode, result.stdout)
            obj = decoder.decode(out.read_text(encoding='utf8'))
            assert obj['type'] == 'FeatureCollection'
            assert isinstance(obj['features'], list)
            for feature in obj['features']:
                assert feature['type'] == 'Feature'
                props = feature['properties']
                assert type(props['osm_id']) is int
                if feature['geometry']['type'] == 'Point':
                    assert props['osm_type'] == 'node' and props['tags'] == {}
                else:
                    assert feature['geometry']['type'] in ('LineString', 'MultiLineString')
                    assert props['osm_type'] == 'way' and props['tags'] == road_tags
                geometry = feature['geometry']
                parts = geometry['coordinates'] if geometry['type'] == 'MultiLineString' else [geometry['coordinates']]
                assert parts
                for part in parts:
                    positions = [part] if geometry['type'] == 'Point' else part
                    for p in positions:
                        # Validate exact decimals before converting to GEOS doubles.
                        p[:] = [v / SCALE for v in position(p, name)]
                if geos:
                    geom = shape(geometry)
                    assert geom.is_valid and not geom.is_empty, (name, feature, explain_validity(geom))
                if geometry['type'] != 'Point':
                    for line in parts:
                        assert len(line) >= 2 and len(set(map(tuple, line))) >= 2, (name, feature)
            results.append({'case': name, 'features': len(obj['features'])})
            return obj['features']

        road_tags = {'highway': 'residential', 'name': 'road "\u8def"\n'}
        features = export('unbounded-ways', 'ways')
        wanted = {i: points for i, points in expected.items() if len(set(points)) >= 2}
        assert [f['properties']['osm_id'] for f in features] == list(wanted)
        for f in features:
            i = f['properties']['osm_id']
            assert f['geometry']['coordinates'] == [list(p) for p in wanted[i]]
            assert f['geometry']['type'] == 'LineString'
            if geos:
                assert shape(f['geometry']).equals(LineString(wanted[i]))
        all_features = export('unbounded-all', 'all')
        assert sum(f['geometry']['type'] == 'Point' for f in all_features) == node_count
        assert sum(f['geometry']['type'] == 'LineString' for f in all_features) == len(wanted)
        # All-mode points follow the fixture's insertion order, including the
        # unreferenced nodes left behind by the repeated-reference case.
        source_nodes = [list(p) for path in expected.values() for p in path]
        for i, coords in enumerate(source_nodes, 1):
            node = all_features[i - 1]
            assert node['properties']['osm_id'] == i
            assert node['geometry'] == {'type': 'Point', 'coordinates': coords}
        assert all_features[node_count:] == features
        # Bounded export errors on missing references by contract, whereas the
        # extract CLI filters incomplete ways before calling that public API.
        for bounds in [(-1, -1, 1, 1), (0, 0, 0, 0), (-1, 0, 1, 0), (-90, -180, 90, 180)]:
            features = export('bounded-' + str(len(results)), 'ways', bounds)
            assert all(f['properties']['osm_id'] != missing_id for f in features)
            south, west, north, east = bounds
            grid = ((west * SCALE, east * SCALE), (south * SCALE, north * SCALE))
            expected_lines = {}
            for i, path in wanted.items():
                points = [(round(x * SCALE), round(y * SCALE)) for x, y in path]
                lines, _ = clipped_lines(points, grid)
                if lines:
                    expected_lines[i] = [[[x / SCALE, y / SCALE] for x, y in line] for line in lines]
            assert [f['properties']['osm_id'] for f in features] == list(expected_lines)
            for f, lines in zip(features, expected_lines.values()):
                kind = 'LineString' if len(lines) == 1 else 'MultiLineString'
                assert f['geometry']['type'] == kind
                assert f['geometry']['coordinates'] == (lines[0] if len(lines) == 1 else lines)
            if geos:
                # A zero-area rectangle is not a GEOS polygon. Compare to a
                # line/point for these supported Bounds degeneracies instead.
                if west == east and south == north:
                    from shapely.geometry import Point
                    rectangle = Point(west, south)
                elif west == east:
                    rectangle = LineString([(west, south), (east, north)])
                else:
                    rectangle = box(west, south, east, north)
                from shapely.ops import unary_union

                def line_parts(geometry):
                    if geometry.geom_type == 'LineString':
                        return [geometry] if geometry.length > 0 else []
                    if hasattr(geometry, 'geoms'):
                        return [line for part in geometry.geoms for line in line_parts(part)]
                    return []

                # GEOS can return GeometryCollection(LineString, Point) for
                # a valid run plus an isolated tangent. This API exports only
                # line components of ways; isolated points must be excluded.
                oracle = {i: unary_union(line_parts(LineString(p).intersection(rectangle)))
                          for i, p in wanted.items()}
                oracle = {i: g for i, g in oracle.items() if not g.is_empty}
                assert [f['properties']['osm_id'] for f in features] == list(oracle)
                for f in features:
                    geom = shape(f['geometry'])
                    reference = oracle[f['properties']['osm_id']]
                    assert geom.hausdorff_distance(reference) < 2e-9, (bounds, f)
    print(json.dumps({'status': 'passed', 'seed': 20261205, 'source_ways': len(expected)+1,
                      'source_nodes': node_count, 'nondegenerate_ways': len(wanted),
                      'geos_oracle_shapely': geos, 'cases': results}, ensure_ascii=True))


if __name__ == '__main__':
    main()
