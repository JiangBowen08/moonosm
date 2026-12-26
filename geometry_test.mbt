///|
fn geometry_node(id : Int64, lat : Int64, lon : Int64) -> @moonosm.Entity {
  @moonosm.Node(
    id~,
    coordinate=@moonosm.Coordinate::{
      lat_nanodegrees: lat,
      lon_nanodegrees: lon,
    },
    tags=[],
  )
}

///|
test "unbounded GeoJSON omits coincident ways regardless of reference identity" {
  let nodes = [geometry_node(1L, 0L, 0L), geometry_node(2L, 0L, 0L)]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let ways = [
    @moonosm.Way(id=10L, refs=[1L, 2L], tags=[]),
    @moonosm.Way(id=11L, refs=[1L, 2L, 1L], tags=[]),
    @moonosm.Way(id=12L, refs=[1L, 1L], tags=[]),
    @moonosm.Way(id=13L, refs=[1L], tags=[]),
    @moonosm.Way(id=14L, refs=[], tags=[]),
  ]
  assert_eq(
    @moonosm.encode_geojson(ways, index),
    "{\"type\":\"FeatureCollection\",\"features\":[]}",
  )
  let exported_nodes = @moonosm.encode_geojson(nodes, index)
  assert_true(exported_nodes.contains("\"osm_id\":1"))
  assert_true(exported_nodes.contains("\"osm_id\":2"))
}

///|
test "unbounded GeoJSON keeps valid closed repeated and nanodegree ways" {
  let nodes = [
    geometry_node(1L, 0L, 0L),
    geometry_node(2L, 0L, 0L),
    geometry_node(3L, 0L, 1000000000L),
    geometry_node(4L, 0L, 1L),
  ]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let ways = [
    @moonosm.Way(id=20L, refs=[1L, 3L, 1L], tags=[
      @moonosm.Tag::{ key: "name", value: "loop", },
    ]),
    @moonosm.Way(id=21L, refs=[1L, 2L, 3L, 3L], tags=[]),
    @moonosm.Way(id=22L, refs=[1L, 4L], tags=[]),
    @moonosm.Way(id=23L, refs=[1L, 999L, 3L], tags=[]),
  ]
  let json = @moonosm.encode_geojson(ways, index)
  assert_true(json.contains("\"osm_id\":20"))
  assert_true(json.contains("\"osm_id\":21"))
  assert_true(json.contains("\"osm_id\":22"))
  assert_false(json.contains("\"osm_id\":23"))
  assert_true(json.contains("\"coordinates\":[[0,0],[1,0],[0,0]]"))
  assert_true(json.contains("\"coordinates\":[[0,0],[0,0],[1,0],[1,0]]"))
  assert_true(json.contains("\"name\":\"loop\""))
}

///|
test "bounded GeoJSON omits coincident and tangent geometry without dropping real lines" {
  let nodes = [
    geometry_node(1L, 0L, 0L),
    geometry_node(2L, 0L, 0L),
    geometry_node(3L, 0L, -1000000000L),
    geometry_node(4L, 1000000000L, 0L),
    geometry_node(5L, 0L, 1000000000L),
  ]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let ways = [
    @moonosm.Way(id=30L, refs=[1L, 2L, 1L], tags=[]),
    @moonosm.Way(id=31L, refs=[3L, 4L], tags=[]),
    @moonosm.Way(id=32L, refs=[3L, 5L], tags=[]),
  ]
  let bounds = @moonosm.Bounds::{
    south: -1.0,
    west: 0.0,
    north: 1.0,
    east: 1.0,
  }
  let json = @moonosm.encode_geojson_in_bounds(ways, index, bounds).unwrap()
  assert_false(json.contains("\"osm_id\":30"))
  assert_false(json.contains("\"osm_id\":31"))
  assert_true(json.contains("\"osm_id\":32"))
  assert_true(json.contains("\"coordinates\":[[0,0],[1,0]]"))
}

///|
test "bounded summaries account for out-of-range and unresolved ways" {
  let nodes = [
    geometry_node(1L, 0L, 0L),
    geometry_node(2L, 0L, 2000000000L),
    geometry_node(3L, 0L, 3000000000L),
  ]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let ways = [
    @moonosm.Way(id=1L, refs=[1L, 2L], tags=[]),
    @moonosm.Way(id=2L, refs=[2L, 3L], tags=[]),
    @moonosm.Way(id=3L, refs=[1L, 4L], tags=[]),
  ]
  let query = @moonosm.Query::{
    ..@moonosm.Query::all(),
    bounds: Some(@moonosm.Bounds::{
      south: -1.0,
      west: -1.0,
      north: 1.0,
      east: 1.0,
    }),
  }
  let selected = @moonosm.select_entities_with_geometry(ways, query, index)
  let summary = @moonosm.summarize_selection(ways, selected, query)
  assert_eq(summary.seen_ways, 3)
  assert_eq(summary.emitted_ways, 1)
  assert_eq(summary.rejected_by_bounds, 2)
  let plain = @moonosm.select_entities(ways, query)
  assert_eq(
    @moonosm.summarize_selection(ways, plain, query).rejected_by_bounds,
    0,
  )
}

///|
test "sub-nanodegree bounds only emit representable positions inside the rectangle" {
  let nodes = [geometry_node(1L, -10L, -10L), geometry_node(2L, 10L, 10L)]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let way = @moonosm.Way(id=1L, refs=[1L, 2L], tags=[])
  let geometry = @moonosm.resolve_way_geometry(way, index).unwrap()
  let bounds = @moonosm.Bounds::{
    south: -0.0000000032,
    west: -0.0000000026,
    north: 0.0000000026,
    east: 0.0000000032,
  }
  let lines = @moonosm.clip_way_geometry(geometry, bounds).unwrap()
  assert_eq(lines.length(), 1)
  assert_eq(lines[0][0].lon_nanodegrees, -2L)
  assert_eq(lines[0][1].lat_nanodegrees, 2L)
  let narrow = @moonosm.Bounds::{
    ..bounds,
    west: 0.0000000001,
    east: 0.0000000009,
  }
  assert_eq(@moonosm.clip_way_geometry(geometry, narrow).unwrap().length(), 0)
  assert_eq(
    @moonosm.select_entities_with_geometry(
      [way],
      @moonosm.Query::{ ..@moonosm.Query::all(), bounds: Some(narrow), },
      index,
    ).length(),
    1,
  )
}

///|
test "one nanodegree of extent survives exact grid boundaries" {
  let nodes = [geometry_node(1L, 0L, 15L), geometry_node(2L, 0L, 16L)]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let way = @moonosm.Way(id=1L, refs=[1L, 2L], tags=[])
  let geometry = @moonosm.resolve_way_geometry(way, index).unwrap()
  let bounds = @moonosm.Bounds::{
    south: -1.0,
    west: 0.000000015,
    north: 1.0,
    east: 0.000000016,
  }
  let lines = @moonosm.clip_way_geometry(geometry, bounds).unwrap()
  assert_eq(lines.length(), 1)
  assert_eq(lines[0][0].lon_nanodegrees, 15L)
  assert_eq(lines[0][1].lon_nanodegrees, 16L)
}

///|
test "exact corner touch selects a way in either direction without emitting a line" {
  let bounds = @moonosm.Bounds::{
    west: 1.5,
    south: 42.5,
    east: 1.54,
    north: 42.52,
  }
  let query = @moonosm.Query::{ ..@moonosm.Query::all(), bounds: Some(bounds), }
  let nodes = [
    geometry_node(1L, 42501000000L, 1499000000L),
    geometry_node(2L, 42498000000L, 1502000000L),
    geometry_node(3L, 42497999999L, 1502000000L),
  ]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let ways = [
    @moonosm.Way(id=1L, refs=[1L, 2L], tags=[]),
    @moonosm.Way(id=2L, refs=[2L, 1L], tags=[]),
    @moonosm.Way(id=3L, refs=[1L, 3L], tags=[]),
  ]
  let selected = @moonosm.select_entities_with_geometry(ways, query, index)
  assert_eq(selected.length(), 2)
  assert_eq(selected[0].id(), 1L)
  assert_eq(selected[1].id(), 2L)
  assert_eq(
    @moonosm.encode_geojson_in_bounds(selected, index, bounds).unwrap(),
    "{\"type\":\"FeatureCollection\",\"features\":[]}",
  )
}

///|
test "fractional decimal corners distinguish contact, a narrow gap and a crossing" {
  let nodes = [
    geometry_node(1L, 40000000000L, 128000000000L),
    geometry_node(2L, 41000000000L, 128000000001L),
    geometry_node(3L, -40000000000L, -128000000000L),
    geometry_node(4L, -40000000001L, -129000000000L),
  ]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  fn check(
    a : Int64,
    b : Int64,
    bounds : @moonosm.Bounds,
    count : Int32,
    lines : Int32,
  ) -> Unit raise {
    let query = @moonosm.Query::{
      ..@moonosm.Query::all(),
      bounds: Some(bounds),
    }
    for refs in [[a, b], [b, a]] {
      let way = @moonosm.Way(id=5L, refs~, tags=[])
      let selected = @moonosm.select_entities_with_geometry([way], query, index)
      assert_eq(selected.length(), count)
      let geometry = @moonosm.resolve_way_geometry(way, index).unwrap()
      assert_eq(
        @moonosm.clip_way_geometry(geometry, bounds).unwrap().length(),
        lines,
      )
    }
  }
  let corner = @moonosm.Bounds::{
    south: 40.5,
    west: 128.0,
    north: 41.0,
    east: 128.0000000005,
  }
  check(1L, 2L, corner, 1, 0)
  check(1L, 2L, { ..corner, east: 128.000000000499, }, 0, 0)
  check(1L, 2L, { ..corner, east: 128.000000000501, }, 1, 1)
  check(
    1L,
    2L,
    { south: 40.0, west: 128.0000000005, north: 40.5, east: 129.0, },
    1,
    0,
  )
  check(
    3L,
    4L,
    { south: -40.0000000005, west: -129.0, north: -40.0, east: -128.5, },
    1,
    0,
  )
}

///|
test "near vertical crossing keeps its midpoint and ten nanodegree visible span" {
  let bounds = @moonosm.Bounds::{
    west: 128.0,
    south: 40.0,
    east: 129.0,
    north: 40.00781251,
  }
  let nodes = [
    geometry_node(1L, 40000000000L, 127999999999L),
    geometry_node(2L, 40015625000L, 128000000001L),
  ]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  for refs in [[1L, 2L], [2L, 1L]] {
    let way = @moonosm.Way(id=1L, refs~, tags=[])
    let geometry = @moonosm.resolve_way_geometry(way, index).unwrap()
    let lines = @moonosm.clip_way_geometry(geometry, bounds).unwrap()
    assert_eq(lines.length(), 1)
    let entry = if refs[0] == 1L { 0 } else { 1 }
    assert_eq(lines[0][entry].lat_nanodegrees, 40007812500L)
    assert_eq(lines[0][1 - entry].lat_nanodegrees, 40007812510L)
  }
}

///|
test "an outside turn separates runs even when both intersections round to one coordinate" {
  let bounds = @moonosm.Bounds::{
    west: 1.5,
    south: 42.5,
    east: 1.54,
    north: 42.52,
  }
  let nodes = [
    geometry_node(1L, 42509996000L, 1501000000L),
    geometry_node(2L, 42510000000L, 1499999900L),
    geometry_node(3L, 42510004000L, 1501000000L),
  ]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let way = @moonosm.Way(id=7L, refs=[1L, 2L, 3L], tags=[])
  let lines = @moonosm.clip_way_geometry(
    @moonosm.resolve_way_geometry(way, index).unwrap(),
    bounds,
  ).unwrap()
  assert_eq(lines.length(), 2)
  assert_eq(lines[0][1].lat_nanodegrees, 42510000000L)
  assert_eq(lines[1][0].lat_nanodegrees, 42510000000L)
  assert_true(
    @moonosm.encode_geojson_in_bounds([way], index, bounds)
    .unwrap()
    .contains("MultiLineString"),
  )
}

///|
test "global spans round negative half ties identically in both directions" {
  // At the prime meridian latitude is -0.5 nanodegrees. A 64-bit
  // intermediate product cannot represent the full span times the numerator.
  let nodes = [
    geometry_node(1L, -90000000000L, -180000000000L),
    geometry_node(2L, 89999999999L, 180000000000L),
  ]
  let index = @moonosm.NodeIndex::from_entities(nodes)
  let bounds = @moonosm.Bounds::{
    west: 0.0,
    south: -90.0,
    east: 90.0,
    north: 90.0,
  }
  for refs in [[1L, 2L], [2L, 1L]] {
    let way = @moonosm.Way(id=1L, refs~, tags=[])
    let geometry = @moonosm.resolve_way_geometry(way, index).unwrap()
    let parts = @moonosm.clip_way_geometry(geometry, bounds).unwrap()
    assert_eq(parts.length(), 1)
    let left = if refs[0] == 1L { 0 } else { 1 }
    assert_eq(parts[0][left].lat_nanodegrees, 0L)
    assert_eq(parts[0][1 - left].lat_nanodegrees, 44999999999L)
    // A tiny displacement west of zero puts the first endpoint below the tie.
    let shifted = @moonosm.clip_way_geometry(geometry, {
      ..bounds,
      west: -1.0e-310,
    }).unwrap()
    assert_eq(shifted[0][left].lat_nanodegrees, -1L)
  }
}
