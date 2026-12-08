// Pure shaping helpers for PR Builds. No QML imports, no side effects, so the
// whole file is exercisable under `node --test`.
//
// Deliberately not a `.pragma library`: a library-scoped import is shared across
// importers, and folding a settings read into a call through one produces a
// binding that never re-evaluates when `settings` is replaced.

// Jira keys are uppercase project + number. Requiring at least two uppercase
// letters is what keeps `alpha/2026-rollout` from reading `2026` as a key,
// and what keeps an all-lowercase branch like `test/flaky-fixes-integration`
// from matching anything at all.
var JIRA_KEY = /\b([A-Z][A-Z0-9]+-\d+)\b/;

function jiraKey(branch) {
  if (!branch) return "";
  var m = String(branch).match(JIRA_KEY);
  return m ? m[1] : "";
}

// Bitbucket returns every status ever posted against the PR. The one that
// matters is the most recently updated build status; older keys are history.
function pickBuildStatus(statuses) {
  if (!statuses || !statuses.length) return null;
  var best = null;
  for (var i = 0; i < statuses.length; i++) {
    var s = statuses[i];
    if (!s || s.type === "commit_status" && s.key === undefined) continue;
    var when = Date.parse(s.updated_on || s.created_on || "") || 0;
    if (!best || when >= best._when) {
      best = {
        state: String(s.state || ""),
        key: String(s.key || ""),
        name: String(s.name || ""),
        description: String(s.description || ""),
        url: String(s.url || ""),
        createdAt: s.created_on || "",
        updatedAt: s.updated_on || s.created_on || "",
        _when: when
      };
    }
  }
  return best;
}

// Severity ordering for the bar glyph. STOPPED is deliberately NOT a failure:
// an aborted build almost always means a superseded commit, and colouring the
// bar red for it would train you to ignore red.
var RANK = { FAILED: 4, INPROGRESS: 3, STOPPED: 2, SUCCESSFUL: 1, "": 0 };

function worstState(prs) {
  var worst = "";
  for (var i = 0; i < (prs || []).length; i++) {
    var st = String((prs[i] && prs[i].buildState) || "");
    if ((RANK[st] || 0) > (RANK[worst] || 0)) worst = st;
  }
  return worst;
}

function countRunning(prs) {
  var n = 0;
  for (var i = 0; i < (prs || []).length; i++)
    if (prs[i] && prs[i].buildState === "INPROGRESS") n++;
  return n;
}

function anyRunning(prs) { return countRunning(prs) > 0; }

// The PR whose build is running and started earliest — the one the bar shows a
// live timer for. Earliest rather than latest so a long build is not hidden
// behind a quick one that started after it.
function primaryRunning(prs) {
  var best = null;
  for (var i = 0; i < (prs || []).length; i++) {
    var pr = prs[i];
    if (!pr || pr.buildState !== "INPROGRESS") continue;
    var t = Date.parse(pr.buildStartedAt || "") || 0;
    if (!best || t < best._t) { best = pr; best._t = t; }
  }
  return best;
}

function elapsedMs(startedAt, nowMs) {
  var t = Date.parse(startedAt || "");
  if (!t || isNaN(t)) return 0;
  return Math.max(0, (nowMs || Date.now()) - t);
}

function formatElapsed(ms) {
  var s = Math.floor((ms || 0) / 1000);
  var h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = s % 60;
  if (h > 0) return h + "h" + (m < 10 ? "0" : "") + m + "m";
  if (m > 0) return m + "m" + (sec < 10 ? "0" : "") + sec + "s";
  return sec + "s";
}

function relativeTime(iso, nowMs) {
  var t = Date.parse(iso || "");
  if (!t || isNaN(t)) return "";
  var d = Math.max(0, (nowMs || Date.now()) - t);
  var s = Math.floor(d / 1000);
  if (s < 60) return "just now";
  var m = Math.floor(s / 60);
  if (m < 60) return m + "m ago";
  var h = Math.floor(m / 60);
  if (h < 24) return h + "h ago";
  return Math.floor(h / 24) + "d ago";
}

// Jenkins multibranch names PR jobs PR-<id>, so the Jira issue and the build
// both hang off data we already have. Returns "" rather than a broken URL when
// the site is not configured.
function jiraUrl(site, key) {
  if (!site || !key) return "";
  return String(site).replace(/\/+$/, "") + "/browse/" + key;
}

function byId(prs, id) {
  for (var i = 0; i < (prs || []).length; i++)
    if (prs[i] && String(prs[i].id) === String(id)) return prs[i];
  return null;
}


// Nerd Font glyphs, written as escapes so this file holds no exotic literals.
var GLYPH = {
  pr:      "\uf407",  // git-pull-request
  pass:    "\uf00c",  // check
  fail:    "\uf00d",  // times
  running: "\uf110",  // spinner - rotated in the panel
  stopped: "\uf04d",  // stop
  error:   "\uf071",  // warning
  approve: "\uf00c",  // check
  changes: "\uf040",  // pencil - changes requested
  comment: "\uf075",  // speech bubble
  search:  "\uf002"   // magnifier - the panel's search line
};

function countByState(prs, state) {
  var n = 0;
  for (var i = 0; i < (prs || []).length; i++)
    if (prs[i] && prs[i].buildState === state) n++;
  return n;
}

// The whole adaptive-face rule, in one testable place.
//
// Running wins the LABEL because the elapsed timer is only useful live, whereas
// a red key is static information the popup carries perfectly well. Failure
// still wins the COLOUR, so a red build is never hidden by a running one.
//
// input: {count, running, failed, passed, stopped, runningKey, failedKey,
//         elapsedText, fetchState}
function barFace(input) {
  var i = input || {};
  var count = i.count | 0, running = i.running | 0;
  var failed = i.failed | 0, passed = i.passed | 0, stopped = i.stopped | 0;
  var st = String(i.fetchState || "ok");

  // Broken states must stay visible and must not be confused with "no PRs".
  if (st === "unconfigured" || st === "keyring-unavailable")
    return { glyph: GLYPH.error, label: "", tone: "fail", dimmed: false };
  if (st === "error")
    return { glyph: GLYPH.error, label: "", tone: "fail", dimmed: false };
  if (st === "loading" && count === 0)
    return { glyph: GLYPH.pr, label: "", tone: "muted", dimmed: true };

  if (count === 0)
    return { glyph: GLYPH.pr, label: "", tone: "muted", dimmed: true };

  if (running > 0) {
    var lbl = String(i.runningKey || "");
    if (i.elapsedText) lbl = lbl ? lbl + " " + i.elapsedText : String(i.elapsedText);
    return { glyph: GLYPH.running, label: lbl, tone: failed > 0 ? "fail" : "run", dimmed: false };
  }

  if (failed > 0) {
    var f = String(i.failedKey || "");
    if (failed > 1) f = f ? f + " +" + (failed - 1) : String(failed);
    return { glyph: GLYPH.fail, label: f, tone: "fail", dimmed: false };
  }

  if (passed > 0)
    return { glyph: GLYPH.pass, label: count > 1 ? String(count) : "", tone: "pass", dimmed: false };

  if (stopped > 0)
    return { glyph: GLYPH.stopped, label: count > 1 ? String(count) : "", tone: "stopped", dimmed: false };

  // Open PRs that have no build status at all yet.
  return { glyph: GLYPH.pr, label: String(count), tone: "muted", dimmed: false };
}

// The first FAILED pr, for the bar label.
function primaryFailed(prs) {
  for (var i = 0; i < (prs || []).length; i++)
    if (prs[i] && prs[i].buildState === "FAILED") return prs[i];
  return null;
}


// --- title tidying ----------------------------------------------------------
// Every title repeats what the row already shows: a conventional-commit prefix
// and the Jira key. Removing both is what lets the full remaining title fit
// without a wall of text. Nothing is discarded that is not already on screen.
function stripTitle(title, key) {
  var t = String(title || "").trim();
  if (!t) return "";

  // "Bugfix/PROJ-122 the retry loop ..." and "Feature/PROJ-112 split ..."
  t = t.replace(/^[A-Za-z]+\/[A-Z][A-Z0-9]+-\d+[\s:-]*/, "");
  // "fix(scope): ", "chore(repo)!: ", "feat: "
  t = t.replace(/^[a-z]+(\([^)]*\))?!?:\s*/i, "");
  // A leading key left over after either of the above.
  if (key) t = t.replace(new RegExp("^" + key + "[\\s:-]*"), "");
  t = t.replace(/^[A-Z][A-Z0-9]+-\d+[\s:-]*/, "");

  t = t.trim();
  return t || String(title || "").trim();   // never strip a title to nothing
}

// --- stacking ---------------------------------------------------------------
// A pull request whose DESTINATION is another open pull request's SOURCE branch
// is stacked on top of it. That relationship is invisible in Bitbucket's list
// view and is the thing worth drawing.
function withParents(prs) {
  var bySource = {};
  for (var i = 0; i < (prs || []).length; i++)
    if (prs[i] && prs[i].branch) bySource[prs[i].branch] = prs[i].id;

  var out = [];
  for (var j = 0; j < (prs || []).length; j++) {
    var pr = prs[j];
    var parent = pr && pr.destBranch && bySource[pr.destBranch] !== undefined
      ? bySource[pr.destBranch] : null;
    // A PR cannot be its own parent, and a two-cycle would hang the walk.
    if (parent === pr.id) parent = null;
    var copy = {};
    for (var k in pr) copy[k] = pr[k];
    copy.parentId = parent;
    out.push(copy);
  }
  return out;
}

var MAINLINE = /^(dev|develop|main|master|prod)$/;

function isMainline(branch) { return MAINLINE.test(String(branch || "")); }

// Heading a root sits under. Mainlines and alpha/* keep their branch name;
// anything else is a stack whose parent is not an open PR of ours, and is
// labelled by the parent's issue key so the dependency stays visible.
function groupLabelFor(destBranch) {
  var b = String(destBranch || "");
  if (isMainline(b) || /^alpha\//.test(b) || /^(beta|release)\//.test(b)) return b;
  var k = jiraKey(b);
  return k ? k + " · no open PR" : (b || "other");
}

function groupRank(label) {
  if (MAINLINE.test(label)) return 0;
  if (/^alpha\//.test(label)) return 1;
  if (/^(beta|release)\//.test(label)) return 2;
  return 3;
}

var STATE_RANK = { FAILED: 0, INPROGRESS: 1, STOPPED: 2, SUCCESSFUL: 3, "": 4 };

function compareByState(a, b) {
  var ra = STATE_RANK[String(a.buildState || "")];
  var rb = STATE_RANK[String(b.buildState || "")];
  if (ra === undefined) ra = 4;
  if (rb === undefined) rb = 4;
  if (ra !== rb) return ra - rb;
  var ta = Date.parse(a.buildUpdatedAt || a.updatedAt || "") || 0;
  var tb = Date.parse(b.buildUpdatedAt || b.updatedAt || "") || 0;
  return tb - ta;   // most recently touched first
}

var STATE_GROUPS = [
  { key: "FAILED", label: "failed" },
  { key: "INPROGRESS", label: "building" },
  { key: "STOPPED", label: "stopped" },
  { key: "SUCCESSFUL", label: "passed" },
  { key: "", label: "no build" }
];

// Flattens into a render list the panel can drive a Repeater from:
//   { type: "group", label, count }
//   { type: "pr", pr, depth, last }
// `depth` and `last` are what the tree connectors are drawn from.
function buildRows(prs, groupBy) {
  var list = withParents(prs || []);
  var mode = String(groupBy || "target");
  var rows = [];

  if (mode !== "target") {
    // Nesting only makes sense when a parent and its child share a group, which
    // is guaranteed under "target" and not under any other axis.
    var flat = list.slice().sort(compareByState);
    if (mode === "none") {
      for (var f = 0; f < flat.length; f++)
        rows.push({ type: "pr", pr: flat[f], depth: 0, last: f === flat.length - 1, parentFailing: false, parentKey: "" });
      return rows;
    }
    for (var g = 0; g < STATE_GROUPS.length; g++) {
      var members = flat.filter(function (p) {
        return String(p.buildState || "") === STATE_GROUPS[g].key;
      });
      if (!members.length) continue;
      rows.push({ type: "group", label: STATE_GROUPS[g].label, count: members.length });
      for (var mi = 0; mi < members.length; mi++)
        rows.push({ type: "pr", pr: members[mi], depth: 0, last: mi === members.length - 1, parentFailing: false, parentKey: "" });
    }
    return rows;
  }

  var byId = {};
  for (var i = 0; i < list.length; i++) byId[list[i].id] = list[i];

  var roots = list.filter(function (p) { return p.parentId === null || byId[p.parentId] === undefined; });
  function childrenOf(id) {
    return list.filter(function (p) { return p.parentId === id; }).sort(compareByState);
  }

  var groups = {};
  for (var r = 0; r < roots.length; r++) {
    var label = groupLabelFor(roots[r].destBranch);
    (groups[label] = groups[label] || []).push(roots[r]);
  }

  var labels = Object.keys(groups).sort(function (a, b) {
    var d = groupRank(a) - groupRank(b);
    return d !== 0 ? d : (a < b ? -1 : a > b ? 1 : 0);
  });

  for (var li = 0; li < labels.length; li++) {
    var members2 = groups[labels[li]].slice().sort(compareByState);
    var total = 0;
    function count(id) {
      var kids = childrenOf(id), n = kids.length;
      for (var c = 0; c < kids.length; c++) n += count(kids[c].id);
      return n;
    }
    for (var t = 0; t < members2.length; t++) total += 1 + count(members2[t].id);

    rows.push({ type: "group", label: labels[li], count: total });

    var seen = {};
    function walk(pr, depth, isLast, parent) {
      if (seen[pr.id]) return;   // guards a destination cycle
      seen[pr.id] = true;
      // Rebuilding a child stacked on a failing parent usually reproduces the
      // parent's failure, so the row says so rather than letting you retry it
      // several times before noticing.
      rows.push({ type: "pr", pr: pr, depth: depth, last: isLast,
                  parentFailing: !!(parent && parent.buildState === "FAILED"),
                  parentKey: parent ? (jiraKey(parent.branch) || ("PR-" + parent.id)) : "" });
      var kids = childrenOf(pr.id);
      for (var c = 0; c < kids.length; c++)
        walk(kids[c], depth + 1, c === kids.length - 1, pr);
    }
    for (var m = 0; m < members2.length; m++)
      walk(members2[m], 0, m === members2.length - 1, null);
  }
  return rows;
}

// --- search ------------------------------------------------------------------
// The panel's search line finds a pull request by ticket or by PR number:
//   "1452" / "14"     PR number or ticket number, whichever starts with it
//   "#1452", "PR-14"  PR number only
//   "csw-45", "csw"   ticket key
// Prefix rather than substring, because a number is typed left to right: "45"
// should narrow to CSW-45xx, not also drag in CSW-1450 and PR #2451.
function matchesQuery(pr, query) {
  var q = String(query || "").replace(/\s+/g, "").toUpperCase();
  if (q === "") return true;
  if (!pr) return false;
  var id = String(pr.id);

  var prOnly = q.match(/^(?:#|PR-?)(\d*)$/);
  if (prOnly) return id.indexOf(prOnly[1]) === 0;

  var key = jiraKey(pr.branch);
  if (/^\d+$/.test(q)) {
    if (id.indexOf(q) === 0) return true;
    return key !== "" && key.slice(key.lastIndexOf("-") + 1).indexOf(q) === 0;
  }
  return key !== "" && key.indexOf(q) === 0;
}

// Narrows a buildRows() list to the matching pull requests. Groups with no
// match go, counts are redone, and every match is flattened to depth 0: its
// parent may be filtered out, and a connector pointing at nothing reads as a
// rendering bug. parentKey is kept so the expansion still names the parent.
function filterRows(rows, query) {
  if (String(query || "").trim() === "") return rows;
  var out = [];
  var group = null;
  var hits = [];
  function flush() {
    if (!hits.length) return;
    if (group) out.push({ type: "group", label: group.label, count: hits.length });
    for (var h = 0; h < hits.length; h++)
      out.push(Object.assign({}, hits[h], { depth: 0, last: h === hits.length - 1 }));
  }
  for (var i = 0; i < (rows || []).length; i++) {
    var r = rows[i];
    if (r.type === "group") { flush(); group = r; hits = []; continue; }
    if (r.type === "pr" && matchesQuery(r.pr, query)) hits.push(r);
  }
  flush();
  return out;
}

// --- keyboard cursor ---------------------------------------------------------
// The cursor follows a PR id, not a row index: a poll can reorder or regroup
// the list while the panel is open, and the cursor should stay on the same PR.
function prIds(rows) {
  var ids = [];
  for (var i = 0; i < (rows || []).length; i++)
    if (rows[i].type === "pr") ids.push(rows[i].pr.id);
  return ids;
}

// One step, clamped at both ends like vim. No cursor yet, or one whose PR has
// gone, starts at the top, which is where the panel opens scrolled to.
function stepCursor(ids, currentId, delta) {
  if (!ids || !ids.length) return -1;
  var at = ids.indexOf(currentId);
  if (at < 0) return ids[0];
  return ids[Math.max(0, Math.min(ids.length - 1, at + delta))];
}

// --- row actions ---------------------------------------------------------------
// The buttons an expanded row offers, in the order it draws them. The buttons'
// visibility and the keyboard both read this, so a key can never reach for a
// button that is not on screen. opts: { jiraSite, rebuildAllowed, vpnOffered }.
function rowActions(pr, opts) {
  if (!pr) return [];
  opts = opts || {};
  var hasBuild = String(pr.buildUrl || "") !== "";
  var state = String(pr.buildState || "");
  var out = [];
  if (String(pr.url || "") !== "") out.push("bitbucket");
  if (hasBuild) out.push("jenkins");
  if (jiraKey(pr.branch) !== "" && String(opts.jiraSite || "") !== "") out.push("jira");
  // Only a red or aborted build is worth rerunning; see the Rebuild button.
  if (hasBuild && opts.rebuildAllowed && (state === "FAILED" || state === "STOPPED")) out.push("rebuild");
  if (opts.vpnOffered) out.push("vpn");
  return out;
}

// One letter per jump-out, on the highlighted row: the same letter the desktop
// opens that app with, minus the modifiers (SUPER+SHIFT+G is Bitbucket and
// SUPER+SHIFT+T is Jira in hypr's bindings.d/capra.lua), so there is nothing
// new to learn. Jenkins has no desktop binding and keeps b(uild); j is taken
// by navigation. Rebuild has no letter on purpose: it writes.
var ACTION_KEYS = { g: "bitbucket", b: "jenkins", t: "jira" };

function actionForKey(letter) {
  return Object.prototype.hasOwnProperty.call(ACTION_KEYS, letter) ? ACTION_KEYS[letter] : "";
}

// h/l through the buttons: -1 is "none picked", which is where h ends up
// before it starts collapsing the row.
function stepAction(count, index, delta) {
  if (!count) return -1;
  return Math.max(-1, Math.min(count - 1, index + delta));
}

var API = {
  jiraKey: jiraKey,
  matchesQuery: matchesQuery,
  filterRows: filterRows,
  prIds: prIds,
  stepCursor: stepCursor,
  rowActions: rowActions,
  actionForKey: actionForKey,
  stepAction: stepAction,
  byId: byId,
  GLYPH: GLYPH,
  countByState: countByState,
  barFace: barFace,
  primaryFailed: primaryFailed,
  stripTitle: stripTitle,
  withParents: withParents,
  groupLabelFor: groupLabelFor,
  isMainline: isMainline,
  compareByState: compareByState,
  buildRows: buildRows,
  pickBuildStatus: pickBuildStatus,
  worstState: worstState,
  countRunning: countRunning,
  anyRunning: anyRunning,
  primaryRunning: primaryRunning,
  elapsedMs: elapsedMs,
  formatElapsed: formatElapsed,
  relativeTime: relativeTime,
  jiraUrl: jiraUrl
};

if (typeof module !== "undefined" && module.exports) module.exports = API;
