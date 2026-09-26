const test = require("node:test");
const assert = require("node:assert");
const Dur = require("../Durations.js");

test("an empty store yields no average, not zero", () => {
  const s = Dur.parse("");
  assert.equal(Dur.averageSeconds(s, "example-monorepo", "notify-worker"), null);
  assert.equal(Dur.sampleCount(s, "example-monorepo", "notify-worker"), 0);
});

test("one sample is a sample, not an average", () => {
  // "avg 12m" off a single build is a number with no business being called an
  // average, and the panel would show it as authoritative.
  let s = Dur.parse("");
  s = Dur.record(s, "example-monorepo", "notify-worker", 720);
  assert.equal(Dur.sampleCount(s, "example-monorepo", "notify-worker"), 1);
  assert.equal(Dur.averageSeconds(s, "example-monorepo", "notify-worker"), null);
});

test("two or more samples average", () => {
  let s = Dur.parse("");
  s = Dur.record(s, "example-monorepo", "notify-worker", 700);
  s = Dur.record(s, "example-monorepo", "notify-worker", 800);
  assert.equal(Dur.averageSeconds(s, "example-monorepo", "notify-worker"), 750);
});

test("containers are namespaced by repo", () => {
  // Two repos can both ship a `image-worker`, and averaging them together
  // would quietly produce a number that describes neither.
  let s = Dur.parse("");
  s = Dur.record(s, "example-monorepo", "image-worker", 600);
  s = Dur.record(s, "example-monorepo", "image-worker", 600);
  s = Dur.record(s, "other-repo", "image-worker", 60);
  s = Dur.record(s, "other-repo", "image-worker", 60);
  assert.equal(Dur.averageSeconds(s, "example-monorepo", "image-worker"), 600);
  assert.equal(Dur.averageSeconds(s, "other-repo", "image-worker"), 60);
});

test("the window keeps the most recent samples and drops the oldest", () => {
  // A rolling window is what lets the average track a machine upgrade or a
  // Dockerfile that got heavier, instead of averaging over all history.
  let s = Dur.parse("");
  for (let i = 1; i <= Dur.WINDOW + 5; i++) s = Dur.record(s, "r", "c", i);
  assert.equal(Dur.sampleCount(s, "r", "c"), Dur.WINDOW);
  const first = Dur.WINDOW + 5 - Dur.WINDOW + 1;
  const last = Dur.WINDOW + 5;
  assert.equal(Dur.averageSeconds(s, "r", "c"), Math.round((first + last) / 2));
});

test("junk durations are refused rather than poisoning the average", () => {
  let s = Dur.parse("");
  for (const bad of [0, -5, NaN, Infinity, null, undefined, "abc", 999999]) {
    s = Dur.record(s, "r", "c", bad);
  }
  assert.equal(Dur.sampleCount(s, "r", "c"), 0);
});

test("a round trip through the file format preserves the samples", () => {
  let s = Dur.parse("");
  s = Dur.record(s, "example-monorepo", "notify-worker", 700);
  s = Dur.record(s, "example-monorepo", "notify-worker", 800);
  const reloaded = Dur.parse(Dur.serialize(s));
  assert.equal(Dur.averageSeconds(reloaded, "example-monorepo", "notify-worker"), 750);
});

test("a corrupt or foreign file loads as empty instead of throwing", () => {
  // This file lives in a cache dir. It can be truncated by a crash, and the
  // panel must not die because of it.
  for (const bad of ["", "{", "null", "[]", '{"version":99}', '{"durations":3}']) {
    const s = Dur.parse(bad);
    assert.equal(Dur.sampleCount(s, "r", "c"), 0);
    assert.doesNotThrow(() => Dur.serialize(s));
  }
});

test("recordAll takes a whole block's finished containers at once", () => {
  let s = Dur.parse("");
  s = Dur.recordAll(s, "example-monorepo", [
    { name: "notify-worker", seconds: 700 },
    { name: "image-worker", seconds: 300 }
  ]);
  s = Dur.recordAll(s, "example-monorepo", [
    { name: "notify-worker", seconds: 800 },
    { name: "image-worker", seconds: 400 }
  ]);
  assert.equal(Dur.averageSeconds(s, "example-monorepo", "notify-worker"), 750);
  assert.equal(Dur.averageSeconds(s, "example-monorepo", "image-worker"), 350);
});

test("the store is replaced, never mutated in place", () => {
  // QML does not notify on in-place mutation of a `var` property, so a
  // mutating record() would update the file and never the panel.
  const before = Dur.parse("");
  const after = Dur.record(before, "r", "c", 100);
  assert.notStrictEqual(before, after);
  assert.equal(Dur.sampleCount(before, "r", "c"), 0);
});
