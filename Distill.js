// Reduces a Jenkins console log to the one line that explains the failure.
//
// This is a heuristic and it is allowed to fail. What it is NOT allowed to do is
// present a confidently wrong line: when no rule matches with confidence the
// caller gets `matched: false` and a short tail, so the panel can say "here is
// the end of the log" instead of inventing a cause.
//
// Rule order is the whole design. It runs CMake/colcon before docker buildx
// because buildx reports the SYMPTOM ("failed to solve ... exit code 1") at the
// very end while the CAUSE (the compiler or CMake error) appears earlier inside
// the same step. Priority by root-cause-ness, not by position in the log.

// ESC is built via an escape sequence rather than a literal byte so this file
// stays free of control characters. Anchoring on ESC matters: without it the
// pattern would also eat ordinary bracketed text such as "[abc]" in a message.
var ANSI = new RegExp("\u001b\\[[0-9;]*[A-Za-z]", "g");
// Lone control bytes (a bare CR from a progress spinner, a stray BEL) would
// otherwise render as boxes in the panel.
var CTRL = new RegExp("[\u0000-\u0008\u000b-\u001f\u007f]", "g");
// buildx prefixes step output with "#14 12.345 "; the Jenkins timestamper
// prefixes "[2026-09-08T10:11:12.000Z] ". Neither is part of the message.
var BUILDX_PREFIX = /^#\d+\s+\d+\.\d+\s+/;
var TS_PREFIX = /^\[\d{4}-\d{2}-\d{2}T[0-9:.]+Z?\]\s+/;

function clean(line) {
  return String(line || "")
    .replace(ANSI, "").replace(CTRL, "")
    .replace(TS_PREFIX, "")
    .replace(BUILDX_PREFIX, "")
    .replace(/\s+$/, "");
}

function toLines(text) {
  var raw = String(text || "").split(/\r?\n/);
  var out = [];
  for (var i = 0; i < raw.length; i++) out.push(clean(raw[i]));
  return out;
}

function firstMatch(lines, re, fn) {
  for (var i = 0; i < lines.length; i++) {
    var m = lines[i].match(re);
    if (m) {
      var r = fn(m, lines, i);
      if (r) return r;
    }
  }
  return null;
}

function nextMeaningful(lines, from) {
  for (var i = from; i < lines.length && i < from + 8; i++) {
    var t = lines[i].trim();
    if (t && !/^-+$/.test(t) && !/^Call Stack/.test(t)) return t;
  }
  return "";
}

function truncate(s, n) {
  s = String(s || "").trim();
  return s.length > n ? s.slice(0, n - 1) + "…" : s;
}

// ---- rules, most root-cause-y first ---------------------------------------

var RULES = [
  {
    name: "cmake-package-missing",
    run: function (lines) {
      return firstMatch(lines,
        /Could not find (?:a )?(?:package )?configuration file provided by "([^"]+)"|Could not find a configuration file for package "([^"]+)"/,
        function (m) {
          var pkg = m[1] || m[2];
          return 'CMake: package "' + pkg + '" not found';
        });
    }
  },
  {
    name: "cmake-error",
    run: function (lines) {
      return firstMatch(lines, /^CMake Error at (.+?):(\d+)/, function (m, ls, i) {
        var msg = nextMeaningful(ls, i + 1);
        return msg
          ? "CMake Error at " + m[1] + ":" + m[2] + " — " + truncate(msg, 120)
          : "CMake Error at " + m[1] + ":" + m[2];
      });
    }
  },
  {
    name: "compiler-error",
    run: function (lines) {
      return firstMatch(lines,
        /^(.*?[^\s:]):(\d+):(?:(\d+):)?\s+(?:fatal )?error:\s+(.+)$/,
        function (m) {
          var file = m[1].split("/").pop();
          return file + ":" + m[2] + " error: " + truncate(m[4], 110);
        });
    }
  },
  {
    name: "linker-error",
    run: function (lines) {
      return firstMatch(lines, /undefined reference to [`'"]?([^`'"]+)/, function (m) {
        return "Linker: undefined reference to " + truncate(m[1], 100);
      });
    }
  },
  {
    name: "colcon-failed",
    run: function (lines) {
      var failed = [];
      for (var i = 0; i < lines.length; i++) {
        var m = lines[i].match(/^Failed\s+<<<\s+(\S+)/);
        if (m && failed.indexOf(m[1]) === -1) failed.push(m[1]);
      }
      if (!failed.length) return null;
      return failed.length === 1
        ? "colcon: package " + failed[0] + " failed to build"
        : "colcon: " + failed.length + " packages failed: " + truncate(failed.join(", "), 90);
    }
  },
  {
    name: "registry-auth-replay",
    run: function (lines) {
      // Seen on real monorepo builds: buildx cannot authenticate to the
      // registry and loops until it gives up. Reads as a build failure but is
      // an infrastructure problem, so it must not be mistaken for a code error.
      return firstMatch(lines, /too many redirects or authentication replays/,
        function () { return "Registry: authentication failed (too many redirects or auth replays)"; });
    }
  },
  {
    name: "docker-build-timeout",
    run: function (lines) {
      return firstMatch(lines, /context deadline exceeded/,
        function () { return "Docker: build timed out (context deadline exceeded)"; });
    }
  },
  {
    name: "docker-failed-to-build",
    run: function (lines) {
      return firstMatch(lines, /^ERROR: failed to build:\s*(.+)$/, function (m) {
        return "Docker: failed to build - " + truncate(m[1], 110);
      });
    }
  },
  {
    name: "stage-wrapper",
    run: function (lines) {
      // The shared library's own message. Last resort among the docker rules:
      // it names the image and stage but never the underlying cause.
      return firstMatch(lines, /ERROR: Docker build failed for (\S+) stage (\S+)/,
        function (m) {
          return "Docker: build failed for " + truncate(m[1], 70) + " (stage " + m[2] + ")";
        });
    }
  },
  {
    name: "registry-denied",
    run: function (lines) {
      return firstMatch(lines,
        /(denied: requested access to the resource is denied|unauthorized: authentication required|failed to (?:push|authorize))/,
        function (m) { return "Registry: " + m[1]; });
    }
  },
  {
    name: "docker-image-missing",
    run: function (lines) {
      return firstMatch(lines,
        /failed to (?:resolve source metadata for|solve:) ([^\s:]+(?::[^\s]+)?)(?::| ).*?(?:not found|no match|pull access denied)/,
        function (m) { return "Docker: base image " + truncate(m[1], 80) + " unavailable"; });
    }
  },
  {
    name: "docker-solve",
    run: function (lines) {
      return firstMatch(lines,
        /ERROR: failed to solve: process "(.+?)" did not complete successfully: exit code: (\d+)/,
        function (m) {
          return "Docker: RUN " + truncate(m[1].replace(/^\/bin\/sh -c\s*/, ""), 90) +
                 " exited " + m[2];
        });
    }
  },
  {
    name: "docker-solve-generic",
    run: function (lines) {
      return firstMatch(lines, /ERROR: failed to solve:\s*(.+)$/, function (m) {
        return "Docker: failed to solve — " + truncate(m[1], 110);
      });
    }
  }
];

// ---- public ---------------------------------------------------------------

// Jenkins closes every failed build with the same epilogue. A naive tail is
// therefore that epilogue on every single build, which is the difference
// between a useful fallback and a useless one.
var TAIL_NOISE = [
  /^\[Pipeline\]/,
  /^Finished:\s/,
  /^ERROR: script returned exit code/,
  /^\[Bitbucket\]/,
  /Notifying pull request build result/i,
  /^An attempt to send an e-mail/i,
  /^Not sending mail to unregistered user/i,
  /^Masking supported pattern matches/i,
  /marked build as failure/i,
  /^Archiving artifacts/,
  /^Recording test results/
];

function isNoise(line) {
  for (var i = 0; i < TAIL_NOISE.length; i++) if (TAIL_NOISE[i].test(line)) return true;
  return false;
}

function tailOf(lines, n) {
  var out = [];
  for (var i = lines.length - 1; i >= 0 && out.length < n; i--) {
    var t = lines[i].trim();
    if (t && !isNoise(t)) out.unshift(lines[i]);
  }
  return out;
}

// distill(logText, {stage, tailLines}) -> { matched, rule, line, tail: [..] }
function distill(logText, opts) {
  opts = opts || {};
  var lines = toLines(logText);
  var tail = tailOf(lines, opts.tailLines || 12);

  for (var i = 0; i < RULES.length; i++) {
    var hit = RULES[i].run(lines);
    if (hit) return { matched: true, rule: RULES[i].name, line: hit, tail: tail };
  }

  // Nothing matched with confidence. Name the stage and hand back the tail
  // rather than guessing - a wrong one-liner is worse than an honest one.
  var stage = opts.stage ? String(opts.stage) : "";
  return {
    matched: false,
    rule: "",
    line: stage
      ? "Failed in " + stage + " — no recognised error pattern"
      : "No recognised error pattern in the log",
    tail: tail
  };
}

var API = { distill: distill, clean: clean, RULES: RULES, isNoise: isNoise };
if (typeof module !== "undefined" && module.exports) module.exports = API;
