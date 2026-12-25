///|
test "coordinate arithmetic rejects wrap and geographic overflow" {
  assert_true(make_coordinate(9223372036854775807L, 0L, 100, 0L, 0L) is Err(_))
  assert_true(make_coordinate(0L, 0L, 100, 90000000001L, 0L) is Err(_))
  assert_eq(
    make_coordinate(-900000000L, 1800000000L, 100, 0L, 0L).unwrap().latitude(),
    -90.0,
  )
  assert_true(checked_add(9223372036854775807L, 1L) is Err(_))
}

///|
test "OSM offset can cancel an intermediate product beyond Int64" {
  let max = 9223372036854775807L
  let min = -9223372036854775807L - 1L
  let point = make_coordinate(
    4611686018427387904L, -4611686018427387905L, 2, min, max,
  ).unwrap()
  assert_eq(point.lat_nanodegrees, 0L)
  assert_eq(point.lon_nanodegrees, -3L)
  let edge = make_coordinate(
    4611686063427387904L,
    -4611686108427387903L,
    2,
    min,
    max - 1L,
  ).unwrap()
  assert_eq(edge.lat_nanodegrees, 90000000000L)
  assert_eq(edge.lon_nanodegrees, -180000000000L)
  assert_true(make_coordinate(4611686063427387905L, 0L, 2, min, 0L) is Err(_))
  assert_true(make_coordinate(0L, -4611686108427387904L, 2, 0L, max) is Err(_))
}
