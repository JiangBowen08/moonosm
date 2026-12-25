///|
test "BlobHeader rejects datasize truncation and negative int32" {
  assert_true(
    parse_blob_header(b"\x0a\x01x\x18\x80\x80\x80\x80\x10", 0) is Err(_),
  )
  assert_true(
    parse_blob_header(b"\x0a\x01x\x18\xff\xff\xff\xff\x0f", 0) is Err(_),
  )
  assert_eq(parse_blob_header(b"\x0a\x01x\x18\x00", 0).unwrap(), ("x", 0))
}

///|
test "invalid limits fail before input processing" {
  let limits = Limits::{ ..Limits::default(), max_entities: -1, }
  assert_true(read_blocks(b"", limits) is Err(_))
  assert_true(decode_primitive_block(b"", limits) is Err(_))
  assert_true(decode_raw_blob(b"\x0a\x00", limits) is Err(_))
}

///|
test "zlib raw_size is a nonnegative int32 and reports the actual declared length" {
  let high = Limits::{ ..Limits::default(), max_raw_bytes: 0x7fffffff, }
  assert_true(
    decode_raw_blob(b"\x10\x80\x80\x80\x80\x08\x1a\x00", high)
    is Err(InvalidPayload(..)),
  )
  let low = Limits::{ ..high, max_raw_bytes: 3, }
  assert_true(
    decode_raw_blob(b"\x10\x64\x1a\x00", low)
    is Err(LimitExceeded(limit="raw bytes", value=100)),
  )
}

///|
test "PBF ceilings are exclusive even when user limits are higher" {
  let high = Limits::{
    ..Limits::default(),
    max_header_bytes: 65536,
    max_raw_bytes: 0x7fffffff,
  }
  assert_true(
    read_blocks(b"\x00\x01\x00\x00", high) is Err(HeaderTooLarge(size=65536)),
  )
  assert_true(
    read_blocks(b"\x00\x00\xff\xff", high) is Err(Truncated(offset=4)),
  )
  assert_true(
    decode_raw_blob(b"\x10\x80\x80\x80\x10\x1a\x00", high)
    is Err(LimitExceeded(limit="raw bytes", value=33554432)),
  )
  assert_true(
    decode_raw_blob(b"\x10\xff\xff\xff\x0f\x1a\x00", high)
    is Err(InvalidPayload(..)),
  )
}

///|
test "BlobHeader length is unsigned, including the high bit" {
  let limits = Limits::default()
  assert_true(
    read_blocks(b"\x00\x00\x00\x00", limits)
    is Err(InvalidHeader(offset=0, reason="empty header")),
  )
  assert_true(
    read_blocks(b"\x7f\xff\xff\xff", limits)
    is Err(HeaderTooLarge(size=2147483647)),
  )
  assert_true(
    read_blocks(b"\x80\x00\x00\x00", limits)
    is Err(
      InvalidHeader(
        offset=0,
        reason="BlobHeader exceeds byte limit: 2147483648",
      ),
    ),
  )
  // A valid empty payload in the first frame advances the offset by 9 bytes.
  assert_true(
    read_blocks(b"\x00\x00\x00\x05\x0a\x01x\x18\x00\xff\xff\xff\xff", limits)
    is Err(
      InvalidHeader(
        offset=9,
        reason="BlobHeader exceeds byte limit: 4294967295",
      ),
    ),
  )
}
