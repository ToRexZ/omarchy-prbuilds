const test = require("node:test");
const assert = require("node:assert");
const D = require("../Distill.js");

// Built at runtime so this file contains no literal control characters.
const ESC = String.fromCharCode(27);

const CMAKE_MISSING_PKG = `
#14 [linux/arm64 builder 6/9] RUN colcon build --merge-install
#14 34.21 Starting >>> example_nav
#14 89.44 --- stderr: example_nav
#14 89.44 CMake Error at CMakeLists.txt:42 (find_package):
#14 89.44   By not providing "Findexample_interfaces.cmake" in CMAKE_MODULE_PATH this
#14 89.44   project has asked CMake to find a package configuration file provided by
#14 89.44   "example_interfaces", but CMake did not find one.
#14 89.44
#14 89.44   Could not find a package configuration file provided by "example_interfaces"
#14 89.44   with any of the following names:
#14 89.44
#14 90.10 Failed   <<< example_nav [55.9s, exited with code 1]
#14 90.11 Summary: 12 packages finished [1min 40s]
#14 90.11   1 package failed: example_nav
#14 ERROR: process "/bin/sh -c colcon build --merge-install" did not complete successfully: exit code: 1
ERROR: failed to solve: process "/bin/sh -c colcon build --merge-install" did not complete successfully: exit code: 1
`;

test("CMake package-not-found wins over the docker symptom below it", () => {
  const r = D.distill(CMAKE_MISSING_PKG, { stage: "Build Images" });
  assert.equal(r.matched, true);
  assert.equal(r.rule, "cmake-package-missing");
  assert.equal(r.line, 'CMake: package "example_interfaces" not found');
});

test("rule ordering surfaces the cause, not the last error in the log", () => {
  // This is the core design claim: buildx prints "failed to solve" at the very
  // end, but the CMake error above it is what a human needs to read. If this
  // test ever inverts, the distiller has started reporting symptoms.
  const r = D.distill(CMAKE_MISSING_PKG, {});
  assert.ok(r.line.startsWith("CMake:"), `got: ${r.line}`);
  assert.ok(!r.line.includes("failed to solve"));
});

test("a pure docker buildx failure is reported as such", () => {
  const log = `
#8 [builder 3/9] RUN apt-get update && apt-get install -y libfoo-dev
#8 12.03 E: Unable to locate package libfoo-dev
#8 ERROR: process "/bin/sh -c apt-get update && apt-get install -y libfoo-dev" did not complete successfully: exit code: 100
ERROR: failed to solve: process "/bin/sh -c apt-get update && apt-get install -y libfoo-dev" did not complete successfully: exit code: 100
`;
  const r = D.distill(log, {});
  assert.equal(r.matched, true);
  assert.equal(r.rule, "docker-solve");
  assert.ok(r.line.includes("exited 100"), r.line);
  assert.ok(r.line.startsWith("Docker: RUN apt-get update"), r.line);
});

test("a registry push rejection is named as a registry problem", () => {
  const log = `
#22 pushing manifest for registry.example.com/example/monorepo:PR207
#22 ERROR: denied: requested access to the resource is denied
ERROR: failed to solve: denied: requested access to the resource is denied
`;
  const r = D.distill(log, {});
  assert.equal(r.rule, "registry-denied");
  assert.ok(r.line.startsWith("Registry:"), r.line);
});

test("a compiler error is reported with file and line", () => {
  const log = `
#14 40.2 /ws/src/example_nav/src/planner.cpp:88:17: error: 'compute_path' was not declared in this scope
#14 40.2   88 |   auto p = compute_path(goal);
`;
  const r = D.distill(log, {});
  assert.equal(r.rule, "compiler-error");
  assert.ok(r.line.startsWith("planner.cpp:88 error:"), r.line);
  assert.ok(r.line.includes("compute_path"), r.line);
});

test("colcon package failures are summarised when no richer cause is present", () => {
  const log = `
Starting >>> example_nav
Failed   <<< example_nav [55.9s, exited with code 1]
Failed   <<< example_hmi [12.1s, exited with code 1]
Summary: 10 packages finished, 2 failed
`;
  const r = D.distill(log, {});
  assert.equal(r.rule, "colcon-failed");
  assert.ok(r.line.includes("2 packages failed"), r.line);
  assert.ok(r.line.includes("example_nav"), r.line);
});

test("ANSI colour codes and buildx prefixes do not defeat matching", () => {
  const log =
    `#14 89.44 ${ESC}[0;31mCMake Error at CMakeLists.txt:42 (find_package):${ESC}[0m\n` +
    `#14 89.44 ${ESC}[0;31m  Something specific went wrong here${ESC}[0m\n`;
  const r = D.distill(log, {});
  assert.equal(r.rule, "cmake-error");
  assert.ok(r.line.includes("CMakeLists.txt:42"), r.line);
  // The escape bytes must be gone from what we render.
  assert.ok(!r.line.includes(ESC), "ANSI escape leaked into the rendered line");
});

test("no recognised pattern yields an honest fallback, never a guess", () => {
  const log = `
Started by user vhr
Running on build-agent-2 in /home/jenkins/agent/workspace
[Pipeline] node
Some entirely unremarkable output
The pod was evicted
`;
  const r = D.distill(log, { stage: "Set Up Builder", tailLines: 3 });
  assert.equal(r.matched, false);
  assert.equal(r.rule, "");
  // It names the stage and admits it does not know.
  assert.ok(r.line.includes("Set Up Builder"), r.line);
  assert.ok(r.line.includes("no recognised error pattern"), r.line);
  // And it hands back real content so the user is not left with nothing.
  assert.equal(r.tail.length, 3);
  assert.equal(r.tail[r.tail.length - 1], "The pod was evicted");
});

test("fallback still works with no stage name available", () => {
  const r = D.distill("nothing useful here", {});
  assert.equal(r.matched, false);
  assert.ok(r.line.includes("No recognised error pattern"), r.line);
});

test("empty and null logs do not throw", () => {
  assert.equal(D.distill("", {}).matched, false);
  assert.equal(D.distill(null, {}).matched, false);
  assert.deepEqual(D.distill("", {}).tail, []);
});

// --- patterns taken from real build failures -----------------------

test("registry auth replay is named as a registry problem, not a build error", () => {
  const log = `
+ docker buildx build -f Dockerfile --target core --platform linux/amd64,linux/arm64 --push ../
#1 [internal] booting buildkit
Error: too many redirects or authentication replays
ERROR: script returned exit code 1
Finished: FAILURE
`;
  const r = D.distill(log, { stage: "Build Images" });
  assert.equal(r.matched, true);
  assert.equal(r.rule, "registry-auth-replay");
  assert.ok(r.line.startsWith("Registry:"), r.line);
});

test("a buildx timeout is reported as a timeout", () => {
  const log = `
+ docker buildx build --target core --platform linux/amd64,linux/arm64 --push ../
#1 ERROR: context deadline exceeded
ERROR: failed to build: context deadline exceeded
+ echo 'ERROR: Docker build failed for example/app-image:build-base-PR207 stage core'
ERROR: Docker build failed for example/app-image:build-base-PR207 stage core
ERROR: script returned exit code 1
`;
  const r = D.distill(log, {});
  assert.equal(r.rule, "docker-build-timeout");
  assert.ok(r.line.includes("context deadline exceeded"), r.line);
});

test("the shared-library wrapper message is a last resort, not a first choice", () => {
  // It names the image and stage but never the underlying cause, so anything
  // more specific in the same log must win.
  const specific = D.distill(`
ERROR: failed to build: context deadline exceeded
ERROR: Docker build failed for example/app-image:x stage core
`, {});
  assert.equal(specific.rule, "docker-build-timeout");

  // On its own it is still better than nothing.
  const alone = D.distill(`
ERROR: Docker build failed for example/app-image:x stage core
ERROR: script returned exit code 1
`, {});
  assert.equal(alone.rule, "stage-wrapper");
  assert.ok(alone.line.includes("stage core"), alone.line);
});

test("a genuine code error still outranks an infrastructure error in the same log", () => {
  // Both appear: the compiler failed, and the docker step then timed out
  // reporting it. The compiler error is the one worth showing.
  const log = `
#14 40.2 /ws/src/example_nav/src/planner.cpp:88:17: error: 'compute_path' was not declared in this scope
#1 ERROR: context deadline exceeded
ERROR: failed to build: context deadline exceeded
Error: too many redirects or authentication replays
`;
  const r = D.distill(log, {});
  assert.equal(r.rule, "compiler-error");
  assert.ok(r.line.includes("planner.cpp:88"), r.line);
});

test("the fallback tail strips Jenkins boilerplate", () => {
  // Every failed Jenkins build ends with this exact epilogue, so an unfiltered
  // tail would show it verbatim on every single build and say nothing.
  const log = `
Something genuinely interesting happened here
[Pipeline] // stage
[Pipeline] }
[Pipeline] End of Pipeline
ERROR: script returned exit code 1
[Bitbucket] Notifying pull request build result
[Bitbucket] Build result notified
Finished: FAILURE
`;
  const r = D.distill(log, { stage: "Prepare", tailLines: 3 });
  assert.equal(r.matched, false);
  assert.deepEqual(r.tail.map((l) => l.trim()),
    ["Something genuinely interesting happened here"]);
  for (const line of r.tail) assert.equal(D.isNoise(line.trim()), false);
});
