// External oracle only; install osm-pbf-parser@2.3.0 in a separate directory.
// Usage: node compare_reference.cjs PARSER_DIRECTORY INPUT.pbf OUTPUT.jsonl
const fs = require("node:fs");
const path = require("node:path");
const readline = require("node:readline");
const assert = require("node:assert/strict");

function compareEntity(actual, reference) {
  const where = `${reference.type}/${reference.id}`;
  assert.equal(actual.type, reference.type, where);
  assert(Number.isSafeInteger(reference.id), `${where} unsafe reference ID`);
  assert.equal(actual.id, reference.id, where);
  // Object.entries(false), Object.entries(0) and Object.entries([]) are
  // all empty, but none of those JSON values is an empty tag object.
  assert(actual.tags !== null && typeof actual.tags === "object" && !Array.isArray(actual.tags),
    `${where} expected a tag object`);
  assert.deepEqual(Object.entries(actual.tags), Object.entries(reference.tags), where);
  if (reference.type === "node") {
    for (const axis of ["lat", "lon"]) {
      const value = actual[axis];
      assert(Number.isFinite(value), `${where} invalid ${axis}`);
      // The reference computes degrees in floating point. Compare on the
      // source nanodegree grid, without coercing null/boolean/string to zero.
      assert.equal(value, Math.round(reference[axis] * 1e9) / 1e9, `${where} ${axis}`);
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

async function main() {
  const [directory, input, output] = process.argv.slice(2);
  if (!output) throw new Error("expected PARSER_DIRECTORY INPUT.pbf OUTPUT.jsonl");
  const entry = require.resolve("osm-pbf-parser", {paths: [path.resolve(directory)]});
  const manifest = require(path.join(path.dirname(entry), "package.json"));
  assert.equal(manifest.version, "2.3.0", "pin the independent reference version");
  const parser = require(entry)();
  const batches = new (require("node:stream").PassThrough)({objectMode: true});
  parser.on("error", error => batches.destroy(error));
  parser.pipe(batches);
  const source = fs.createReadStream(input);
  source.on("error", error => parser.destroy(error));
  source.pipe(parser);
  const lines = readline.createInterface({input: fs.createReadStream(output), crlfDelay: Infinity});
  const records = lines[Symbol.asyncIterator]();
  const counts = {node: 0, way: 0, relation: 0};
  for await (const batch of batches) {
    for (const reference of batch) {
      const next = await records.next();
      assert(!next.done, "MoonOSM output ended early");
      const actual = JSON.parse(next.value);
      compareEntity(actual, reference);
      counts[reference.type]++;
    }
  }
  assert((await records.next()).done, "MoonOSM output has extra records");
  console.log(JSON.stringify({reference:manifest.version, counts, differences:0}));
}

module.exports = {compareEntity};
if (require.main === module) {
  main().catch(error => { console.error(error); process.exitCode = 1; });
}
