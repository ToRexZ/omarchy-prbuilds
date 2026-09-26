// How long each container usually takes to build.
//
// Samples come free: every poll of a running build reads a block in which the
// finished containers already carry the duration they took, so nothing extra
// is fetched to build this history. The store is a rolling window per
// container so the average tracks a machine upgrade or a heavier Dockerfile
// instead of averaging over all time.
//
// Every function returns a NEW store rather than mutating: QML does not notify
// on in-place mutation of a `var` property, so a mutating record() would
// update the file on disk and never the panel reading it.
//
// This file lives in a cache directory, so `parse` treats anything it does not
// recognise as empty. A truncated write must cost the history, never the panel.

// Samples kept per container. Ten builds is enough to be an average and short
// enough to follow a real change in build time within a day.
var WINDOW = 10;

// A container that reports 0s was served from cache and did not build; six
// figures of seconds is a mangled line. Neither describes a build.
var MIN_SECONDS = 1;
var MAX_SECONDS = 6 * 60 * 60;

function isUsable(seconds) {
  var n = Number(seconds);
  return isFinite(n) && n >= MIN_SECONDS && n <= MAX_SECONDS;
}

function emptyStore() {
  return { version: 1, durations: {} };
}

function parse(text) {
  var raw = null;
  try { raw = JSON.parse(String(text || "")); } catch (e) { return emptyStore(); }
  if (!raw || typeof raw !== "object" || raw.constructor === Array) return emptyStore();
  var d = raw.durations;
  if (!d || typeof d !== "object" || d.constructor === Array) return emptyStore();

  // Rebuild rather than adopt: a hand-edited or half-written file can carry
  // anything, and every read below assumes arrays of numbers.
  var out = emptyStore();
  for (var repo in d) {
    var byName = d[repo];
    if (!byName || typeof byName !== "object" || byName.constructor === Array) continue;
    for (var name in byName) {
      var list = byName[name];
      if (!list || list.constructor !== Array) continue;
      var keep = [];
      for (var i = 0; i < list.length; i++) if (isUsable(list[i])) keep.push(Number(list[i]));
      if (!keep.length) continue;
      if (!out.durations[repo]) out.durations[repo] = {};
      out.durations[repo][name] = keep.slice(-WINDOW);
    }
  }
  return out;
}

function serialize(store) {
  return JSON.stringify(store && store.durations ? store : emptyStore(), null, 2) + "\n";
}

function cloneStore(store) {
  var src = store && store.durations ? store.durations : {};
  var out = emptyStore();
  for (var repo in src) {
    out.durations[repo] = {};
    for (var name in src[repo]) out.durations[repo][name] = src[repo][name].slice();
  }
  return out;
}

function record(store, repo, name, seconds) {
  if (!isUsable(seconds) || !repo || !name) return store;
  var next = cloneStore(store);
  if (!next.durations[repo]) next.durations[repo] = {};
  var list = next.durations[repo][name] || [];
  list = list.concat([Number(seconds)]);
  next.durations[repo][name] = list.slice(-WINDOW);
  return next;
}

// One clone for a whole block, rather than 42 of them.
function recordAll(store, repo, samples) {
  if (!repo || !samples || !samples.length) return store;
  var next = cloneStore(store);
  var changed = false;
  for (var i = 0; i < samples.length; i++) {
    var s = samples[i];
    if (!s || !s.name || !isUsable(s.seconds)) continue;
    if (!next.durations[repo]) next.durations[repo] = {};
    var list = (next.durations[repo][s.name] || []).concat([Number(s.seconds)]);
    next.durations[repo][s.name] = list.slice(-WINDOW);
    changed = true;
  }
  return changed ? next : store;
}

function samplesFor(store, repo, name) {
  var d = store && store.durations ? store.durations : {};
  if (!d[repo] || !d[repo][name]) return [];
  return d[repo][name];
}

function sampleCount(store, repo, name) {
  return samplesFor(store, repo, name).length;
}

// null below two samples: one build is a measurement, not an average, and the
// panel would render it as though it meant something.
function averageSeconds(store, repo, name) {
  var list = samplesFor(store, repo, name);
  if (list.length < 2) return null;
  var sum = 0;
  for (var i = 0; i < list.length; i++) sum += list[i];
  return Math.round(sum / list.length);
}

var API = {
  WINDOW: WINDOW,
  parse: parse,
  serialize: serialize,
  record: record,
  recordAll: recordAll,
  sampleCount: sampleCount,
  averageSeconds: averageSeconds
};
if (typeof module !== "undefined" && module.exports) module.exports = API;
