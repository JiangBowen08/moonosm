// No map or npm dependencies needed for these comparator controls.
const assert = require("node:assert/strict");
const {compareEntity, parseRecord, blockTags, checkBlock, jsonLines, referenceBlobs} = require("./compare_reference.cjs");

const node = {type: "node", id: 1, tags: {}, lat: 0, lon: 0};
const way = {type: "way", id: 2, tags: {name: "road"}, refs: [1, 4]};
const relation = {type: "relation", id: 3, tags: {}, members: [{type: "way", id: 2, role: ""}]};
const output = {...relation, members: [{type: "way", ref: 2, role: ""}]};
compareEntity(node, node);
compareEntity(way, way);
compareEntity(output, relation);
for (const tags of [null, false, true, 0, "", [], undefined]) {
  assert.throws(() => compareEntity({...node, tags}, node), /expected a tag object/);
}
for (const axis of ["lat", "lon"]) {
  for (const value of [null, false, "0", 1e-9, NaN, Infinity]) {
    assert.throws(() => compareEntity({...node, [axis]: value}, node), assert.AssertionError);
  }
}
const large = Number.MAX_SAFE_INTEGER + 1;
const unsafe = {...node, id: large};
assert.throws(() => compareEntity(unsafe, unsafe), /unsafe reference ID/);
assert.throws(() => compareEntity(way, {...way, refs: [large]}), /unsafe way reference/);
assert.throws(() => compareEntity(output, {...relation, members: [{id: large}]}), /unsafe member reference/);
assert.throws(() => compareEntity({...way, refs: [4, 1]}, way), assert.AssertionError);
assert.throws(() => compareEntity({...output, members: []}, relation), assert.AssertionError);
const special = {tags: {'a"}': 'a { "id": 1', "\\": "}"}, members: [{ref: 1}, {ref: 2}]};
assert.deepEqual(parseRecord(JSON.stringify(special)), special);
for (const bad of ['{"id":0,"id":1}', String.raw`{"tags":{"a":0,"\u0061" :1}}`,
                   '{"members":[{"ref":0,"ref":1}]}', String.raw`{"a\"":1,"a\"":2}`]) {
  assert.throws(() => parseRecord(bad), /duplicate JSON key/);
}
for (const bad of ['{"id":1.00000000000000001}', '{"refs":[1.0]}', '{"id":9007199254740993}']) {
  assert.throws(() => parseRecord(bad), /expected safe integer/);
}
assert.deepEqual(parseRecord('{"lat":-1.0e-9,"lon":0.0000000000}'), {lat:-1e-9, lon:0});
assert.throws(() => parseRecord('{"lat":1.00000000000000001}'), /off the nanodegree grid/);
assert.throws(() => compareEntity({...node, extra: 1}, node), assert.AssertionError);

// JS enumerates array-index keys numerically, regardless of PBF/JSON order.
const ordered = String.raw`{"type":"node","id":1,"lat":0,"lon":0,"t\u0061gs":{"\u0032":"b","1":"a","name":"�","01":"x"}}`;
const swapped = ordered.replace(String.raw`"\u0032":"b","1":"a"`, '"1":"a","2":"b"');
const numeric = {...node, tags: {"2":"b", "1":"a", name:"�", "01":"x"}};
const keys = ["2", "1", "name", "01"];
const pairs = keys.map(k => [k, numeric.tags[k]]);
compareEntity(parseRecord(ordered), numeric, pairs);
assert.throws(() => compareEntity(parseRecord(ordered), numeric), /tag order unavailable/);
assert.throws(() => compareEntity(numeric, numeric, pairs), /tag order unavailable/);
assert.throws(() => compareEntity(parseRecord(swapped), parseRecord(ordered)), /tag order/);
assert.throws(() => compareEntity(parseRecord(swapped), numeric, pairs), /tag order/);
assert.throws(() => compareEntity(parseRecord(ordered), numeric, [pairs[2], pairs[0], pairs[1], pairs[3]]), /tag order/);
assert.throws(() => compareEntity(parseRecord(ordered.replace('"b"', '"a"')), numeric, pairs), assert.AssertionError);

const block = {
  stringtable: {s: ["", ...keys, "v", "4294967294", "4294967295"].map(s => Buffer.from(s))},
  primitivegroup: [
    {dense: {id: [1, 1], lat: [0, 0], lon: [0, 0], keys_vals: [1, 5, 2, 5, 3, 5, 4, 5, 0, 0]}, ways: [], relations: []},
    {dense: {id: [1], lat: [0], lon: [0], keys_vals: []}, ways: [], relations: []},
    {ways: [{keys: [6, 1, 7], vals: [5, 5, 5]}], relations: []},
    {ways: [], relations: [{keys: [3, 2, 1], vals: [5, 5, 5], roles_sid: [], types: [], memids: []}]},
  ],
};
assert.deepEqual(blockTags(block),
  [keys, [], [], ["4294967294", "2", "4294967295"], ["name", "1", "2"]].map(order => order.map(k => [k, "v"])));
const specialKey = {...block, stringtable: {s: ["", "__proto__", "v"].map(s => Buffer.from(s))},
  primitivegroup: [{ways: [{keys: [1], vals: [2]}], relations: []}]};
const [specialPairs] = blockTags(specialKey);
const plainWay = {...way, tags: {}};
compareEntity({...way, tags: {["__proto__"]: "v"}}, plainWay, specialPairs);
assert.throws(() => compareEntity(plainWay, plainWay, specialPairs), /tag order/);
assert.throws(() => compareEntity({...way, tags: {["__proto__"]: "wrong"}}, plainWay, specialPairs));
assert.throws(() => blockTags({...block, stringtable: {s: [Buffer.alloc(0), Buffer.from([0xff])]}}), /utf-8/i);
for (const bad of [
  {dense: {id: [1], lat: [], lon: [1]}},
  {ways: [{keys: [], vals: [1]}]},
  {relations: [{keys: [], vals: [], memids: [1], roles_sid: [], types: [0]}]},
]) {
  assert.throws(() => blockTags({...block, primitivegroup: [{ways: [], relations: [], ...bad}]}), /columns/);
}
// Minimal wire controls, independent of the optional external parser.
const field = (id, bytes) => [(id << 3) | 2, bytes.length, ...bytes];
const wire = (...groups) => Buffer.from([10, 2, 10, 0, ...groups.flatMap(g => field(2, g))]);
const packedWay = field(3, [8, 7, ...field(8, [2, 2])]);
checkBlock(wire(field(2, []), packedWay));
assert.throws(() => checkBlock(Buffer.concat([wire(), wire()])), /StringTable/);
assert.throws(() => checkBlock(wire([...field(2, []), ...field(2, [])])), /repeated DenseNodes/);
assert.throws(() => checkBlock(wire(field(3, [8, 7, 64, 2, 64, 2]))), /packed/);
for (const [kind, column] of [[2, 1], [2, 8], [3, 8], [4, 9], [4, 10]]) {
  assert.throws(() => checkBlock(wire(field(kind, [column << 3, 0]))), /packed/);
  // 2^53 + 1 changes even its sign bit if rounded before ZigZag decoding.
  const unsafe = field(column, [129, 128, 128, 128, 128, 128, 128, 16]);
  assert.throws(() => checkBlock(wire(field(kind, unsafe))), /inexact/);
}
const negativeOne = Buffer.from([0x98, 1, ...Array(9).fill(255), 1]);
const {offsets} = checkBlock(Buffer.concat([wire(), negativeOne]));
assert.deepEqual(offsets, {lat: -1n, lon: 0n});
// Unpacked DenseInfo.version=5 used to consume the following keys_vals.
// Also exercise Info in Way/Relation and ensure only metadata tags change.
for (const kind of [2, 3, 4]) {
  const meta = field(kind === 2 ? 5 : 4, [8, 5]);
  const columns = kind === 2 ? field(10, [1, 2, 0]) : [8, 1, ...field(8, [2])];
  const input = wire(field(kind, [...meta, ...columns]));
  const original = Buffer.from(input);
  const {data} = checkBlock(input);
  assert.deepEqual(input, original);
  assert.deepEqual(data, wire(field(kind, [...field(15, [8, 5]), ...columns])));
}
// A ChangeSet can sit between two entity groups. Its nine-byte positive ID
// used to swallow the next group even with no offsets or Info anywhere.
const maxId = [8, ...Array(8).fill(255), 127];
const changes = wire(packedWay, [...field(5, [8, 1]), ...field(5, maxId)], packedWay);
const originalChanges = Buffer.from(changes);
const projected = checkBlock(changes);
assert.deepEqual(changes, originalChanges);
assert.deepEqual(projected.data, wire(packedWay, [...field(15, [8, 1]), ...field(15, maxId)], packedWay));
assert.deepEqual(projected.counts, {groups: 3, entities: 2});
assert.throws(() => checkBlock(wire([...field(5, maxId), ...packedWay])), /mixed/);
const denseIds = field(2, [...field(1, [2, 0x80, 1]), ...field(1, [4])]);
const shape = checkBlock(wire(denseIds, field(5, maxId), packedWay, field(4, [8, 2]))).counts;
assert.deepEqual(shape, {groups: 4, entities: 5});
assert.equal(blockTags(block, undefined, [], shape).length, 5);
for (const [key, reason] of [["groups", /group count/], ["entities", /entity count/]]) {
  assert.throws(() => blockTags(block, undefined, [], {...shape, [key]: shape[key] + 1}), reason);
}
assert.deepEqual(checkBlock(Buffer.from([...wire(), 0x90, 1, 10])).data,
  Buffer.from([...wire(), 0xf8, 1, 10]));
// Int64.MAX uses nine bytes, followed immediately by a group in one order.
// The reference used to round it to 2^63, consuming the next group's tag.
for (const tag of [0x98, 0xa0]) {
  const offset = Buffer.from([tag, 1, ...Array(8).fill(255), 127]);
  const skipped = Buffer.from([0xf8, ...offset.subarray(1)]);
  const group = Buffer.from(field(2, packedWay));
  for (const before of [true, false]) {
    const pack = x => Buffer.concat([wire(), ...(before ? [x, group] : [group, x])]);
    const {data, offsets} = checkBlock(pack(offset));
    assert.deepEqual(data, pack(skipped));
    assert.equal(offsets[tag === 0x98 ? "lat" : "lon"], (1n << 63n) - 1n);
  }
}
assert.throws(() => checkBlock(Buffer.from([10, 2, 8, 0])), /reference string/);
assert.throws(() => checkBlock(Buffer.from([...wire(), 0x8a, 1, 0])), /granularity/);
assert.throws(() => checkBlock(Buffer.from([...wire(), 0x9a, 1, 0])), /offset/);
assert.throws(() => checkBlock(wire([16, 0])), /group member/);
for (const [lat, offset, expected] of [[1, -1n, 99e-9], [-50000000000000, 5000000000000003n, 3e-9]]) {
  const dense = {id: [1], lat: [lat], lon: [0], keys_vals: []};
  const positions = [];
  blockTags({...block, granularity: 100, primitivegroup: [{dense, ways: [], relations: []}]},
    {lat: offset, lon: 0n}, positions);
  compareEntity({...node, lat: expected}, node, [], positions[0]);
  assert.throws(() => compareEntity({...node, lat: 4e-9}, node, [], positions[0]), /lat/);
}

const plain = {nodes: [{id: 12}], ways: [], relations: []};
for (const groups of [[plain], [plain, ...block.primitivegroup], [...block.primitivegroup, plain]]) {
  assert.throws(() => blockTags({...block, primitivegroup: groups}), /ordinary Node/);
}

// Stand-ins for the two schema decoders, with one-byte reads to force short
// reads inside every field. A header-only file is valid, an empty file isn't.
async function checkFrames() {
  const file = {
    BlobHeader: {decode: ([kind, datasize]) => ({type: kind ? "OSMData" : "OSMHeader", datasize})},
    Blob: {decode: bytes => ({zlib_data: bytes})},
  };
  async function scan(bytes) {
    let cursor = 0;
    const source = {read(buffer, pos) {
      if (cursor === bytes.length) return {bytesRead: 0};
      buffer[pos] = bytes[cursor++];
      return {bytesRead: 1};
    }};
    const frames = [];
    for await (const blob of referenceBlobs(source, file)) frames.push([blob.type, blob.offset]);
    return frames;
  }
  const header = [0, 0, 0, 2, 0, 2, 10, 20];
  const data = [0, 0, 0, 2, 1, 3, 30, 40, 50];
  const all = [...header, ...data, ...data];
  assert.deepEqual(await scan(header), [["OSMHeader", 0]]);
  assert.deepEqual(await scan(all), [["OSMHeader", 0], ["OSMData", 8], ["OSMData", 17]]);
  for (let n = 1; n < all.length; n++) {
    if (n !== 8 && n !== 17) await assert.rejects(scan(all.slice(0, n)), /truncated PBF/);
  }
  await assert.rejects(scan([]), /empty PBF/);
  await assert.rejects(scan(data), /OSMHeader/);
  await assert.rejects(scan([...all, ...header]), /OSMHeader/);
  await assert.rejects(scan([0, 0, 0, 0]), /BlobHeader size/);
  await assert.rejects(scan([0, 1, 0, 0]), /BlobHeader size/);
  await assert.rejects(scan([0, 0, 0, 2, 0, 0]), /Blob size/);
}

async function read(chunks) {
  const lines = [];
  for await (const line of jsonLines(chunks)) lines.push(parseRecord(line));
  return lines;
}

async function checkEncoding() {
  // Split every multi-byte character and the CRLF, and omit the final LF.
  const valid = Buffer.from(ordered + '\r\n{"tags":{"name":"地图🌍"}}');
  assert.deepEqual(await read(Array.from(valid, byte => Buffer.from([byte]))),
    [numeric, {tags: {name: "地图🌍"}}]);
  const [before, after] = ordered.split("�");
  for (const bad of [[0xff], [0xc0, 0xaf], [0xed, 0xa0, 0x80]]) {
    await assert.rejects(read([Buffer.from(before), Buffer.from(bad), Buffer.from(after)]), /utf-8/i);
  }
  await assert.rejects(read([Buffer.from(ordered + "\n"), Buffer.from([0xe2, 0x82])]), /utf-8/i);
  await assert.rejects(read([Buffer.from(ordered + "\n\n")]), SyntaxError);
}

Promise.all([checkEncoding(), checkFrames()]).then(() => console.log("Reference controls passed"), error => {
  console.error(error);
  process.exitCode = 1;
});
