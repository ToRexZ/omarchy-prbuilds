const test = require("node:test");
const assert = require("node:assert");
const M = require("../Model.js");

test("jiraKey extracts the key from real branch shapes", () => {
  assert.equal(M.jiraKey("bugfix/PROJ-120-fix-the-upper-bound"), "PROJ-120");
  assert.equal(M.jiraKey("bugfix/PROJ-124"), "PROJ-124");
  assert.equal(M.jiraKey("feature/PROJ-110-rewrite-startup-error"), "PROJ-110");
  assert.equal(M.jiraKey("chore/PROJ-123-document-single-line-cpp-comments"), "PROJ-123");
  assert.equal(M.jiraKey("bugfix/DEMO-7-a-second-project-key.-and-a-trunca"), "DEMO-7");
});

test("jiraKey degrades cleanly when there is no key", () => {
  // All-lowercase branch: nothing to find, and it must not invent one.
  assert.equal(M.jiraKey("test/flaky-fixes-integration"), "");
  assert.equal(M.jiraKey("dev"), "");
  assert.equal(M.jiraKey(""), "");
  assert.equal(M.jiraKey(null), "");
});

test("jiraKey does not read a year as a project key", () => {
  // The regression this guards: `alpha/2026-rollout` must not yield "2026".
  assert.equal(M.jiraKey("alpha/2026-rollout"), "");
  assert.equal(M.jiraKey("release/2026-01-15"), "");
});

test("worstState ranks failure above running above success", () => {
  const pr = (s) => ({ buildState: s });
  assert.equal(M.worstState([pr("SUCCESSFUL"), pr("FAILED")]), "FAILED");
  assert.equal(M.worstState([pr("SUCCESSFUL"), pr("INPROGRESS")]), "INPROGRESS");
  assert.equal(M.worstState([pr("FAILED"), pr("INPROGRESS")]), "FAILED");
  assert.equal(M.worstState([pr("SUCCESSFUL")]), "SUCCESSFUL");
  assert.equal(M.worstState([]), "");
});

test("STOPPED is neutral: it outranks success but never masks a real failure", () => {
  const pr = (s) => ({ buildState: s });
  // An aborted build is usually a superseded commit, so it must not read as red.
  assert.equal(M.worstState([pr("STOPPED"), pr("FAILED")]), "FAILED");
  assert.equal(M.worstState([pr("STOPPED"), pr("INPROGRESS")]), "INPROGRESS");
  assert.equal(M.worstState([pr("STOPPED"), pr("SUCCESSFUL")]), "STOPPED");
});

test("primaryRunning picks the build that started earliest", () => {
  const prs = [
    { id: 1, buildState: "INPROGRESS", buildStartedAt: "2026-09-08T10:05:00Z" },
    { id: 2, buildState: "INPROGRESS", buildStartedAt: "2026-09-08T10:01:00Z" },
    { id: 3, buildState: "SUCCESSFUL", buildStartedAt: "2026-09-08T09:00:00Z" },
  ];
  // Earliest, so a long build is not hidden behind a quick one started later.
  assert.equal(M.primaryRunning(prs).id, 2);
  assert.equal(M.primaryRunning([{ buildState: "SUCCESSFUL" }]), null);
});

test("pickBuildStatus takes the most recently updated status", () => {
  const chosen = M.pickBuildStatus([
    { state: "FAILED", key: "OLD", updated_on: "2026-09-08T10:00:00Z", url: "u1" },
    { state: "SUCCESSFUL", key: "NEW", updated_on: "2026-09-08T11:00:00Z", url: "u2" },
  ]);
  assert.equal(chosen.state, "SUCCESSFUL");
  assert.equal(chosen.url, "u2");
  assert.equal(M.pickBuildStatus([]), null);
  assert.equal(M.pickBuildStatus(null), null);
});

test("formatElapsed is compact at every magnitude", () => {
  assert.equal(M.formatElapsed(45 * 1000), "45s");
  assert.equal(M.formatElapsed((6 * 60 + 12) * 1000), "6m12s");
  assert.equal(M.formatElapsed((2 * 3600 + 5 * 60) * 1000), "2h05m");
});

test("elapsedMs is zero rather than negative or NaN on bad input", () => {
  assert.equal(M.elapsedMs("", Date.now()), 0);
  assert.equal(M.elapsedMs("not a date", Date.now()), 0);
  const now = Date.parse("2026-09-08T10:00:00Z");
  // A clock skew that puts the start in the future must clamp, not go negative.
  assert.equal(M.elapsedMs("2026-09-08T10:05:00Z", now), 0);
  assert.equal(M.elapsedMs("2026-09-08T09:59:00Z", now), 60000);
});

test("jiraUrl builds a browse link and refuses to build a broken one", () => {
  assert.equal(
    M.jiraUrl("https://example.atlassian.net", "PROJ-130"),
    "https://example.atlassian.net/browse/PROJ-130"
  );
  assert.equal(M.jiraUrl("https://example.atlassian.net/", "PROJ-1"),
    "https://example.atlassian.net/browse/PROJ-1");
  assert.equal(M.jiraUrl("", "PROJ-1"), "");
  assert.equal(M.jiraUrl("https://x", ""), "");
});

test("barFace: an empty-but-healthy widget is dim, a broken one is not", () => {
  // These two must never look alike: hiding a locked keyring behind the same
  // blank face as a quiet day is exactly the bug the empty-state rule guards.
  const empty = M.barFace({ count: 0, fetchState: "ok" });
  assert.equal(empty.dimmed, true);
  assert.equal(empty.tone, "muted");

  for (const st of ["unconfigured", "keyring-unavailable", "error"]) {
    const broken = M.barFace({ count: 0, fetchState: st });
    assert.equal(broken.dimmed, false, `${st} must stay visible`);
    assert.equal(broken.tone, "fail", `${st} must read as a problem`);
  }
});

test("barFace: running takes the label, failure still takes the colour", () => {
  const runOnly = M.barFace({
    count: 2, running: 1, runningKey: "PROJ-130", elapsedText: "6m12s" });
  assert.equal(runOnly.tone, "run");
  assert.equal(runOnly.label, "PROJ-130 6m12s");

  // The live timer is the useful thing to show, but a red build must not be
  // hidden by a running one - so the label is the timer and the colour is red.
  const runAndFail = M.barFace({
    count: 2, running: 1, failed: 1, runningKey: "PROJ-130", elapsedText: "6m12s" });
  assert.equal(runAndFail.tone, "fail");
  assert.equal(runAndFail.label, "PROJ-130 6m12s");
});

test("barFace: multiple failures collapse to key plus overflow count", () => {
  assert.equal(M.barFace({ count: 3, failed: 2, failedKey: "PROJ-130" }).label, "PROJ-130 +1");
  assert.equal(M.barFace({ count: 1, failed: 1, failedKey: "PROJ-130" }).label, "PROJ-130");
});

test("barFace: a single passing PR shows no redundant count", () => {
  assert.equal(M.barFace({ count: 1, passed: 1 }).label, "");
  assert.equal(M.barFace({ count: 3, passed: 3 }).label, "3");
  assert.equal(M.barFace({ count: 3, passed: 3 }).tone, "pass");
});

test("barFace: STOPPED gets its own tone, never the failure tone", () => {
  const f = M.barFace({ count: 2, stopped: 2 });
  assert.equal(f.tone, "stopped");
  assert.notEqual(f.tone, "fail");
});

test("countByState and primaryFailed key off state, not position", () => {
  const prs = [
    { id: 1, buildState: "SUCCESSFUL" },
    { id: 2, buildState: "FAILED" },
    { id: 3, buildState: "FAILED" },
  ];
  assert.equal(M.countByState(prs, "FAILED"), 2);
  assert.equal(M.countByState(prs, "SUCCESSFUL"), 1);
  assert.equal(M.countByState(prs, "INPROGRESS"), 0);
  assert.equal(M.primaryFailed(prs).id, 2);
  assert.equal(M.primaryFailed([{ id: 9, buildState: "SUCCESSFUL" }]), null);
});

test("byId matches across string and number ids", () => {
  const prs = [{ id: 42 }, { id: 43 }];
  assert.equal(M.byId(prs, "42").id, 42);
  assert.equal(M.byId(prs, 43).id, 43);
  assert.equal(M.byId(prs, 999), null);
});
