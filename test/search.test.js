const test = require("node:test");
const assert = require("node:assert");
const M = require("../Model.js");

const pr = (id, branch, destBranch, buildState) =>
  ({ id, branch, destBranch, buildState, title: "", updatedAt: "", buildUpdatedAt: "" });

const steering = pr(1452, "feature/CSW-4549-steering-rate", "dev", "FAILED");
const corridor = pr(1388, "feature/CSW-4513-corridor", "dev", "SUCCESSFUL");
const keyless = pr(77, "fix-readme", "dev", "SUCCESSFUL");

test("an empty or blank query matches everything", () => {
  assert.equal(M.matchesQuery(steering, ""), true);
  assert.equal(M.matchesQuery(steering, "   "), true);
  assert.equal(M.matchesQuery(keyless, null), true);
});

test("a bare number matches the PR number or the ticket number, by prefix", () => {
  assert.equal(M.matchesQuery(steering, "1452"), true);   // PR number
  assert.equal(M.matchesQuery(steering, "14"), true);
  assert.equal(M.matchesQuery(steering, "4549"), true);   // ticket number
  assert.equal(M.matchesQuery(steering, "45"), true);
  assert.equal(M.matchesQuery(corridor, "4549"), false);
  // Prefix, not substring: typing "54" must not drag in CSW-4549.
  assert.equal(M.matchesQuery(steering, "54"), false);
});

test("# or PR- limits the search to the PR number", () => {
  assert.equal(M.matchesQuery(steering, "#1452"), true);
  assert.equal(M.matchesQuery(steering, "#14"), true);
  assert.equal(M.matchesQuery(steering, "#4549"), false);  // that is the ticket
  assert.equal(M.matchesQuery(steering, "PR-1452"), true);
  assert.equal(M.matchesQuery(steering, "pr1452"), true);
  // A lone "#" is a search being typed, not a miss.
  assert.equal(M.matchesQuery(keyless, "#"), true);
});

test("a ticket key matches case-insensitively, by prefix", () => {
  assert.equal(M.matchesQuery(steering, "CSW-4549"), true);
  assert.equal(M.matchesQuery(steering, "csw-4549"), true);
  assert.equal(M.matchesQuery(steering, "csw-45"), true);
  assert.equal(M.matchesQuery(steering, "csw"), true);
  assert.equal(M.matchesQuery(steering, "CLOUD"), false);
  assert.equal(M.matchesQuery(keyless, "csw"), false);
});

test("a PR without a ticket is still found by its number", () => {
  assert.equal(M.matchesQuery(keyless, "77"), true);
  assert.equal(M.matchesQuery(keyless, "#77"), true);
  assert.equal(M.matchesQuery(keyless, "78"), false);
});

test("filterRows keeps matching PRs under their group, recounted and flattened", () => {
  const rows = M.buildRows([
    pr(102, "bugfix/PROJ-122-x", "dev", "FAILED"),
    pr(103, "bugfix/PROJ-121-y", "bugfix/PROJ-122-x", "FAILED"),   // stacked on 102
    pr(200, "feature/PROJ-300-z", "main", "SUCCESSFUL"),
  ], "target");

  const hit = M.filterRows(rows, "#103");
  assert.deepEqual(hit.map((r) => r.type), ["group", "pr"]);
  assert.equal(hit[0].label, "dev");
  assert.equal(hit[0].count, 1);
  // The parent is filtered out, so a connector would point at nothing.
  assert.equal(hit[1].depth, 0);
  assert.equal(hit[1].last, true);
  // The expansion still says what it is stacked on.
  assert.equal(hit[1].parentKey, "PROJ-122");
});

test("filterRows drops groups with no match and leaves the input untouched", () => {
  const rows = M.buildRows([
    pr(102, "bugfix/PROJ-122-x", "dev", "FAILED"),
    pr(200, "feature/PROJ-300-z", "main", "SUCCESSFUL"),
  ], "target");
  const before = JSON.stringify(rows);

  const hit = M.filterRows(rows, "300");
  assert.deepEqual(hit.filter((r) => r.type === "group").map((r) => r.label), ["main"]);
  assert.equal(JSON.stringify(rows), before);

  assert.deepEqual(M.filterRows(rows, "999"), []);
  assert.equal(M.filterRows(rows, ""), rows);
});

test("filterRows works on the ungrouped layout", () => {
  const rows = M.buildRows([
    pr(1, "a/PROJ-1", "dev", "SUCCESSFUL"),
    pr(2, "b/PROJ-2", "dev", "FAILED"),
  ], "none");
  const hit = M.filterRows(rows, "proj-1");
  assert.equal(hit.length, 1);
  assert.equal(hit[0].pr.id, 1);
  assert.equal(hit[0].last, true);
});
