// External oracle only; install osm-pbf-parser@2.3.0 in a separate directory.
// Usage: node compare_reference.cjs PARSER_DIRECTORY INPUT.pbf OUTPUT.jsonl
const fs = require("node:fs");
const path = require("node:path");
const readline = require("node:readline");
const assert = require("node:assert/strict");

// JSON.parse validates syntax, but silently keeps the last duplicate key.
// Scan complete string tokens so braces/quotes inside tag values are inert.
function parseRecord(line) {
  const row = JSON.parse(line);
  const objects = [];
  const tokens = /"(?:\\.|[^"\\])*"(\s*:)?|[{}]|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g;
  let token, key;
  while ((token = tokens.exec(line)) !== null) {
    const text = token[0];
    if (text === "{") objects.push(new Set());
    else if (text === "}") objects.pop();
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

function compareEntity(actual, reference) {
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
      const actual = parseRecord(next.value);
      compareEntity(actual, reference);
      counts[reference.type]++;
    }
  }
  assert((await records.next()).done, "MoonOSM output has extra records");
  console.log(JSON.stringify({reference:manifest.version, counts, differences:0}));
}

module.exports = {compareEntity, parseRecord};
if (require.main === module) {
  main().catch(error => { console.error(error); process.exitCode = 1; });
}
