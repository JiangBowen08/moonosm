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
