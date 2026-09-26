const test = require("node:test");
const assert = require("node:assert");
const M = require("../Model.js");

// Shapes taken from real pull requests.
const pr = (id, branch, destBranch, buildState, extra) =>
  Object.assign({ id, branch, destBranch, buildState, title: "", updatedAt: "", buildUpdatedAt: "" },
    extra || {});

test("stripTitle removes the conventional-commit prefix and the repeated key", () => {
  assert.equal(
    M.stripTitle("fix(report-service, image-worker): PROJ-111 Apply the retry budget", "PROJ-111"),
    "Apply the retry budget");
  assert.equal(M.stripTitle("chore(repo): PROJ-123 Keep .cpp comments to a single line", "PROJ-123"),
    "Keep .cpp comments to a single line");
  assert.equal(M.stripTitle("feat: PROJ-1 Do the thing", "PROJ-1"), "Do the thing");
});

test("stripTitle handles the Branch/KEY title style", () => {
  assert.equal(M.stripTitle("Bugfix/PROJ-122 the retry loop never exits", "PROJ-122"),
    "the retry loop never exits");
  assert.equal(M.stripTitle("Feature/PROJ-112 split the handlers up", "PROJ-112"),
    "split the handlers up");
});

test("stripTitle leaves an ordinary title alone and never strips to nothing", () => {
  assert.equal(M.stripTitle("Just a plain title", "PROJ-1"), "Just a plain title");
  // A title that is nothing BUT the prefix and key must not become "".
  assert.equal(M.stripTitle("fix: PROJ-111", "PROJ-111"), "fix: PROJ-111");
  assert.equal(M.stripTitle("", "PROJ-1"), "");
  assert.equal(M.stripTitle(null, null), "");
});

test("withParents links a PR to the PR whose branch it targets", () => {
  const list = M.withParents([
    pr(102, "bugfix/PROJ-122-x", "dev", "FAILED"),
    pr(103, "bugfix/PROJ-121-y", "bugfix/PROJ-122-x", "FAILED"),
    pr(105, "bugfix/PROJ-111-z", "dev", "FAILED"),
  ]);
  assert.equal(list.find((p) => p.id === 103).parentId, 102);
  assert.equal(list.find((p) => p.id === 102).parentId, null);
  assert.equal(list.find((p) => p.id === 105).parentId, null);
});

test("groupLabelFor keeps mainlines and alpha, and names an orphan by its key", () => {
  assert.equal(M.groupLabelFor("dev"), "dev");
  assert.equal(M.groupLabelFor("main"), "main");
  assert.equal(M.groupLabelFor("alpha/2026-rollout"), "alpha/2026-rollout");
  // Stacked on a branch with no open PR: name the parent issue so the
  // dependency stays visible rather than silently reparenting it.
  assert.equal(
    M.groupLabelFor("feature/PROJ-114-add-a-warmup-routine"),
    "PROJ-114 · no open PR");
  assert.equal(M.groupLabelFor(""), "other");
});

test("buildRows groups by target, mainline first, and nests the stack", () => {
  const rows = M.buildRows([
    pr(104, "bugfix/PROJ-120-a-alpha-rollout", "alpha/2026-rollout", "FAILED"),
    pr(102, "bugfix/PROJ-122-x", "dev", "FAILED"),
    pr(103, "bugfix/PROJ-121-y", "bugfix/PROJ-122-x", "FAILED"),
    pr(101, "feature/PROJ-115-p", "dev", "SUCCESSFUL"),
  ], "target");

  const groups = rows.filter((r) => r.type === "group").map((r) => r.label);
  assert.deepEqual(groups, ["dev", "alpha/2026-rollout"]);   // dev outranks alpha

  const devIdx = rows.findIndex((r) => r.type === "group" && r.label === "dev");
  // The child follows its parent immediately and is indented.
  assert.equal(rows[devIdx + 1].pr.id, 102);
  assert.equal(rows[devIdx + 1].depth, 0);
  assert.equal(rows[devIdx + 2].pr.id, 103);
  assert.equal(rows[devIdx + 2].depth, 1);
  // The passing PR sorts below the failing one.
  assert.equal(rows[devIdx + 3].pr.id, 101);
});

test("a group's count includes its nested children", () => {
  const rows = M.buildRows([
    pr(102, "b/PROJ-122", "dev", "FAILED"),
    pr(103, "b/PROJ-121", "b/PROJ-122", "FAILED"),
  ], "target");
  const dev = rows.find((r) => r.type === "group" && r.label === "dev");
  assert.equal(dev.count, 2);
});

test("the last sibling is flagged, so the connector can close the branch", () => {
  const rows = M.buildRows([
    pr(1, "a", "dev", "FAILED"),
    pr(2, "b", "dev", "FAILED"),
  ], "target");
  const prs = rows.filter((r) => r.type === "pr");
  assert.equal(prs[0].last, false);
  assert.equal(prs[prs.length - 1].last, true);
});

test("grouping by state does not nest, since parent and child fall in different groups", () => {
  const rows = M.buildRows([
    pr(102, "b/PROJ-122", "dev", "SUCCESSFUL"),
    pr(103, "b/PROJ-121", "b/PROJ-122", "FAILED"),
  ], "state");
  const groups = rows.filter((r) => r.type === "group").map((r) => r.label);
  assert.deepEqual(groups, ["failed", "passed"]);   // failed first
  for (const r of rows.filter((x) => x.type === "pr")) assert.equal(r.depth, 0);
});

test("groupBy none is a flat list ordered by state", () => {
  const rows = M.buildRows([
    pr(1, "a", "dev", "SUCCESSFUL"),
    pr(2, "b", "dev", "FAILED"),
    pr(3, "c", "dev", "INPROGRESS"),
  ], "none");
  assert.equal(rows.filter((r) => r.type === "group").length, 0);
  assert.deepEqual(rows.map((r) => r.pr.buildState), ["FAILED", "INPROGRESS", "SUCCESSFUL"]);
});

test("a destination cycle terminates instead of hanging", () => {
  // Two PRs targeting each other's branch should not recurse for ever.
  const rows = M.buildRows([
    pr(1, "a", "b", "FAILED"),
    pr(2, "b", "a", "FAILED"),
  ], "target");
  assert.ok(rows.filter((r) => r.type === "pr").length <= 2);
});

test("empty input yields no rows", () => {
  assert.deepEqual(M.buildRows([], "target"), []);
  assert.deepEqual(M.buildRows(null, "target"), []);
});
