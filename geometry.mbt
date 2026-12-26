///|
/// An OSM node lookup built once for resolving many ways.
pub struct NodeIndex {
  coordinates : Map[Int64, Coordinate]
  duplicate_ids : Int32
}

///|
/// Resolved way references remain positionally aligned only when complete.
pub(all) struct WayGeometry {
  way_id : Int64
  coordinates : Array[Coordinate]
  missing_node_ids : Array[Int64]
  closed : Bool
}

///|
/// Build a lookup in O(nodes). The first occurrence of a duplicate node ID wins.
pub fn NodeIndex::from_entities(entities : Array[Entity]) -> NodeIndex {
  let coordinates : Map[Int64, Coordinate] = Map::Map([])
  let mut duplicate_ids = 0
  for entity in entities {
    match entity {
      Node(id~, coordinate~, ..) =>
        if coordinates.contains(id) {
          duplicate_ids += 1
        } else {
          coordinates.set(id, coordinate)
        }
      _ => ()
    }
  }
  { coordinates, duplicate_ids, }
}

///|
pub fn NodeIndex::node_count(self : NodeIndex) -> Int32 {
  self.coordinates.length()
}

///|
pub fn NodeIndex::duplicate_count(self : NodeIndex) -> Int32 {
  self.duplicate_ids
}

///|
pub fn NodeIndex::coordinate(self : NodeIndex, id : Int64) -> Coordinate? {
  self.coordinates.get(id)
}

///|
/// Compute the geographic extent of nodes and fully resolved ways.
/// Relations are skipped because their member geometry is not inferred.
pub fn bounds_of_entities(
  entities : Array[Entity],
  index : NodeIndex,
) -> Result[Bounds?, OsmError] {
  let mut extent : Bounds? = None
  for entity in entities {
    match entity {
      Node(coordinate~, ..) => extent = Some(extend_bounds(extent, coordinate))
      Way(..) => {
        let geometry = match resolve_way_geometry(entity, index) {
          Ok(resolved) => resolved
          Err(problem) => return Err(problem)
        }
        if geometry.missing_node_ids.length() > 0 {
          return Err(
            InvalidPrimitive(reason="cannot bound a way with missing nodes"),
          )
        }
        for coordinate in geometry.coordinates {
          extent = Some(extend_bounds(extent, coordinate))
        }
      }
      Relation(..) => ()
    }
  }
  Ok(extent)
}

///|
fn extend_bounds(current : Bounds?, coordinate : Coordinate) -> Bounds {
  let latitude = coordinate.latitude()
  let longitude = coordinate.longitude()
  match current {
    Some(bounds) =>
      {
        south: bounds.south.min(latitude),
        west: bounds.west.min(longitude),
        north: bounds.north.max(latitude),
        east: bounds.east.max(longitude),
      }
    None =>
      { south: latitude, west: longitude, north: latitude, east: longitude, }
  }
}

///|
/// Resolve a way without inventing coordinates for absent or out-of-extract nodes.
pub fn resolve_way_geometry(
  way : Entity,
  index : NodeIndex,
) -> Result[WayGeometry, OsmError] {
  match way {
    Way(id~, refs~, ..) => {
      let coordinates : Array[Coordinate] = []
      let missing_node_ids : Array[Int64] = []
      for node_id in refs {
        match index.coordinate(node_id) {
          Some(coordinate) => coordinates.push(coordinate)
          None => missing_node_ids.push(node_id)
        }
      }
      let complete = missing_node_ids.length() == 0
      let closed = complete &&
        refs.length() > 2 &&
        refs[0] == refs[refs.length() - 1]
      Ok({ way_id: id, coordinates, missing_node_ids, closed, })
    }
    _ => Err(InvalidPrimitive(reason="geometry resolution requires a Way"))
  }
}

///|
// Compare in degrees as Coordinate does: multiplying a decimal grid edge
// by 1e9 and blindly applying ceil/floor can lose an exact boundary point.
fn grid_edge(degrees : Double, lower~ : Bool) -> Int64 {
  let nearest = (degrees * 1000000000.0).round().to_int64()
  let position = nearest.to_double() / 1000000000.0
  if lower && position < degrees {
    nearest + 1L
  } else if !lower && position > degrees {
    nearest - 1L
  } else {
    nearest
  }
}

///|
/// Clip a resolved way to a rectangle, preserving separate in-bounds runs.
pub fn clip_way_geometry(
  geometry : WayGeometry,
  bounds : Bounds,
) -> Result[Array[Array[Coordinate]], OsmError] {
  if !bounds.valid() {
    return Err(InvalidPrimitive(reason="clipping bounds are invalid"))
  }
  if geometry.missing_node_ids.length() > 0 {
    return Err(InvalidPrimitive(reason="cannot clip a way with missing nodes"))
  }
  let clipped : Array[Array[Coordinate]] = []
  let current : Array[Coordinate] = []
  if geometry.coordinates.length() < 2 {
    return Ok(clipped)
  }
  // Clip in continuous space first. Constrain only the rounded output, so
  // even a nearly horizontal segment keeps its original intersection span.
  let south = grid_edge(bounds.south, lower=true)
  let west = grid_edge(bounds.west, lower=true)
  let north = grid_edge(bounds.north, lower=false)
  let east = grid_edge(bounds.east, lower=false)
  if south > north || west > east {
    return Ok(clipped)
  }
  fn inside(point : Coordinate) -> Coordinate {
    {
      lat_nanodegrees: point.lat_nanodegrees.max(south).min(north),
      lon_nanodegrees: point.lon_nanodegrees.max(west).min(east),
    }
  }
  for segment in 1..<geometry.coordinates.length() {
    let start = geometry.coordinates[segment - 1]
    let finish = geometry.coordinates[segment]
    match clip_segment(start, finish, bounds) {
      Some((first, last)) => {
        let clipped_start = inside(first)
        let clipped_finish = inside(last)
        if current.length() == 0 {
          current.push(clipped_start)
        } else if !coordinate_in_bounds(start, bounds) ||
          !coordinates_equal(current[current.length() - 1], clipped_start) {
          if current.length() > 1 {
            clipped.push(current.copy())
          }
          current.clear()
          current.push(clipped_start)
        }
        if !coordinates_equal(current[current.length() - 1], clipped_finish) {
          current.push(clipped_finish)
        }
      }
      None => {
        if current.length() > 1 {
          clipped.push(current.copy())
        }
        current.clear()
      }
    }
  }
  if current.length() > 1 {
    clipped.push(current)
  }
  Ok(clipped)
}

///|
fn coordinates_equal(left : Coordinate, right : Coordinate) -> Bool {
  left.lat_nanodegrees == right.lat_nanodegrees &&
  left.lon_nanodegrees == right.lon_nanodegrees
}

///|
// GIS-valid lines need two distinct positions, not merely two node references.
// Compare exact nanodegrees: short valid lines and closed A-B-A ways survive.
fn has_line_extent(coordinates : Array[Coordinate]) -> Bool {
  if coordinates.length() < 2 {
    return false
  }
  let first = coordinates[0]
  for index in 1..<coordinates.length() {
    if !coordinates_equal(first, coordinates[index]) {
      return true
    }
  }
  false
}

///|
/// Select nodes and complete ways intersecting a bounds rectangle, plus
/// relations selected by type/tags. Way intersection is based on its segments.
pub fn select_entities_with_geometry(
  entities : Array[Entity],
  query : Query,
  index : NodeIndex,
) -> Array[Entity] {
  if query.bounds is Some(bounds) && !bounds.valid() {
    return []
  }
  let output : Array[Entity] = []
  for entity in entities {
    if !query_includes_type(entity, query) ||
      !query_matches_tags(entity, query.required_tags) {
      continue
    }
    let matches_bounds = match (entity, query.bounds) {
      (_, None) => true
      (Node(coordinate~, ..), Some(bounds)) =>
        coordinate_in_bounds(coordinate, bounds)
      (Way(..), Some(bounds)) =>
        match resolve_way_geometry(entity, index) {
          Ok(geometry) => geometry_intersects_bounds(geometry, bounds)
          Err(_) => false
        }
      (Relation(..), Some(_)) => true
    }
    if matches_bounds {
      output.push(entity)
    }
  }
  output
}

///|
fn geometry_intersects_bounds(geometry : WayGeometry, bounds : Bounds) -> Bool {
  if geometry.missing_node_ids.length() > 0 ||
    geometry.coordinates.length() == 0 {
    return false
  }
  for coordinate in geometry.coordinates {
    if coordinate_in_bounds(coordinate, bounds) {
      return true
    }
  }
  for index in 1..<geometry.coordinates.length() {
    if segment_intersects_bounds(
        geometry.coordinates[index - 1],
        geometry.coordinates[index],
        bounds,
      ) {
      return true
    }
  }
  false
}

///|
fn segment_intersects_bounds(
  start : Coordinate,
  finish : Coordinate,
  bounds : Bounds,
) -> Bool {
  clip_segment(start, finish, bounds) is Some(_)
}

///|
// Segment parameters use positive denominators. Products of two geographic
// nanodegree spans can exceed Int64, even though each coordinate fits easily.
priv struct ClipRatio {
  num : BigInt
  den : BigInt
}

///|
// Boundaries use the shortest round-tripping decimal, just like displayed
// coordinates. Treating a half-grid edge as its binary approximation can
// turn a corner touch into a miss or a line on a nearly vertical segment.
fn edge_nanodegrees(degrees : Double) -> ClipRatio {
  let nearest = (degrees * 1000000000.0).round().to_int64()
  if nearest.to_double() / 1000000000.0 == degrees {
    return { num: BigInt::from_int64(nearest), den: 1N, }
  }
  // Bounds::valid guarantees a finite magnitude <= 180. The significand
  // fits in Int64; very small degrees can need a much larger denominator.
  let mut digits = 0L
  let mut fractional = false
  let mut places = 0
  let mut in_exponent = false
  let mut sign = 1
  let mut exponent = 0
  for c in degrees.abs().to_string() {
    match c {
      '.' => fractional = true
      'e' | 'E' => in_exponent = true
      '-' => sign = -1
      '+' => ()
      _ => {
        let digit = c.to_int() - '0'.to_int()
        if in_exponent {
          exponent = exponent * 10 + digit
        } else {
          digits = digits * 10L + digit.to_int64()
          if fractional {
            places += 1
          }
        }
      }
    }
  }
  let num = BigInt::from_int64(if degrees < 0.0 { -digits } else { digits })
  let power = places - sign * exponent - 9
  { num, den: BigInt::pow(10N, BigInt::from_int(power)), }
}

///|
fn crossing_ratio(a : Int64, b : Int64, degrees : Double) -> ClipRatio {
  let edge = edge_nanodegrees(degrees)
  let origin = BigInt::from_int64(a)
  let num = edge.num - origin * edge.den
  let den = (BigInt::from_int64(b) - origin) * edge.den
  if b > a {
    { num, den, }
  } else {
    { num: -num, den: -den, }
  }
}

///|
fn clip_segment(
  start : Coordinate,
  finish : Coordinate,
  bounds : Bounds,
) -> (Coordinate, Coordinate)? {
  let x0 = start.longitude()
  let x1 = finish.longitude()
  let y0 = start.latitude()
  let y1 = finish.latitude()
  // Most segments are wholly inside or wholly beyond a single edge.
  if x0.max(x1) < bounds.west ||
    x0.min(x1) > bounds.east ||
    y0.max(y1) < bounds.south ||
    y0.min(y1) > bounds.north {
    return None
  }
  if coordinate_in_bounds(start, bounds) && coordinate_in_bounds(finish, bounds) {
    return Some((start, finish))
  }
  let mut lower = ClipRatio::{ num: 0N, den: 1N, }
  let mut upper = ClipRatio::{ num: 1N, den: 1N, }
  fn cut(
    a : Int64,
    b : Int64,
    edge : Double,
    outside_a : Bool,
    outside_b : Bool,
  ) -> Unit {
    if outside_a || outside_b {
      // Exactly one endpoint is outside, so a != b.
      let t = crossing_ratio(a, b, edge)
      if outside_a {
        if t.num * lower.den > lower.num * t.den {
          lower = t
        }
      } else if t.num * upper.den < upper.num * t.den {
        upper = t
      }
    }
  }
  cut(
    start.lon_nanodegrees,
    finish.lon_nanodegrees,
    bounds.west,
    x0 < bounds.west,
    x1 < bounds.west,
  )
  cut(
    start.lon_nanodegrees,
    finish.lon_nanodegrees,
    bounds.east,
    x0 > bounds.east,
    x1 > bounds.east,
  )
  cut(
    start.lat_nanodegrees,
    finish.lat_nanodegrees,
    bounds.south,
    y0 < bounds.south,
    y1 < bounds.south,
  )
  cut(
    start.lat_nanodegrees,
    finish.lat_nanodegrees,
    bounds.north,
    y0 > bounds.north,
    y1 > bounds.north,
  )
  if lower.num * upper.den > upper.num * lower.den {
    return None
  }
  Some(
    (
      interpolate_coordinate(start, finish, lower),
      interpolate_coordinate(start, finish, upper),
    ),
  )
}

///|
fn interpolate_coordinate(
  start : Coordinate,
  finish : Coordinate,
  ratio : ClipRatio,
) -> Coordinate {
  if ratio.num == 0N {
    return start
  }
  if ratio.num == ratio.den {
    return finish
  }
  // Measure from the lesser coordinate. Half ties go towards positive
  // infinity like Double::round, independent of traversal direction.
  fn axis(a : Int64, b : Int64) -> Int64 {
    let origin = BigInt::from_int64(a.min(b))
    let span = BigInt::from_int64(a.max(b)) - origin
    let distance = if a <= b { ratio.num } else { ratio.den - ratio.num }
    (origin + (span * distance + ratio.den / 2N) / ratio.den).to_int64()
  }
  {
    lat_nanodegrees: axis(start.lat_nanodegrees, finish.lat_nanodegrees),
    lon_nanodegrees: axis(start.lon_nanodegrees, finish.lon_nanodegrees),
  }
}

///|
/// Export nodes and fully resolved, non-zero-length ways as GeoJSON.
/// Relations, incomplete ways and ways with only one distinct position are omitted.
pub fn encode_geojson(entities : Array[Entity], index : NodeIndex) -> String {
  let builder = StringBuilder()
  builder.write_string("{\"type\":\"FeatureCollection\",\"features\":[")
  let mut emitted = 0
  for entity in entities {
    match entity {
      Node(id~, coordinate~, tags~) => {
        if emitted > 0 {
          builder.write_char(',')
        }
        write_geojson_feature_start(builder, "node", id, tags)
        builder.write_string(
          "\"geometry\":{\"type\":\"Point\",\"coordinates\":[",
        )
        builder.write_string(coordinate.longitude().to_string())
        builder.write_char(',')
        builder.write_string(coordinate.latitude().to_string())
        builder.write_string("]}}")
        emitted += 1
      }
      Way(id~, refs~, tags~) => {
        let way = Way(id~, refs~, tags~)
        match resolve_way_geometry(way, index) {
          Ok(geometry) =>
            if geometry.missing_node_ids.length() == 0 &&
              has_line_extent(geometry.coordinates) {
              if emitted > 0 {
                builder.write_char(',')
              }
              write_geojson_feature_start(builder, "way", id, tags)
              builder.write_string(
                "\"geometry\":{\"type\":\"LineString\",\"coordinates\":[",
              )
              for coordinate_index, coordinate in geometry.coordinates {
                if coordinate_index > 0 {
                  builder.write_char(',')
                }
                builder.write_char('[')
                builder.write_string(coordinate.longitude().to_string())
                builder.write_char(',')
                builder.write_string(coordinate.latitude().to_string())
                builder.write_char(']')
              }
              builder.write_string("]}}")
              emitted += 1
            }
          Err(_) => ()
        }
      }
      Relation(..) => ()
    }
  }
  builder.write_string("]}")
  builder.to_string()
}

///|
/// Export in-bounds nodes and clipped ways as a GeoJSON FeatureCollection.
/// Missing way references are errors so a partial line is never implied.
pub fn encode_geojson_in_bounds(
  entities : Array[Entity],
  index : NodeIndex,
  bounds : Bounds,
) -> Result[String, OsmError] {
  if !bounds.valid() {
    return Err(InvalidPrimitive(reason="GeoJSON bounds are invalid"))
  }
  let builder = StringBuilder()
  builder.write_string("{\"type\":\"FeatureCollection\",\"features\":[")
  let mut emitted = 0
  for entity in entities {
    match entity {
      Node(id~, coordinate~, tags~) =>
        if coordinate_in_bounds(coordinate, bounds) {
          if emitted > 0 {
            builder.write_char(',')
          }
          write_geojson_feature_start(builder, "node", id, tags)
          builder.write_string(
            "\"geometry\":{\"type\":\"Point\",\"coordinates\":[",
          )
          write_geojson_coordinate(builder, coordinate)
          builder.write_string("]}}")
          emitted += 1
        }
      Way(id~, refs~, tags~) => {
        let geometry = match
          resolve_way_geometry(Way(id~, refs~, tags~), index) {
          Ok(value) => value
          Err(problem) => return Err(problem)
        }
        let lines = match clip_way_geometry(geometry, bounds) {
          Ok(value) => value
          Err(problem) => return Err(problem)
        }
        if lines.length() > 0 {
          if emitted > 0 {
            builder.write_char(',')
          }
          write_geojson_feature_start(builder, "way", id, tags)
          if lines.length() == 1 {
            builder.write_string(
              "\"geometry\":{\"type\":\"LineString\",\"coordinates\":[",
            )
            write_geojson_line(builder, lines[0])
            builder.write_string("]}}")
          } else {
            builder.write_string(
              "\"geometry\":{\"type\":\"MultiLineString\",\"coordinates\":[",
            )
            for line_index, line in lines {
              if line_index > 0 {
                builder.write_char(',')
              }
              builder.write_char('[')
              write_geojson_line(builder, line)
              builder.write_char(']')
            }
            builder.write_string("]}}")
          }
          emitted += 1
        }
      }
      Relation(..) => ()
    }
  }
  builder.write_string("]}")
  Ok(builder.to_string())
}

///|
fn write_geojson_line(
  builder : StringBuilder,
  line : Array[Coordinate],
) -> Unit {
  for coordinate_index, coordinate in line {
    if coordinate_index > 0 {
      builder.write_char(',')
    }
    builder.write_char('[')
    write_geojson_coordinate(builder, coordinate)
    builder.write_char(']')
  }
}

///|
fn write_geojson_coordinate(
  builder : StringBuilder,
  coordinate : Coordinate,
) -> Unit {
  builder.write_string(coordinate.longitude().to_string())
  builder.write_char(',')
  builder.write_string(coordinate.latitude().to_string())
}

///|
fn write_geojson_feature_start(
  builder : StringBuilder,
  kind : String,
  id : Int64,
  tags : Array[Tag],
) -> Unit {
  builder.write_string("{\"type\":\"Feature\",\"properties\":{\"osm_type\":")
  builder.write_json_string(kind)
  builder.write_string(",\"osm_id\":")
  builder.write_string(id.to_string())
  builder.write_string(",\"tags\":")
  encode_tags_json(builder, tags)
  builder.write_string("},")
}
