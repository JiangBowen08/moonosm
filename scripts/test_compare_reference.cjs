// No map or npm dependencies needed for these comparator controls.
const assert = require("node:assert/strict");
const {compareEntity} = require("./compare_reference.cjs");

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
console.log("Reference controls passed");
