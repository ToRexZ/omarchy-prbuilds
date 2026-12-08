const test = require("node:test");
const assert = require("node:assert");
const M = require("../Model.js");

const pr = (id, branch, destBranch, buildState) =>
  ({ id, branch, destBranch, buildState, title: "", updatedAt: "", buildUpdatedAt: "" });

test("prIds lists the pull requests in display order, skipping group headings", () => {
  const rows = M.buildRows([
    pr(102, "bugfix/PROJ-122-x", "dev", "FAILED"),
    pr(103, "bugfix/PROJ-121-y", "bugfix/PROJ-122-x", "FAILED"),   // stacked on 102
    pr(200, "feature/PROJ-300-z", "main", "SUCCESSFUL"),
  ], "target");
  assert.deepEqual(M.prIds(rows), [102, 103, 200]);
  assert.deepEqual(M.prIds([]), []);
  assert.deepEqual(M.prIds(null), []);
});

test("stepCursor moves one row and stops at the ends instead of wrapping", () => {
  const ids = [10, 20, 30];
  assert.equal(M.stepCursor(ids, 10, 1), 20);
  assert.equal(M.stepCursor(ids, 20, -1), 10);
  assert.equal(M.stepCursor(ids, 30, 1), 30);
  assert.equal(M.stepCursor(ids, 10, -1), 10);
});

test("stepCursor with no cursor, or one whose PR has gone, lands on the first row", () => {
  const ids = [10, 20, 30];
  assert.equal(M.stepCursor(ids, -1, 1), 10);
  assert.equal(M.stepCursor(ids, -1, -1), 10);
  assert.equal(M.stepCursor(ids, 99, 1), 10);
});

test("stepCursor on an empty list has nowhere to go", () => {
  assert.equal(M.stepCursor([], -1, 1), -1);
  assert.equal(M.stepCursor([], 10, -1), -1);
});
