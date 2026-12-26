// External oracle only; install osm-pbf-parser@2.3.0 in a separate directory.
// Usage: node compare_reference.cjs PARSER_DIRECTORY INPUT.pbf OUTPUT.jsonl
const fs = require("node:fs");
const path = require("node:path");
const {Readable, Transform, Writable} = require("node:stream");
const {pipeline} = require("node:stream/promises");
const assert = require("node:assert/strict");

// Default stream decoding silently maps malformed bytes to a valid U+FFFD.
// Decode across buffer boundaries and flush to catch a truncated final code point.
async function* jsonLines(source) {
  const decoder = new TextDecoder("utf-8", {fatal: true, ignoreBOM: true});
  const chunks = typeof source === "string" ? fs.createReadStream(source) : source;
  let partial = "";
  for await (const chunk of chunks) {
    const lines = decoder.decode(chunk, {stream: true}).split("\n");
    lines[0] = partial + lines[0];
    partial = lines.pop();
    yield* lines; // JSON.parse accepts the remaining CR in CRLF input.
  }
  partial += decoder.decode();
  if (partial) yield partial;
}

// Plain objects reorder integer-like keys. Retain the JSON token order without
// adding fields to the record or holding on to records after comparison.
const jsonTagKeys = new WeakMap();

// JSON.parse validates syntax, but silently keeps the last duplicate key.
// Scan complete string tokens so braces/quotes inside tag values are inert.
function parseRecord(line) {
  const row = JSON.parse(line);
  const objects = [];
  const tokens = /"(?:\\.|[^"\\])*"(\s*:)?|[{}]|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g;
  let token, key;
  while ((token = tokens.exec(line)) !== null) {
    const text = token[0];
    if (text === "{") {
      const keys = new Set();
      if (objects.length === 1 && key === "tags") jsonTagKeys.set(row, keys);
      objects.push(keys);
    } else if (text === "}") objects.pop();
    else if (token[1]) {
      key = JSON.parse(text.slice(0, -token[1].length));
      const keys = objects[objects.length - 1];
      assert(!keys.has(key), `duplicate JSON key: ${key}`);
      keys.add(key);
    } else if (text[0] !== '"') {
      // Do not let rounding to a JS Number hide fractional IDs or sub-grid
      // coordinate changes. Only lat/lon can be non-integer JSON numbers.
      if (key === "lat" || key === "lon") {
        const [mantissa, exponent = "0"] = text.toLowerCase().split("e");
        const fractional = (mantissa.split(".")[1] || "").length;
        const digits = mantissa.replace(".", "");
        let zeros = 0;
        while (digits[digits.length - zeros - 1] === "0") zeros++;
        assert(!/[1-9]/.test(digits) || fractional - Number(exponent) - zeros <= 9,
          "coordinate off the nanodegree grid");
      } else {
        assert(/^-?\d+$/.test(text) && Number.isSafeInteger(Number(text)), "expected safe integer");
      }
    }
  }
  return row;
}

// Capture ordered pairs before the reference converts tags to JS properties.
// It can silently shorten unequal columns, so check those before comparing.
function blockTags(block, offsets = {lat: 0n, lon: 0n}, positions = [], counts) {
  // Two passes through the same decoder can lose the same records. Compare
  // their shape with the wire scan before accepting even an empty batch.
  if (counts) assert.equal(block.primitivegroup.length, counts.groups, "reference group count mismatch");
  const decoder = new TextDecoder("utf-8", {fatal: true, ignoreBOM: true});
  const strings = block.stringtable.s.map(bytes => decoder.decode(bytes));
  assert.equal(strings[0], "", "invalid reference StringTable");
  const text = i => {
    assert(i > 0 && i < strings.length, "invalid reference string index");
    return strings[i];
  };
  const tags = [];
  for (const {nodes, dense, ways, relations} of block.primitivegroup) {
    // The pinned reference warns and silently omits non-dense nodes.
    assert(!nodes?.length, "reference parser does not support ordinary Node records");
    if (dense) {
      assert(dense.id.length === dense.lat.length && dense.id.length === dense.lon.length,
        "inconsistent reference DenseNodes columns");
      const values = dense.keys_vals;
      let pos = 0;
      let lat = 0n, lon = 0n;
      for (let i = 0; i < dense.id.length; i++) {
        // Applying a large offset in degrees loses precision to cancellation.
        // Use the reference schema's deltas and apply signed offsets in integer
        // nanodegrees, converting to degrees only after the addition.
        if (offsets.lat || offsets.lon) {
          lat += BigInt(dense.lat[i]);
          lon += BigInt(dense.lon[i]);
          const scale = BigInt(block.granularity);
          const y = offsets.lat + lat * scale, x = offsets.lon + lon * scale;
          assert(y >= -90000000000n && y <= 90000000000n &&
            x >= -180000000000n && x <= 180000000000n, "invalid reference position");
          positions[tags.length] = {lat: Number(y) / 1e9, lon: Number(x) / 1e9};
        }
        const pairs = [];
        if (values.length) {
          while (values[pos] !== 0) {
            assert(pos + 1 < values.length, "unterminated reference tags");
            pairs.push([text(values[pos]), text(values[pos + 1])]);
            pos += 2;
          }
          pos++;
        }
        tags.push(pairs);
      }
      assert.equal(pos, values.length, "trailing reference tags");
    }
    for (const relation of relations) {
      assert(relation.roles_sid.length === relation.memids.length &&
        relation.types.length === relation.memids.length, "inconsistent reference member columns");
      relation.roles_sid.forEach(text);
    }
    for (const {keys, vals} of [...ways, ...relations]) {
      assert.equal(keys.length, vals.length, "inconsistent reference tag columns");
      tags.push(keys.map((key, i) => [text(key), text(vals[i])]));
    }
  }
  if (counts) assert.equal(tags.length, counts.entities, "reference entity count mismatch");
  return tags;
}

// Check the wire representation *before* the pinned decoder can discard
// a message, read an unpacked value as a length, or round a ZigZag varint.
// The external parser still supplies the schema, entities and tag columns.
function scan(bytes, visit, packed = false) {
  let pos = 0;
  function uint() {
    let value = 0n;
    for (let shift = 0n; shift <= 63n; shift += 7n) {
      const byte = bytes[pos++];
      assert(byte !== undefined && (shift < 63n || byte <= 1), "invalid reference varint");
      value |= BigInt(byte & 127) << shift;
      if (byte < 128) return value;
    }
  }
  while (pos < bytes.length) {
    if (packed) {
      visit(uint());
      continue;
    }
    const start = pos;
    const tag = Number(uint());
    assert(tag >= 8 && tag <= 0xffffffff, "invalid reference tag");
    const field = tag >>> 3, wire = tag & 7;
    if (wire === 0) visit(field, uint(), start);
    else {
      assert([1, 2, 5].includes(wire), "unsupported reference wire type");
      const length = wire === 2 ? Number(uint()) : wire === 1 ? 8 : 4;
      assert(length <= bytes.length - pos, "truncated reference field");
      visit(field, wire === 2 ? bytes.subarray(pos, pos + length) : null, start);
      pos += length;
    }
  }
}

// The pinned schema can read beyond nested Info/DenseInfo on valid unpacked
// metadata, or consume a tenth byte for a nine-byte offset or ChangeSet ID.
// On a private copy only, route these fields through its unknown-field skip:
// set the low four field-number bits to 1 (unused fields 15 / 31 here).
// Wire type, varint width, lengths and all entity/column bytes stay intact.
function skipInReference(bytes, start) {
  bytes[start] |= 0x78;
}

const columns = {2: [1, 8, 9, 10], 3: [2, 3, 8], 4: [2, 3, 8, 9, 10]};
function checkColumns(kind, bytes) {
  let entities = kind === 2 ? 0 : 1; // one Way/Relation, or one per dense ID
  scan(bytes, (field, value, start) => {
    if (field === (kind === 2 ? 5 : 4)) {
      // Metadata is not part of the JSONL contract. Neither reference pass
      // should interpret these bytes as entity columns or skip their siblings.
      skipInReference(bytes, start);
    } else if (kind !== 2 && field === 1) {
      // The pinned int64 decoder does not decode negative two's complement IDs.
      assert(typeof value === "bigint" && value <= BigInt(Number.MAX_SAFE_INTEGER),
        "unsupported negative or unsafe reference ID");
    } else if (columns[kind].includes(field)) {
      assert(Buffer.isBuffer(value), "reference requires packed primitive columns");
      scan(value, n => {
        if (kind === 2 && field === 1) entities++;
        assert(BigInt(Number(n)) === n && n <= 2n * BigInt(Number.MAX_SAFE_INTEGER),
          "inexact reference column integer");
      }, true);
    }
  });
  return entities;
}

function checkBlock(raw) {
  const data = Buffer.from(raw);
  let tables = 0;
  const counts = {groups: 0, entities: 0};
  const offsets = {lat: 0n, lon: 0n};
  scan(data, (field, value, start) => {
    if (field === 1) {
      tables++;
      assert(Buffer.isBuffer(value), "invalid reference StringTable");
      scan(value, (id, entry) => {
        if (id === 1) assert(Buffer.isBuffer(entry), "invalid reference string");
      });
    } else if (field === 17) {
      assert(typeof value === "bigint" && value > 0n && value <= 0x7fffffffn,
        "invalid reference granularity");
    } else if (field === 18) {
      skipInReference(data, start); // date_granularity is metadata only
    } else if (field === 19 || field === 20) {
      assert(typeof value === "bigint", "invalid reference offset");
      offsets[field === 19 ? "lat" : "lon"] = BigInt.asIntN(64, value);
      skipInReference(data, start); // applied exactly once in blockTags
    }
    if (field !== 2) return;
    assert(Buffer.isBuffer(value), "invalid reference PrimitiveGroup");
    counts.groups++;
    let previous = 0;
    scan(value, (kind, message, memberStart) => {
      if (kind > 5) return;
      assert(Buffer.isBuffer(message), "invalid reference group member");
      assert(kind !== 1, "reference parser does not support ordinary Node records");
      assert(!previous || previous === kind, "mixed reference PrimitiveGroup");
      assert(kind !== 2 || !previous, "reference cannot merge repeated DenseNodes messages");
      previous = kind;
      // ChangeSets have no JSONL representation. Skip the whole submessage
      // by its length so its int64 ID cannot consume the next group header.
      if (kind === 5) skipInReference(value, memberStart);
      else counts.entities += checkColumns(kind, message);
    });
  });
  assert.equal(tables, 1, "reference requires exactly one StringTable");
  return {data, offsets, counts};
}

function tagKeys(row) {
  const captured = jsonTagKeys.get(row);
  if (captured) return [...captured];
  // Plain objects are also used by independent controls. Their property order
  // is evidence only if none of the keys is a JavaScript array index.
  const keys = Object.keys(row.tags);
  assert(!keys.some(k => /^(0|[1-9]\d*)$/.test(k) && Number(k) < 4294967295),
    "tag order unavailable for index keys");
  return keys;
}

function compareEntity(actual, reference, wireTags, position) {
  const where = `${reference.type}/${reference.id}`;
  assert.equal(actual.type, reference.type, where);
  const fields = reference.type === "node" ? ["lat", "lon"] : [reference.type === "way" ? "refs" : "members"];
  assert.deepEqual(Object.keys(actual).sort(), ["type", "id", "tags", ...fields].sort(), where);
  assert(Number.isSafeInteger(reference.id), `${where} unsafe reference ID`);
  assert.equal(actual.id, reference.id, where);
  // Object.entries(false), Object.entries(0) and Object.entries([]) are
  // all empty, but none of those JSON values is an empty tag object.
  assert(actual.tags !== null && typeof actual.tags === "object" && !Array.isArray(actual.tags),
    `${where} expected a tag object`);
  const keys = wireTags ? wireTags.map(([key]) => key) : tagKeys(reference);
  assert.deepEqual(tagKeys(actual), keys, `${where} tag order`);
  // Assignment to a plain object loses a literal "__proto__" tag. Recover
  // that batch entry from the independent schema, never from actual output.
  const tags = wireTags && keys.includes("__proto__") ? Object.fromEntries(wireTags) : reference.tags;
  assert.deepEqual(actual.tags, tags, where);
  if (reference.type === "node") {
    for (const axis of ["lat", "lon"]) {
      const value = actual[axis];
      assert(Number.isFinite(value), `${where} invalid ${axis}`);
      // The reference computes degrees in floating point. Compare on the
      // source nanodegree grid, without coercing null/boolean/string to zero.
      assert.equal(value, position?.[axis] ?? Math.round(reference[axis] * 1e9) / 1e9, `${where} ${axis}`);
    }
  } else if (reference.type === "way") {
    assert(reference.refs.every(Number.isSafeInteger), `${where} unsafe way reference`);
    assert.deepEqual(actual.refs, reference.refs, where);
  } else {
    assert.equal(reference.type, "relation", where);
    assert(reference.members.every(m => Number.isSafeInteger(m.id)), `${where} unsafe member reference`);
    assert.deepEqual(actual.members, reference.members.map(m => ({type:m.type, ref:m.id, role:m.role})), where);
  }
}

// The reference BlobParser drops partial frames at EOF. Read one frame at a
// time from the same handle, still using its protobuf schemas for both layers.
async function* referenceBlobs(source, file) {
  let offset = 0;
  async function read(size, part) {
    const buffer = Buffer.allocUnsafe(size);
    let filled = 0;
    while (filled < size) {
      const {bytesRead} = await source.read(buffer, filled, size - filled);
      if (!bytesRead && !filled && part === "prefix") return null;
      assert(bytesRead, `truncated PBF ${part} in frame at byte ${offset}`);
      filled += bytesRead;
    }
    return buffer;
  }
  for (;;) {
    const prefix = await read(4, "prefix");
    if (!prefix) {
      assert(offset, "empty PBF: missing OSMHeader");
      return;
    }
    const size = prefix.readUInt32BE();
    assert(size > 0 && size < 65536, `invalid BlobHeader size at byte ${offset}`);
    const {type, datasize} = file.BlobHeader.decode(await read(size, "BlobHeader"));
    assert(type && (type === "OSMHeader") === (offset === 0),
      `expected exactly one initial OSMHeader (frame at byte ${offset})`);
    assert(Number.isInteger(datasize) && datasize > 0 && datasize <= 32 * 1024 * 1024,
      `invalid Blob size at byte ${offset}`);
    const blob = file.Blob.decode(await read(datasize, "Blob"));
    assert(blob.zlib_data?.length, `reference parser requires zlib at byte ${offset}`);
    yield {type, offset, zlib_data: blob.zlib_data, raw_size: blob.raw_size};
    offset += 4 + size + datasize;
  }
}

async function main() {
  const [directory, input, output] = process.argv.slice(2);
  if (!output) throw new Error("expected PARSER_DIRECTORY INPUT.pbf OUTPUT.jsonl");
  const entry = require.resolve("osm-pbf-parser", {paths: [path.resolve(directory)]});
  const manifest = require(path.join(path.dirname(entry), "package.json"));
  assert.equal(manifest.version, "2.3.0", "pin the independent reference version");
  const {BlobDecompressor, PrimitivesParser} = require(entry);
  const {file, osm} = require(path.join(path.dirname(entry), "lib/parsers.js"));
  const records = jsonLines(output);
  const counts = {node: 0, way: 0, relation: 0};
  // Keep tags for each nonempty batch. Backpressure limits read-ahead.
  const pending = [];
  const capture = new Transform({
    objectMode: true, highWaterMark: 1,
    transform(blob, encoding, done) {
      try {
        assert.equal(blob.data.length, blob.raw_size, `wrong raw_size at byte ${blob.offset}`);
        if (blob.type === "OSMData") {
          const {data, offsets, counts: wireCounts} = checkBlock(blob.data);
          blob.data = data; // both schema passes must see the same projection
          const positions = [];
          const tags = blockTags(osm.PrimitiveBlock.decode(blob.data), offsets, positions, wireCounts);
          if (tags.length) pending.push({tags, positions});
        }
      } catch (error) { return done(error); }
      done(null, blob);
    },
  });
  async function compareBatch(batch) {
    const {tags, positions} = pending.shift() ?? {};
    assert.equal(tags?.length, batch.length, "reference tag batch mismatch");
    for (const [i, reference] of batch.entries()) {
      const next = await records.next();
      assert(!next.done, "MoonOSM output ended early");
      compareEntity(parseRecord(next.value), reference, tags[i], positions[i]);
      counts[reference.type]++;
    }
  }
  const sink = new Writable({
    objectMode: true, highWaterMark: 1,
    write(batch, encoding, done) { compareBatch(batch).then(() => done(), done); },
  });
  const source = await fs.promises.open(input, "r");
  try {
    await pipeline(Readable.from(referenceBlobs(source, file)), new BlobDecompressor(),
      capture, new PrimitivesParser(), sink);
    assert.equal(pending.length, 0, "unmatched reference tag batch");
    assert((await records.next()).done, "MoonOSM output has extra records");
  } finally {
    await source.close();
    await records.return();
  }
  console.log(JSON.stringify({reference:manifest.version, counts, differences:0}));
}

module.exports = {compareEntity, parseRecord, blockTags, checkBlock, jsonLines, referenceBlobs};
if (require.main === module) {
  // Only a fully drained comparison can report success, even if a legacy
  // stream leaves a pending promise with no remaining event-loop handles.
  process.exitCode = 1;
  main().then(() => { process.exitCode = 0; }, error => console.error(error));
}
