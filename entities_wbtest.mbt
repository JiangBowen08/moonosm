///|
test "StringTable errors and byte budgets are propagated" {
  assert_true(read_string_table(b"\x0a\x02x", [], 10, 0) is Err(_))
  assert_true(read_string_table(b"\x0a\x01\xff", [], 10, 0) is Err(_))
  assert_true(read_string_table(b"\x0a\x02ab", [], 1, 0) is Err(_))
  assert_true(read_string_table(b"\x0a\x02ab\x0a\x02cd", [], 3, 0) is Err(_))
  assert_true(
    decode_primitive_block(b"\x0a\x03\x0a\x01x", Limits::default()) is Err(_),
  )
}

///|
test "PrimitiveBlock string budget spans merged StringTable fields" {
  let limits = Limits::{ ..Limits::default(), max_string_bytes: 3, }
  let first = b"\x0a\x06\x0a\x00\x0a\x02ab"
  let block = first + b"\x0a\x04\x0a\x02cd"
  assert_true(
    decode_primitive_block(block, limits)
    is Err(LimitExceeded(limit="string bytes", value=4)),
  )
  assert_true(
    decode_primitive_block(block, { ..limits, max_string_bytes: 4, }) is Ok(_),
  )
  // Check the cumulative byte budget before trying to decode invalid UTF-8.
  assert_true(
    decode_primitive_block(first + b"\x0a\x04\x0a\x02c\xff", limits)
    is Err(LimitExceeded(limit="string bytes", value=4)),
  )
}

///|
test "granularity does not wrap from large protobuf integer" {
  assert_true(
    decode_primitive_block(
      b"\x0a\x02\x0a\x00\x88\x01\x81\x80\x80\x80\x10",
      Limits::default(),
    )
    is Err(_),
  )
  assert_true(
    decode_primitive_block(b"\x0a\x02\x0a\x00\x88\x01\x00", Limits::default())
    is Err(_),
  )
}

///|
test "DenseNodes requires one delimiter per tagged node" {
  let strings = ["", "k", "v"]
  assert_true(
    decode_primitive_group(
      b"\x12\x0a\x08\x02\x40\x00\x48\x00\x50\x01\x50\x02", strings, 100, 0L, 0L,
      10,
    )
    is Err(_),
  )
  assert_eq(
    decode_primitive_group(
      b"\x12\x06\x08\x02\x40\x00\x48\x00", strings, 100, 0L, 0L, 10,
    )
    .unwrap()
    .length(),
    1,
  )
}

///|
test "way reference deltas cannot silently wrap" {
  assert_true(
    decode_way(
      b"\x08\x01\x42\x0b\xfe\xff\xff\xff\xff\xff\xff\xff\xff\x01\x02",
      [""],
    )
    is Err(_),
  )
  assert_true(checked_add(-9223372036854775807L - 1L, -1L) is Err(_))
  assert_eq(checked_add(-5L, 4L).unwrap(), -1L)
}

///|
test "entity budget refuses construction before decoding the next entity" {
  assert_true(
    decode_primitive_group(b"\x0a\x00", [""], 100, 0L, 0L, 0)
    is Err(LimitExceeded(limit="entities", value=1)),
  )
  assert_true(
    decode_primitive_group(
      b"\x12\x06\x08\x02\x40\x00\x48\x00",
      [""],
      100,
      0L,
      0L,
      0,
    )
    is Err(LimitExceeded(limit="entities", value=1)),
  )
}

///|
test "ordinary Node IDs use signed zigzag rather than Way int64 encoding" {
  assert_eq(
    decode_node(b"\x08\x54\x40\x00\x48\x00", [""], 100, 0L, 0L).unwrap().id(),
    42L,
  )
  assert_eq(
    decode_node(b"\x08\x53\x40\x00\x48\x00", [""], 100, 0L, 0L).unwrap().id(),
    -42L,
  )
  assert_eq(decode_way(b"\x08\x2a", [""]).unwrap().id(), 42L)
}

///|
test "same-group DenseNodes merge columns and deltas but not across groups" {
  // Nodes (10, 2, 3), (11, 1, 5) in units of 100 nanodegrees. Mix
  // packed and unpacked columns and split a tag between messages.
  let rows = b"\x12\x08\x08\x14\x40\x04\x48\x06\x50\x00\x12\x0b\x08\x02\x40\x01\x48\x04\x52\x03\x01\x02\x00"
  let columns = b"\x12\x08\x0a\x02\x14\x02\x52\x02\x00\x01\x12\x0c\x42\x02\x04\x01\x4a\x02\x06\x04\x52\x02\x02\x00"
  for group in [rows, columns] {
    let nodes = decode_primitive_group(group, ["", "k", "v"], 100, 0L, 0L, 2).unwrap()
    assert_eq(nodes.length(), 2)
    assert_eq(nodes[0].id(), 10L)
    assert_true(
      nodes[1]
      is Node(
        id=11L,
        coordinate={ lat_nanodegrees: 100L, lon_nanodegrees: 500L, },
        tags=[{ key: "k", value: "v", }],
      ),
    )
  }
  let separate = b"\x0a\x02\x0a\x00\x12\x08\x12\x06\x08\x14\x40\x04\x48\x06\x12\x08\x12\x06\x08\x02\x40\x01\x48\x04"
  let nodes = decode_primitive_block(separate, Limits::default()).unwrap()
  assert_eq(nodes[1].id(), 1L)
}

///|
test "entity diagnostics count the first rejected entity across groups and dense columns" {
  let prefix = b"\x0a\x02\x0a\x00\x12\x0e\x12\x0c\x0a\x02\x02\x02\x42\x02\x00\x00\x4a\x02\x00\x00"
  let limits = Limits::{ ..Limits::default(), max_entities: 2, }
  for
    tail in [
      b"\x12\x04\x1a\x02\x08\x01", b"\x12\x08\x12\x06\x08\x02\x40\x00\x48\x00",
    ] {
    assert_true(
      decode_primitive_block(prefix + tail, limits)
      is Err(LimitExceeded(limit="entities", value=3)),
    )
  }
  assert_true(
    decode_primitive_block(prefix, { ..limits, max_entities: 0, })
    is Err(LimitExceeded(limit="entities", value=1)),
  )
}

///|
test "string table index zero is reserved, not an empty tag or member role" {
  let strings = ["", "k", ""]
  assert_true(decode_tags([1], [0], strings) is Err(_))
  assert_true(decode_tags([0], [1], strings) is Err(_))
  assert_true(decode_tags([1], [2], strings) is Ok([{ key: "k", value: "", }]))
  assert_true(
    decode_primitive_group(
      b"\x12\x0b\x08\x02\x40\x00\x48\x00\x52\x03\x01\x00\x00", strings, 100, 0L,
      0L, 2,
    )
    is Err(_),
  )
  assert_true(
    decode_relation(b"\x08\x01\x40\x00\x48\x02\x50\x00", strings) is Err(_),
  )
  assert_true(
    decode_relation(b"\x08\x01\x40\x02\x48\x02\x50\x00", strings) is Ok(_),
  )
}

///|
test "one primitive type per group, while unknown fields remain skippable" {
  let node = b"\x0a\x06\x08\x02\x40\x00\x48\x00"
  let way = b"\x1a\x02\x08\x02"
  let relation = b"\x22\x02\x08\x03"
  let dense = b"\x12\x06\x08\x02\x40\x00\x48\x00"
  for
    group in [
      node + way,
      way + relation,
      dense + node,
      relation + dense,
      way + b"\x2a\x02\x08\x04",
    ] {
    assert_true(
      decode_primitive_group(group, [""], 100, 0L, 0L, 2)
      is Err(InvalidPrimitive(..)),
    )
  }
  assert_eq(
    decode_primitive_group(way + b"\x7a\x00" + way, [""], 100, 0L, 0L, 2)
    .unwrap()
    .length(),
    2,
  )
}

///|
test "a truncated dense fragment cannot borrow bytes from the next fragment" {
  // A missing byte in a packed ID must not be filled by the next message.
  let group = b"\x12\x02\x0a\x01\x12\x05\x02\x40\x00\x48\x00"
  assert_true(
    decode_primitive_group(group, [""], 100, 0L, 0L, 1)
    is Err(InvalidPrimitive(..)),
  )
  assert_true(
    entity_limit_error(0x7fffffff)
    is LimitExceeded(limit="entities", value=0x7fffffff),
  )
}

///|
test "tag keys must be unique by text per entity, not by table offset" {
  let table = ["", "name", "A", "B", "name", "Name"]
  assert_true(
    decode_tags([1, 4], [2, 3], table)
    is Err(InvalidPrimitive(reason="duplicate tag key")),
  )
  assert_true(decode_tags([1, 5], [2, 2], table) is Ok(_))
  let tags = b"\x12\x02\x01\x01\x1a\x02\x02\x02"
  assert_true(decode_way(b"\x08\x01" + tags, table) is Err(_))
  assert_true(decode_relation(b"\x08\x01" + tags, table) is Err(_))
}

///|
test "dense tag uniqueness resets at each node, not at fragment boundaries" {
  let table = ["", "name", "A", "B", "name"]
  let split = b"\x12\x0a\x08\x02\x40\x00\x48\x00\x52\x02\x01\x02\x12\x05\x52\x03\x04\x03\x00"
  assert_true(
    decode_primitive_group(split, table, 100, 0L, 0L, 1)
    is Err(InvalidPrimitive(reason="duplicate tag key")),
  )
  let separate = b"\x12\x14\x0a\x02\x02\x02\x42\x02\x00\x00\x4a\x02\x00\x00\x52\x06\x01\x02\x00\x04\x03\x00"
  assert_eq(
    decode_primitive_group(separate, table, 100, 0L, 0L, 2).unwrap().length(),
    2,
  )
}

///|
test "StringTable views borrow the block and respect nested field bounds" {
  let block = b"\x0a\x05\x0a\x00\x0a\x02x\x10\x01"
  let reader = ProtoReader::new(block)
  assert_eq(reader.read_tag(), proto_tag(1, 2))
  let table = reader.read_view()
  assert_true(physical_equal(table.data(), block))
  assert_eq(reader.read_tag(), proto_tag(2, 0))
  // The missing byte must not be borrowed from the next block field.
  assert_true(
    decode_primitive_block(block, Limits::default())
    is Err(InvalidPrimitive(reason="malformed StringTable")),
  )
}
