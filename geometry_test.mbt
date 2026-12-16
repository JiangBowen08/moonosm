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
