// Reads how far a running multi-arch container build has got.
//
// A large monorepo's container-build stage repaints a block of one line per
// service every second or so, then prints its own progress bar. This turns the
// tail of that log into counts and, when only a couple are left, the names
// still outstanding.
//
// Detection is pattern-driven, never keyed to the stage's NAME: the stage can
// be renamed upstream, and the block itself is unambiguous. Any other stage
// simply yields `hasBlock: false` and the caller shows only the step name.
//
// `parse` takes the line sanitiser as an ARGUMENT rather than importing it.
// Distill.js already owns that logic, but QML JS resources can only share code
// via `.import`, which `node --test` cannot load — so injecting it keeps one
// definition of the sanitiser and keeps both files loadable by both runtimes.
// Line SPLITTING is ours: buildx redraws with bare carriage returns, which
// Distill's newline-only split would fold into one enormous line.

// The pipeline's own bar. This is the anchor, and it is deliberately the last
// COMPLETE one: the log is being appended to while we read it, so the trailing
// block is usually half-drawn.
var PROGRESS_LINE = /^Progress:\s*\[[^\]]*\]\s*\d+%\s*\((\d+)\/(\d+)\s+completed\)/;
// buildx's own header, used when the pipeline bar has not been printed yet.
var BUILDX_HEADER = /^\[\+\]\s+Building\s+(\d+)\/(\d+)\s*$/;
// One service in the repainted block. The leading mark is a braille spinner
// while building and a tick once done; a cross shows up on failure. The
// trailing figure is that container's own elapsed time, which is both the
// live timer and — once the line says Done — the sample the average is built
// from.
var SERVICE_LINE =
  /^[⠀-⣿✓✔✗✘✖×x*]\s+(\S+)\s{2,}(\S+)\s+([\d.]+)s\s*$/;

// A container reporting 0s was served from cache and did not build; six
// figures of seconds is a mangled line. Neither is a duration worth
// remembering. Kept in step with Durations.js, which refuses the same range
// on the way in.
function usableSeconds(n) {
  return isFinite(n) && n >= 1 && n <= 6 * 60 * 60;
}

function toLines(text, clean) {
  var raw = String(text === null || text === undefined ? "" : text).split(/\r\n|\r|\n/);
  var out = [];
  for (var i = 0; i < raw.length; i++) out.push(clean(raw[i]));
  return out;
}

function lastIndexMatching(lines, re) {
  for (var i = lines.length - 1; i >= 0; i--) if (re.test(lines[i])) return i;
  return -1;
}

// Collects the block belonging to an anchor. `step` is -1 for the pipeline
// bar, which sits BELOW its block, and +1 for the buildx header, which sits
// above it. Stops at the first line that is not a service line — the block's
// other boundary.
function readBlock(lines, anchor, step) {
  var rows = [];
  for (var i = anchor + step; i >= 0 && i < lines.length; i += step) {
    var m = lines[i].match(SERVICE_LINE);
    if (!m) break;
    var row = { name: m[1], status: m[2], seconds: parseFloat(m[3]) };
    if (step < 0) rows.unshift(row); else rows.push(row);
  }
  return rows;
}

// Statuses are matched explicitly rather than by "not Building, not Done".
// An unrecognised status is left out of every list, which costs a name in the
// waiting list and nothing else — the counts come from the pipeline's own bar,
// never from the block. Guessing instead would mean a future "Queued" showing
// up in the panel as a failure.
var DONE_STATUS = { Done: true, Cached: true };
var FAILED_STATUS = { Failed: true, Error: true, Canceled: true, Cancelled: true };

function empty() {
  return {
    hasBlock: false, done: 0, total: 0, remaining: 0, percent: 0,
    outstanding: [], finished: [], failed: [], failedCount: 0
  };
}

// parse(logText, clean)
//   -> { hasBlock, done, total, remaining, percent,
//        outstanding: [{name, seconds}], finished: [{name, seconds}],
//        failed: [{name, seconds}], failedCount }
function parse(logText, clean) {
  var lines = toLines(logText, clean);

  var anchor = lastIndexMatching(lines, PROGRESS_LINE);
  var re = PROGRESS_LINE;
  if (anchor === -1) {
    anchor = lastIndexMatching(lines, BUILDX_HEADER);
    re = BUILDX_HEADER;
  }
  if (anchor === -1) return empty();

  var m = lines[anchor].match(re);
  var done = parseInt(m[1], 10);
  var total = parseInt(m[2], 10);
  if (!isFinite(done) || !isFinite(total) || total <= 0) return empty();

  // The buildx header sits ABOVE its block, the pipeline bar BELOW it. Look on
  // the correct side rather than guessing.
  var rows = readBlock(lines, anchor, re === BUILDX_HEADER ? 1 : -1);

  var outstanding = [];
  var finished = [];
  var failed = [];
  for (var i = 0; i < rows.length; i++) {
    var r = rows[i];
    if (r.status === "Building") {
      outstanding.push({ name: r.name, seconds: r.seconds });
    } else if (FAILED_STATUS[r.status]) {
      // Counted, but never sampled: a container that failed did not take that
      // long to build, it took that long to break.
      failed.push({ name: r.name, seconds: r.seconds });
    } else if (DONE_STATUS[r.status] && usableSeconds(r.seconds)) {
      finished.push({ name: r.name, seconds: r.seconds });
    }
  }

  return {
    hasBlock: true,
    done: done,
    total: total,
    remaining: Math.max(0, total - done),
    // Derived rather than read off the log, so the number the panel shows can
    // never disagree with the fraction printed beside it.
    percent: Math.round((done / total) * 100),
    outstanding: outstanding,
    finished: finished,
    // The pipeline's bar counts a failed container as completed, so without
    // this a build with five dead containers reads as a healthy 98%.
    failed: failed,
    failedCount: failed.length
  };
}

// True only when the block accounted for every container still outstanding.
// A byte-window that clipped the block leaves the counts trustworthy and the
// names not, and naming a subset would read as "these are the last two".
function namesAreComplete(p) {
  return p.hasBlock && p.remaining > 0 && p.outstanding.length === p.remaining;
}

var API = { parse: parse, namesAreComplete: namesAreComplete, SERVICE_LINE: SERVICE_LINE };
if (typeof module !== "undefined" && module.exports) module.exports = API;
