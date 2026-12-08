const test = require("node:test");
const assert = require("node:assert");
const M = require("../Model.js");

const full = {
  id: 1452, branch: "feature/CSW-4549-steering", buildState: "FAILED",
  url: "https://bitbucket.org/ws/repo/pull-requests/1452",
  buildUrl: "https://jenkins.example/job/repo/PR-1452/3/",
};
const site = "https://example.atlassian.net";

test("rowActions lists the buttons in on-screen order", () => {
  assert.deepEqual(M.rowActions(full, { jiraSite: site, rebuildAllowed: true, vpnOffered: true }),
    ["bitbucket", "jenkins", "jira", "rebuild", "vpn"]);
});

test("rowActions leaves out what the row cannot offer", () => {
  // No Jira site configured: no Jira button even with a key.
  assert.deepEqual(M.rowActions(full, { rebuildAllowed: true }), ["bitbucket", "jenkins", "rebuild"]);
  // No key in the branch: no Jira button even with a site.
  assert.deepEqual(M.rowActions(Object.assign({}, full, { branch: "fix-readme" }), { jiraSite: site }),
    ["bitbucket", "jenkins"]);
  // No build yet: nothing to open in Jenkins or to rebuild.
  assert.deepEqual(M.rowActions(Object.assign({}, full, { buildUrl: "" }), { jiraSite: site, rebuildAllowed: true }),
    ["bitbucket", "jira"]);
  assert.deepEqual(M.rowActions(null, {}), []);
});

test("rowActions offers rebuild only for a failed or stopped build, and only when allowed", () => {
  const passed = Object.assign({}, full, { buildState: "SUCCESSFUL" });
  const stopped = Object.assign({}, full, { buildState: "STOPPED" });
  assert.equal(M.rowActions(passed, { rebuildAllowed: true }).indexOf("rebuild"), -1);
  assert.notEqual(M.rowActions(stopped, { rebuildAllowed: true }).indexOf("rebuild"), -1);
  assert.equal(M.rowActions(full, { rebuildAllowed: false }).indexOf("rebuild"), -1);
});

test("actionForKey uses the letters of the desktop's own app bindings", () => {
  // SUPER+SHIFT+G opens Bitbucket and SUPER+SHIFT+T opens Jira on this desktop
  // (hypr bindings.d/capra.lua); the panel takes the same letter, bare.
  assert.equal(M.actionForKey("g"), "bitbucket");
  assert.equal(M.actionForKey("t"), "jira");
  // Jenkins has no desktop binding, so it keeps b(uild).
  assert.equal(M.actionForKey("b"), "jenkins");
  // Navigation and refresh keys must never open anything, and neither may the
  // old Bitbucket letter or a shifted one.
  for (const k of ["j", "k", "h", "l", "r", "x", "p", "G", "T", "B", ""]) assert.equal(M.actionForKey(k), "");
});

test("stepAction moves through the buttons, with -1 meaning none picked", () => {
  assert.equal(M.stepAction(3, -1, 1), 0);
  assert.equal(M.stepAction(3, 0, 1), 1);
  assert.equal(M.stepAction(3, 2, 1), 2);    // stops at the last
  assert.equal(M.stepAction(3, 1, -1), 0);
  assert.equal(M.stepAction(3, 0, -1), -1);  // back to none
  assert.equal(M.stepAction(3, -1, -1), -1);
  assert.equal(M.stepAction(0, -1, 1), -1);  // nothing to pick
  assert.equal(M.stepAction(2, 5, -1), 1);   // stale index from a row that lost a button
});
