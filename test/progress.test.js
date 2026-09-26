const test = require("node:test");
const assert = require("node:assert");
const P = require("../Progress.js");
const D = require("../Distill.js");

// Progress.parse takes the sanitiser as an argument; see the header of
// Progress.js for why it is injected rather than imported.
const parse = (log) => P.parse(log, D.clean);

// Built at runtime so this file contains no literal control characters.
const ESC = String.fromCharCode(27);
const CR = String.fromCharCode(13);

// One buildx block as a large monorepo actually emits it: the `[+] Building`
// header, one line per service, then the pipeline's own Progress bar. Trimmed
// to five services so the fixtures stay readable; the shape is what matters.
function block(states, doneCount, total, secs) {
  const lines = ["[+] Building " + doneCount + "/" + total];
  let n = 0;
  for (const [name, state] of states) {
    const glyph = state === "Done" ? "✔" : "⠹";
    const status = state === "Done" ? "Done" : "Building";
    // Vary the durations so the per-container timers are actually asserted
    // rather than all coincidentally equal.
    const s = secs !== undefined ? secs : 12.7 + n * 10;
    n++;
    lines.push(glyph + " " + name.padEnd(30) + " " + status.padEnd(16) + " " + s.toFixed(1) + "s");
  }
  const pct = Math.round((doneCount / total) * 100);
  lines.push(
    "Progress: [" + "#".repeat(pct) + "-".repeat(100 - pct) + "] " +
    pct + "% (" + doneCount + "/" + total + " completed)");
  return lines.join("\n");
}

const SERVICES = [
  "api-gateway", "auth-service", "image-worker", "report-service", "web-frontend"
];

function states(doneNames) {
  return SERVICES.map((n) => [n, doneNames.includes(n) ? "Done" : "Building"]);
}

test("nothing finished yet still reports the total", () => {
  const r = parse(block(states([]), 0, 42));
  assert.equal(r.hasBlock, true);
  assert.equal(r.done, 0);
  assert.equal(r.total, 42);
  assert.equal(r.percent, 0);
});

test("a finished container is counted and percent is derived, not trusted", () => {
  const r = parse(block(states(["web-frontend"]), 1, 42));
  assert.equal(r.done, 1);
  assert.equal(r.total, 42);
  // 1/42 = 2.38%, and the pipeline prints "2%". Derived, so the two agree.
  assert.equal(r.percent, 2);
});

test("the LAST block wins, so a long tail reports current state", () => {
  const log = [
    block(states([]), 0, 42),
    block(states(["web-frontend"]), 1, 42),
    block(states(["web-frontend", "image-worker"]), 2, 42)
  ].join("\n");
  const r = parse(log);
  assert.equal(r.done, 2);
});

test("a half-written trailing block is ignored in favour of the last complete one", () => {
  // This is the core claim: the log is being appended to while we read it, so
  // anchoring on the last service line rather than the last Progress line
  // would report a block that is still being drawn.
  const log = block(states(["web-frontend"]), 1, 42) + "\n" +
    "[+] Building 2/42\n" +
    "✔ web-frontend                   Done             16.6s\n" +
    "⠹ api-gateway                    Building         20.4s\n";
  const r = parse(log);
  assert.equal(r.done, 1, "should report the last COMPLETE block");
});

test("outstanding entries are the ones still Building, in log order", () => {
  const r = parse(block(states(SERVICES.slice(0, 3)), 40, 42));
  assert.deepEqual(r.outstanding.map((c) => c.name), ["report-service", "web-frontend"]);
});

test("each outstanding container carries its own elapsed seconds", () => {
  // The whole point of the per-container timer: one container stuck for an
  // hour next to one that started a minute ago must not read the same.
  const r = parse(block(states(SERVICES.slice(0, 3)), 40, 42));
  assert.deepEqual(r.outstanding.map((c) => c.seconds), [42.7, 52.7]);
});

test("finished containers report the duration they took", () => {
  // This is what feeds the historical average, so it has to be the Done
  // line's own number, not the wall clock.
  const r = parse(block(states(["api-gateway", "auth-service"]), 2, 42));
  assert.deepEqual(r.finished, [
    { name: "api-gateway", seconds: 12.7 },
    { name: "auth-service", seconds: 22.7 }
  ]);
});

test("everything done leaves nothing outstanding", () => {
  const r = parse(block(states(SERVICES), 42, 42));
  assert.deepEqual(r.outstanding, []);
  assert.equal(r.finished.length, 5);
  assert.equal(r.percent, 100);
});

test("ANSI colour and bare-CR spinner redraws do not break the parse", () => {
  // buildx repaints in place. Jenkins captures the escape sequences verbatim,
  // and a bare CR with no LF would otherwise fold the whole block onto one line.
  const raw = block(states(["web-frontend"]), 1, 42)
    .split("\n")
    .map((l) => ESC + "[2K" + l + ESC + "[0m")
    .join(CR);
  const r = parse(raw);
  assert.equal(r.hasBlock, true);
  assert.equal(r.done, 1);
  assert.equal(r.total, 42);
});

test("the Jenkins timestamper prefix is stripped", () => {
  const stamped = block(states(["web-frontend"]), 1, 42)
    .split("\n")
    .map((l) => "[2026-09-10T07:35:00.123Z] " + l)
    .join("\n");
  const r = parse(stamped);
  assert.equal(r.done, 1);
  assert.equal(r.outstanding.length, 4);
});

test("a stage with no buildx block reports hasBlock false, not a fake zero", () => {
  const log = [
    "Cloning repository ssh://git@bitbucket.org/example/example-monorepo.git",
    " > git rev-parse --resolve-git-dir /var/jenkins/workspace/.git",
    "Checking out Revision 3f9a1c2 (feature/PROJ-120)",
    "Commit message: fix: bound the retry count"
  ].join("\n");
  const r = parse(log);
  assert.equal(r.hasBlock, false);
  assert.equal(r.total, 0);
  assert.deepEqual(r.outstanding, []);
});

test("a Progress line with no readable block still yields counts", () => {
  // The byte-window can cut the block off. Counts survive; names do not, and
  // claiming to know which containers are left would be a guess.
  const r = parse("Progress: [##------] 5% (2/42 completed)");
  assert.equal(r.hasBlock, true);
  assert.equal(r.done, 2);
  assert.equal(r.total, 42);
  assert.deepEqual(r.outstanding, []);
});

test("falls back to the buildx header when the pipeline bar is absent", () => {
  const log = [
    "[+] Building 7/42",
    "✔ web-frontend                   Done             16.6s",
    "⠹ api-gateway                    Building         20.4s"
  ].join("\n");
  const r = parse(log);
  assert.equal(r.hasBlock, true);
  assert.equal(r.done, 7);
  assert.equal(r.total, 42);
});

test("empty and junk input are safe", () => {
  for (const bad of ["", null, undefined, "\n\n\n", "not a log"]) {
    const r = parse(bad);
    assert.equal(r.hasBlock, false);
    assert.equal(r.done, 0);
  }
});

test("remaining is derived from the counts, not the block", () => {
  const r = parse(block(states(SERVICES.slice(0, 4)), 41, 42));
  assert.equal(r.remaining, 1);
  assert.deepEqual(r.outstanding.map((c) => c.name), ["web-frontend"]);
});

test("failed containers are counted, not silently dropped", () => {
  // Seen on a real monorepo build: five containers sat at Failed while
  // the pipeline bar read 41/42, because it counts a failure as completed.
  // Reporting "98%, waiting on task-runner" and saying nothing about the five
  // is the kind of confidently-wrong line this plugin exists to avoid.
  const log = [
    "[+] Building 4/6",
    "✔ api-gateway                    Done             120.5s",
    "✘ notify-worker                  Failed           88.2s",
    "✘ cache-warmer                   Error            12.0s",
    "✘ web-frontend                   Canceled         4.0s",
    "✔ search-indexer                 Done             60.0s",
    "⠹ task-runner                    Building         900.1s",
    "Progress: [######----] 66% (4/6 completed)"
  ].join("\n");
  const r = parse(log);
  assert.equal(r.failedCount, 3);
  assert.deepEqual(r.failed.map((c) => c.name), ["notify-worker", "cache-warmer", "web-frontend"]);
  assert.deepEqual(r.outstanding.map((c) => c.name), ["task-runner"]);
  // A container that failed did not take that long to build; it took that
  // long to break. It must never enter the duration history.
  assert.deepEqual(r.finished.map((c) => c.name), ["api-gateway", "search-indexer"]);
});

test("a clean block reports no failures", () => {
  const r = parse(block(states(["api-gateway"]), 1, 42));
  assert.equal(r.failedCount, 0);
  assert.deepEqual(r.failed, []);
});

test("failures do not confuse the outstanding-names completeness check", () => {
  // done=4 of 6 leaves 2 remaining, but only 1 is Building — the other is a
  // failure the pipeline already counted. Naming just one as "waiting on"
  // would be wrong, so the names are withheld.
  const log = [
    "[+] Building 4/6",
    "✔ api-gateway                    Done             120.5s",
    "✘ notify-worker                  Failed           88.2s",
    "⠹ task-runner                    Building         900.1s",
    "Progress: [######----] 66% (4/6 completed)"
  ].join("\n");
  const r = parse(log);
  assert.equal(r.remaining, 2);
  assert.equal(r.outstanding.length, 1);
  assert.equal(P.namesAreComplete(r), false);
});

test("a duration that is missing or absurd does not become a sample", () => {
  const log = [
    "[+] Building 3/42",
    "✔ api-gateway                    Done             120.5s",
    "✔ auth-service                   Done             0.0s",
    "✔ image-worker                   Done             999999.0s"
  ].join("\n");
  const r = parse(log);
  // 0s is a cache hit, not a build; six-figure seconds is a broken line.
  assert.deepEqual(r.finished, [{ name: "api-gateway", seconds: 120.5 }]);
});
