import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import "Model.js" as Model
import "Distill.js" as Distill
import "Progress.js" as Progress
import "Durations.js" as Durations

// The singleton half of PR Builds.
//
// A bar surface is built per monitor, so a widget that appears once in the
// layout is still live once per screen. Everything that costs a network request
// lives here instead, in the `service` kind, which the shell instantiates
// exactly once. Two monitors therefore cost one poll, not two.
//
// The rule that shapes this file: A FAILED REFRESH NEVER DISCARDS A GOOD
// PAYLOAD. `prs` and `generatedAt` are replaced only when a run comes back ok.
// Everything else updates the state and the message and leaves the data alone,
// so a dropped VPN or a locked keyring degrades to stale-but-true rather than
// to an empty widget.
Item {
  id: root
  visible: false

  // --- injected by the shell host ------------------------------------------
  property string omarchyPath: ""
  property var shell: null
  property var manifest: null
  property var pluginRegistry: null

  // Services are NOT handed bar-widget settings: ensureService injects only
  // omarchyPath/shell/manifest/barWidgetRegistry/pluginRegistry. So the widget
  // pushes them in. Every monitor's widget pushes the same object, hence the
  // equality guard - without it each bar rebuild would restart the poll timer.
  property var settings: ({})
  property string settingsJson: ""
  property bool settingsPushed: false

  function adoptSettings(s) {
    var json = JSON.stringify(s || {})
    if (json === settingsJson) return
    settingsJson = json
    settings = s || ({})
    settingsPushed = true
    reschedule()
  }

  function setting(name, fallback) {
    var v = settings ? settings[name] : undefined
    return v === undefined || v === null ? fallback : v
  }

  function intSetting(name, fallback, minimum, maximum) {
    var v = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(v)) v = fallback
    return Math.max(minimum, Math.min(maximum, v))
  }

  function boolSetting(name, fallback) {
    var v = setting(name, fallback)
    return v === true || String(v) === "true"
  }

  // --- public state ---------------------------------------------------------
  // Deliberately NOT named `state`: Item.state drives QML's state machine, and
  // assigning an arbitrary string to it looks for a State of that name.
  property string fetchState: "loading"  // loading|ok|paused|unconfigured|keyring-unavailable|error
  property string message: ""
  property var prs: []
  property string generatedAt: ""
  property bool seeded: false
  property bool loading: false
  property int failureStreak: 0
  property int lastRequestCount: 0
  property string pollPhase: "boot"      // boot|active|settled|paused|backoff

  // Split raw from transform so each binding captures `prs` as a dependency.
  readonly property var prsRaw: prs
  readonly property string worstState: Model.worstState(prsRaw)
  readonly property int runningCount: Model.countRunning(prsRaw)
  readonly property var primaryRunning: Model.primaryRunning(prsRaw)
  readonly property int prCount: prsRaw ? prsRaw.length : 0
  readonly property bool anyRunning: runningCount > 0

  readonly property bool configured: fetchState !== "unconfigured"
                                     && fetchState !== "keyring-unavailable"
  readonly property bool healthy: fetchState === "ok" || fetchState === "paused"
  // The ONLY case that hides the widget: a successful fetch that found nothing.
  // Unconfigured or broken must stay visible, or a locked keyring looks
  // identical to a quiet day.
  readonly property bool emptyAndWell: healthy && seeded && prCount === 0

  signal detailReady(int prId, var detail)
  signal rebuildDone(int prId, var result)

  function helperPath(name) {
    return Qt.resolvedUrl(name).toString().replace(/^file:\/\//, "")
  }

  // --- theme colours --------------------------------------------------------
  // The shell's palette is five roles - foreground, background, accent, urgent,
  // muted - and neither green nor yellow is one of them. Color.loadColors()
  // folds red/color1 into `urgent` and DISCARDS every other named colour, so
  // the two values a build-status widget most needs are the two the singleton
  // will not hand over. Read them from the theme file instead.
  //
  // One FileView for the whole plugin: widgets and panels bind through
  // passColor/runColor rather than each opening their own watch.
  property string themeGreen: ""
  property string themeYellow: ""

  // Mid-lightness fallbacks so they stay legible on a light theme too, and so a
  // hand-written theme that omits the keys still renders something sane.
  readonly property color passColor: themeGreen !== "" ? themeGreen : "#a3be8c"
  readonly property color runColor: themeYellow !== "" ? themeYellow : "#ebcb8b"
  readonly property color failColor: Color.urgent
  readonly property color stoppedColor: Color.muted

  function readThemeColors(raw) {
    var lines = String(raw || "").split("\n")
    var g = "", y = ""
    for (var i = 0; i < lines.length; i++) {
      // Anchored at line start so `bright_green` cannot win over `green`.
      var m = lines[i].match(/^\s*(green|yellow)\s*=\s*["']?(#[0-9A-Fa-f]{6})/)
      if (!m) continue
      if (m[1] === "green" && g === "") g = m[2]
      if (m[1] === "yellow" && y === "") y = m[2]
    }
    themeGreen = g
    themeYellow = y
  }

  FileView {
    id: themeColors
    path: Color.currentThemePath + "/colors.toml"
    watchChanges: true
    printErrors: false
    onLoaded: root.readThemeColors(text())
    // text() is stale inside the change signal, so both paths go through
    // reload -> onLoaded to always parse fresh content. Same reason
    // Color.userShellFile does it this way.
    onFileChanged: reload()
    onLoadFailed: { root.themeGreen = ""; root.themeYellow = "" }
  }

  // A theme switch repoints the `current/theme` symlink and pushes the payload
  // to the shell over IPC. The path string never changes and inotify does not
  // follow the retarget, so watchChanges alone can miss it. The push always
  // reassigns Color's roles, so their change signals are the notification this
  // plugin actually gets. Three of them, because two themes can agree on any one.
  Connections {
    target: Color
    function onBackgroundChanged() { themeColors.reload() }
    function onForegroundChanged() { themeColors.reload() }
    function onAccentChanged() { themeColors.reload() }
  }

  // --- presence gate --------------------------------------------------------
  // firstPartyServiceFor("omarchy.idle") is NOT reachable from an ordinary
  // third-party bar widget: shell.qml gates that list on whole-bar replacements
  // and Indicators clones, so it returns null. IdleMonitor is the primitive the
  // first-party idle service itself uses, and it needs no subprocess.
  readonly property int idlePauseSeconds: intSetting("idlePauseSeconds", 150, 0, 3600)

  IdleMonitor {
    id: idleMonitor
    enabled: root.boolSetting("pauseWhenLocked", true) && root.idlePauseSeconds > 0
    timeout: Math.max(30, root.idlePauseSeconds)
    // An inhibitor held (a video, a long build watched in a browser) means you
    // are present and do want the fast poll.
    respectInhibitors: true
  }

  readonly property bool presenceActive: !(idleMonitor.enabled && idleMonitor.isIdle)
  readonly property bool gateOpen: presenceActive && settingsPushed

  // --- polling cadence ------------------------------------------------------

  readonly property int fastMs: intSetting("pollFastSeconds", 75, 30, 600) * 1000
  readonly property int slowMs: intSetting("pollSlowMinutes", 12, 1, 120) * 60 * 1000

  Timer {
    id: pollTimer
    repeat: true
    running: false
    onTriggered: root.refresh(false)
  }

  // Imperative rather than a bound `interval`: assigning interval on a running
  // repeating Timer restarts its countdown, so a binding that re-evaluated for
  // any unrelated reason would keep resetting the clock and the poll would
  // never fire under churn.
  function reschedule() {
    if (!gateOpen) {
      pollPhase = "paused"
      pollTimer.stop()
      return
    }
    var ms
    if (failureStreak > 0) {
      // Backoff is capped at the slow interval: a broken credential must not
      // become a hot loop, and must not stop retrying either.
      ms = Math.min(slowMs, fastMs * Math.pow(2, Math.min(failureStreak, 5)))
      pollPhase = "backoff"
    } else {
      ms = anyRunning ? fastMs : slowMs
      pollPhase = anyRunning ? "active" : "settled"
    }
    pollTimer.interval = ms
    pollTimer.restart()
  }

  onGateOpenChanged: {
    if (!gateOpen) { pollPhase = "paused"; pollTimer.stop(); return }
    // Coming back from idle is exactly when the stale payload is worth replacing.
    refresh(true)
  }
  onAnyRunningChanged: reschedule()

  Component.onCompleted: {
    console.log("prbuilds: service up")
    Qt.callLater(function () { root.refresh(true) })
  }

  // --- liveness clock -------------------------------------------------------
  // Gated on anyRunning AND presence, and it lives on the singleton, so two
  // monitors cost one wakeup per second and an idle session costs none.
  property double nowMs: Date.now()

  Timer {
    interval: 1000
    repeat: true
    running: root.anyRunning && root.presenceActive
    onRunningChanged: if (running) root.nowMs = Date.now()
    onTriggered: root.nowMs = Date.now()
  }

  // --- fetch ----------------------------------------------------------------

  property bool refreshQueued: false
  property bool procDone: true
  property bool collectorDone: true
  property string captured: ""

  function refresh(force) {
    if (fetchProc.running) { refreshQueued = true; return }
    if (!force && !gateOpen) return
    refreshQueued = false
    loading = true
    procDone = false
    collectorDone = false
    captured = ""

    var cmd = [helperPath("prbuilds-fetch"),
               "--max", String(intSetting("maxPrs", 25, 1, 50))]
    if (boolSetting("pauseWhenLocked", true)) cmd.push("--pause-if-idle")

    fetchProc.command = cmd
    fetchProc.running = true
  }

  function refreshIfStale(seconds) {
    if (!generatedAt) { refresh(true); return }
    var age = Date.now() - Date.parse(generatedAt)
    if (!isFinite(age) || age > seconds * 1000) refresh(true)
  }

  function maybeFinalize() {
    if (!procDone || !collectorDone) return
    exitFallback.stop()
    loading = false
    apply(captured)
    reschedule()
    if (refreshQueued) { refreshQueued = false; Qt.callLater(function () { root.refresh(false) }) }
  }

  function setFailure(state, msg) {
    fetchState = state
    message = msg
    failureStreak = failureStreak + 1
  }

  function apply(text) {
    var raw = String(text || "").trim()
    if (raw === "") {
      setFailure("error",
        qsTr("prbuilds-fetch produced no output. Is it executable?"))
      return
    }

    var payload = null
    try { payload = JSON.parse(raw) } catch (e) { payload = null }
    if (!payload || !payload.state) {
      setFailure("error", qsTr("The PR Builds helper returned something unreadable."))
      return
    }

    lastRequestCount = payload.requests || 0

    if (payload.state === "paused") {
      // Not an error and not new data: keep whatever we last knew, and do not
      // grow the backoff for a healthy idle session.
      fetchState = "paused"
      message = payload.message || ""
      failureStreak = 0
      return
    }

    if (payload.state !== "ok") {
      setFailure(payload.state, payload.message || "")
      return   // the previous `prs` survives on purpose
    }

    var incoming = payload.prs || []
    notifyTransitions(incoming)

    prs = incoming
    generatedAt = payload.generatedAt || ""
    seeded = true
    fetchState = "ok"
    message = payload.message || ""
    failureStreak = 0
  }

  // --- change detection -----------------------------------------------------

  property var lastStates: ({})

  function notifyTransitions(incoming) {
    var mode = String(setting("notifyOn", "all"))
    var next = ({})
    var firstRun = !seeded

    for (var i = 0; i < incoming.length; i++) {
      var pr = incoming[i]
      var was = lastStates[pr.id] !== undefined ? String(lastStates[pr.id]) : ""
      var now = String(pr.buildState || "")
      next[pr.id] = now

      // A shell restart must not fire a notification per open PR.
      if (firstRun || mode === "never") continue
      if (now === was) continue
      // Only completions are news. A build STARTING is not.
      if (now !== "SUCCESSFUL" && now !== "FAILED") continue

      var wanted =
          mode === "all" ? true
        : mode === "failures" ? (now === "FAILED")
        : mode === "transitions" ? (was === "SUCCESSFUL" || was === "FAILED")
        : false

      if (wanted) notify(pr, now)
    }
    lastStates = next
  }

  function notify(pr, nowState) {
    var ok = nowState === "SUCCESSFUL"
    var label = Model.jiraKey(pr.branch) || ("PR-" + pr.id)
    var notifier = omarchyPath !== ""
      ? omarchyPath + "/bin/omarchy-notification-send"
      : "omarchy-notification-send"

    // execDetached takes a real argv vector, so a PR title containing backticks
    // or quotes is inert - there is no shell to interpret it.
    // --exec makes the notification click through to the pull request.
    var argv = [notifier,
      "--app-name", "PR Builds",
      "-u", ok ? "low" : "critical",
      "-g", ok ? "" : "",
      (ok ? "Build passed: " : "Build failed: ") + label,
      (pr.title || "") + "  ·  " + (pr.repoName || pr.repo || "")]
    if (pr.url) argv = argv.concat(["--exec", "xdg-open", String(pr.url)])
    Quickshell.execDetached(argv)
  }

  Process {
    id: fetchProc
    running: false
    command: []

    // A command that does not exist emits NEITHER `started` NOR `exited` -
    // Quickshell simply drops `running` back to false. Without this handler the
    // widget waits on procDone for ever and sits on "loading" until a restart.
    // This is the first run of anyone whose helper lost its exec bit.
    onRunningChanged: {
      if (running) return
      root.procDone = true
      exitFallback.restart()
      root.maybeFinalize()
    }

    onExited: function (code) {
      root.procDone = true
      exitFallback.restart()
      root.maybeFinalize()
    }

    stdout: StdioCollector {
      waitForEnd: true
      // A tripwire, not a limit. Counts UTF-16 units, not bytes.
      readonly property int maxChars: 512 * 1024
      onStreamFinished: {
        root.captured = text.length > maxChars ? "" : text
        root.collectorDone = true
        root.maybeFinalize()
      }
    }
  }

  // onExited and onStreamFinished arrive in either order, and on a failed start
  // the collector may never fire at all. This closes that gap.
  Timer {
    id: exitFallback
    interval: 300
    repeat: false
    onTriggered: {
      if (!root.collectorDone) { root.collectorDone = true; root.maybeFinalize() }
    }
  }

  // --- on-demand failure detail --------------------------------------------
  // Cached by PR id so reopening the panel, or opening it on a second monitor,
  // does not refetch a log we already have.

  property var detailCache: ({})
  property int detailForPr: -1
  property bool detailLoading: false
  property bool detailProcDone: true
  property bool detailCollectorDone: true
  property string detailCaptured: ""

  function detailFor(prId) {
    return detailCache[prId] !== undefined ? detailCache[prId] : null
  }

  function requestDetail(pr) {
    if (!pr || !pr.buildUrl) return
    if (detailCache[pr.id] !== undefined) { root.detailReady(pr.id, detailCache[pr.id]); return }
    if (detailProc.running) return

    detailForPr = pr.id
    detailLoading = true
    detailProcDone = false
    detailCollectorDone = false
    detailCaptured = ""
    // A fixed, generous scan window: the distiller needs enough context to
    // find a CMake error buried above the docker symptom. logTailLines is a
    // DISPLAY setting for the fallback, not a scan setting, and conflating the
    // two would starve the matchers on a small value.
    detailProc.command = [helperPath("prbuilds-detail"),
                          "--build-url", String(pr.buildUrl),
                          "--scan-lines", "400"]
    detailProc.running = true
  }

  function maybeFinalizeDetail() {
    if (!detailProcDone || !detailCollectorDone) return
    detailFallback.stop()
    detailLoading = false

    var parsed = null
    try { parsed = JSON.parse(String(detailCaptured || "")) } catch (e) { parsed = null }
    if (!parsed) {
      parsed = { state: "error", message: qsTr("The detail helper produced no output."),
                 log: "", stage: "" }
    }

    // Distillation happens here rather than in the helper so the rules stay
    // pure JS and node-testable. The helper only ever transports the log.
    var hit = Distill.distill(parsed.log || "", {
      stage: parsed.stage || "",
      tailLines: intSetting("logTailLines", 12, 3, 60)
    })
    parsed.line = hit.line
    parsed.tail = hit.tail
    parsed.matched = hit.matched
    parsed.rule = hit.rule

    // Only a good answer is cached. An unreachable Jenkins must be retried the
    // next time the row is opened, not remembered as the answer. Whole-object
    // replace: QML does not notify on in-place mutation of a `var` map.
    if (parsed.state === "ok") {
      var next = ({})
      for (var k in detailCache) next[k] = detailCache[k]
      next[detailForPr] = parsed
      detailCache = next
    }
    root.detailReady(detailForPr, parsed)
  }

  Process {
    id: detailProc
    running: false
    command: []
    onRunningChanged: {
      if (running) return
      root.detailProcDone = true
      detailFallback.restart()
      root.maybeFinalizeDetail()
    }
    onExited: function (code) {
      root.detailProcDone = true
      detailFallback.restart()
      root.maybeFinalizeDetail()
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.detailCaptured = text
        root.detailCollectorDone = true
        root.maybeFinalizeDetail()
      }
    }
  }

  Timer {
    id: detailFallback
    interval: 300
    repeat: false
    onTriggered: {
      if (!root.detailCollectorDone) {
        root.detailCollectorDone = true
        root.maybeFinalizeDetail()
      }
    }
  }

  // --- live progress for a running build ------------------------------------
  // Only ever polls while a row is expanded on an OPEN panel: the panel drives
  // watchProgress/stopProgress. Nothing here is cached — a stale container
  // count reads exactly like a fresh one, which is worse than no count.
  //
  // Single-flight, and the timer is restarted only AFTER a run completes, so a
  // slow VPN backs the cadence off instead of stacking requests on a 3s clock.

  property int progressForPr: -1
  property string progressUrl: ""
  // The repo the watched PR belongs to. Durations are namespaced by it: two
  // repos can both ship a `diagnostics`, and one average over both would
  // describe neither.
  property string progressRepo: ""
  // "<name>" of every container this build has already contributed. A Done
  // line keeps reporting the same duration on every poll, so without this the
  // 3s cadence would record the same build twenty times a minute.
  property var progressSampled: ({})
  property var progressData: null      // last good parse, or null
  property string progressError: ""
  // The stage count comes from the previous completed build and cannot change
  // within this one, so it is asked for once and then handed back to the
  // helper to save it a request every poll.
  property int progressStageTotal: 0
  property bool progressProcDone: true
  property bool progressCollectorDone: true
  property string progressCaptured: ""

  function watchProgress(pr) {
    if (!pr || !pr.buildUrl) return
    if (progressForPr === pr.id) return
    stopProgress()
    progressForPr = pr.id
    progressUrl = String(pr.buildUrl)
    progressRepo = String(pr.repoName || pr.repo || "")
    progressSampled = ({})
    pollProgress()
  }

  function stopProgress() {
    progressTimer.stop()
    progressForPr = -1
    progressUrl = ""
    progressRepo = ""
    progressSampled = ({})
    progressData = null
    progressError = ""
    progressStageTotal = 0
  }

  function pollProgress() {
    if (progressForPr < 0 || progressUrl === "") return
    if (progressProc.running) return

    progressProcDone = false
    progressCollectorDone = false
    progressCaptured = ""

    var cmd = [helperPath("prbuilds-progress"), "--build-url", progressUrl]
    if (progressStageTotal > 0) cmd.push("--expected-stages", String(progressStageTotal))
    progressProc.command = cmd
    progressProc.running = true
  }

  function maybeFinalizeProgress() {
    if (!progressProcDone || !progressCollectorDone) return
    progressFallback.stop()
    if (progressForPr < 0) return   // stopped while the run was in flight

    var parsed = null
    try { parsed = JSON.parse(String(progressCaptured || "")) } catch (e) { parsed = null }

    if (parsed && parsed.state === "ok") {
      if (parsed.stepTotal > 0) progressStageTotal = parsed.stepTotal

      // Parsing lives in Progress.js so the block rules stay node-testable;
      // the sanitiser is Distill's, injected because QML JS resources cannot
      // import one another in a way node can also load.
      var p = Progress.parse(parsed.log || "", Distill.clean)
      p.stage = String(parsed.stage || "")
      p.step = parsed.step || 0
      p.stepTotal = parsed.stepTotal || progressStageTotal
      p.namesComplete = Progress.namesAreComplete(p)
      progressData = p
      progressError = ""

      // Every finished container in the block already carries the duration it
      // took, so the history costs no extra request. Recorded BEFORE the
      // finished-build check below: the last poll of a build is the one whose
      // block has all 42 of them.
      recordDurations(p.finished)

      // Jenkins says the build is over. Stop polling and let the normal
      // refresh replace INPROGRESS with whatever it actually became.
      if (parsed.building === false) {
        stopProgress()
        refreshIfStale(5)
        return
      }
    } else {
      // Keep the last good numbers on screen. At a 3s cadence a single blip
      // must not blank the row; the message is there if it persists.
      progressError = parsed ? String(parsed.message || "") : ""
    }

    progressTimer.restart()
  }

  // --- how long each container usually takes ---------------------------------
  // Samples are harvested from the polls above rather than fetched: a block
  // that says "Done 812.4s" has already told us. Persisted so the averages
  // survive a shell restart, in the cache dir because losing them costs
  // nothing but a few builds of history.

  readonly property string cacheDir: {
    var x = Quickshell.env("XDG_CACHE_HOME")
    return (x && x.length > 0 ? x : Quickshell.env("HOME") + "/.cache") + "/prbuilds"
  }
  property var durationStore: Durations.parse("")

  function recordDurations(finished) {
    if (!finished || !finished.length || progressRepo === "") return

    var fresh = []
    var seen = ({})
    for (var k in progressSampled) seen[k] = true
    for (var i = 0; i < finished.length; i++) {
      if (seen[finished[i].name]) continue
      seen[finished[i].name] = true
      fresh.push(finished[i])
    }
    if (!fresh.length) return

    progressSampled = seen
    durationStore = Durations.recordAll(durationStore, progressRepo, fresh)
    durationsSaveTimer.restart()
  }

  // seconds, or -1 when there is not enough history to call it an average.
  function averageSeconds(repo, name) {
    var v = Durations.averageSeconds(durationStore, String(repo || ""), String(name || ""))
    return v === null ? -1 : v
  }

  FileView {
    id: durationsFile
    path: root.cacheDir + "/durations.json"
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: root.durationStore = Durations.parse(text())
    // First run: no file yet. Without this the store would stay at whatever
    // it was initialised to and the first save would never be triggered.
    onLoadFailed: root.durationStore = Durations.parse("")
  }

  Timer {
    id: durationsSaveTimer
    // A finishing build hands over dozens of samples in one poll. Debounced so
    // that is one write, not one per container.
    interval: 400
    repeat: false
    onTriggered: durationsFile.setText(Durations.serialize(root.durationStore))
  }

  Timer {
    id: progressTimer
    interval: root.intSetting("progressPollSeconds", 3, 1, 30) * 1000
    repeat: false
    onTriggered: root.pollProgress()
  }

  Process {
    id: progressProc
    running: false
    command: []
    onRunningChanged: {
      if (running) return
      root.progressProcDone = true
      progressFallback.restart()
      root.maybeFinalizeProgress()
    }
    onExited: function (code) {
      root.progressProcDone = true
      progressFallback.restart()
      root.maybeFinalizeProgress()
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.progressCaptured = text
        root.progressCollectorDone = true
        root.maybeFinalizeProgress()
      }
    }
  }

  Timer {
    id: progressFallback
    interval: 300
    repeat: false
    onTriggered: {
      if (!root.progressCollectorDone) {
        root.progressCollectorDone = true
        root.maybeFinalizeProgress()
      }
    }
  }

  // --- rebuild ---------------------------------------------------------------
  // The only thing in this plugin that writes anywhere. A successful call
  // consumes shared build agents, so the panel confirms before calling it and
  // this refuses to stack a second request on an in-flight one.

  property var rebuildState: ({})   // prId -> "queueing" | "queued" | "error"
  property var rebuildMessage: ({})
  property int rebuildForPr: -1
  property bool rebuildProcDone: true
  property bool rebuildCollectorDone: true
  property string rebuildCaptured: ""

  function rebuildPhase(prId) {
    return rebuildState[prId] !== undefined ? String(rebuildState[prId]) : ""
  }

  function rebuildNote(prId) {
    return rebuildMessage[prId] !== undefined ? String(rebuildMessage[prId]) : ""
  }

  function setRebuild(prId, phase, note) {
    // Whole-object replace: QML does not notify on in-place mutation of a var map.
    var a = ({}), b = ({})
    for (var k in rebuildState) a[k] = rebuildState[k]
    for (var j in rebuildMessage) b[j] = rebuildMessage[j]
    a[prId] = phase
    b[prId] = note || ""
    rebuildState = a
    rebuildMessage = b
  }

  function requestRebuild(pr) {
    if (!boolSetting("allowRebuild", true)) return
    if (!pr || !pr.buildUrl) return
    if (rebuildProc.running) return
    if (rebuildPhase(pr.id) === "queueing" || rebuildPhase(pr.id) === "queued") return

    rebuildForPr = pr.id
    setRebuild(pr.id, "queueing", "")
    rebuildProcDone = false
    rebuildCollectorDone = false
    rebuildCaptured = ""
    rebuildProc.command = [helperPath("prbuilds-rebuild"), "--build-url", String(pr.buildUrl)]
    rebuildProc.running = true
  }

  function maybeFinalizeRebuild() {
    if (!rebuildProcDone || !rebuildCollectorDone) return
    rebuildFallback.stop()

    var parsed = null
    try { parsed = JSON.parse(String(rebuildCaptured || "")) } catch (e) { parsed = null }
    if (!parsed) parsed = { state: "error", message: qsTr("The rebuild helper produced no output.") }

    if (parsed.state === "ok") {
      setRebuild(rebuildForPr, "queued", parsed.message || qsTr("Build queued."))
      // Bitbucket does not learn about the new build until Jenkins posts a
      // status, which takes a little while. One nudge, rather than a fast poll.
      rebuildSettle.restart()
    } else if (parsed.state === "already-queued") {
      setRebuild(rebuildForPr, "queued", parsed.message || "")
    } else {
      setRebuild(rebuildForPr, "error", parsed.message || qsTr("Rebuild failed."))
    }
    root.rebuildDone(rebuildForPr, parsed)
  }

  Process {
    id: rebuildProc
    running: false
    command: []
    onRunningChanged: {
      if (running) return
      root.rebuildProcDone = true
      rebuildFallback.restart()
      root.maybeFinalizeRebuild()
    }
    onExited: function (code) {
      root.rebuildProcDone = true
      rebuildFallback.restart()
      root.maybeFinalizeRebuild()
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.rebuildCaptured = text
        root.rebuildCollectorDone = true
        root.maybeFinalizeRebuild()
      }
    }
  }

  Timer {
    id: rebuildFallback
    interval: 300
    repeat: false
    onTriggered: {
      if (!root.rebuildCollectorDone) {
        root.rebuildCollectorDone = true
        root.maybeFinalizeRebuild()
      }
    }
  }

  Timer {
    id: rebuildSettle
    interval: 20000
    repeat: false
    onTriggered: root.refresh(true)
  }

  // --- VPN ------------------------------------------------------------------

  property bool vpnBusy: false
  property string vpnError: ""
  property int pendingDetailPr: -1

  function connectVpn() {
    var name = String(setting("vpnConnection", ""))
    if (!name || vpnBusy || vpnProc.running) return
    vpnBusy = true
    vpnError = ""
    // --wait bounds a handshake that never completes; without it nmcli blocks
    // for its 90s default and the button sits spinning the whole time.
    vpnProc.command = ["nmcli", "--wait", "15", "con", "up", "id", name]
    vpnProc.running = true
  }

  Process {
    id: vpnProc
    running: false
    onRunningChanged: if (!running) { root.vpnBusy = false; vpnSettle.restart() }
    onExited: function (code) {
      root.vpnBusy = false
      root.vpnError = code === 0 ? "" : qsTr("Connect failed")
      vpnSettle.restart()
    }
  }

  // Retrying the detail immediately after nmcli returns races the route coming
  // up. A short settle is the whole point of the button.
  Timer {
    id: vpnSettle
    interval: 1500
    repeat: false
    onTriggered: {
      root.refresh(true)
      if (root.pendingDetailPr >= 0) {
        var pr = Model.byId(root.prsRaw, root.pendingDetailPr)
        root.pendingDetailPr = -1
        if (pr) root.requestDetail(pr)
      }
    }
  }

  // --- IPC ------------------------------------------------------------------
  // Exactly one handler, on the singleton. Registering it on the panel instead
  // would create one per monitor on the same target, and the shell logs a
  // warning and drops all but the first.
  IpcHandler {
    target: "vhr.prbuilds"

    function refresh(): string {
      root.refresh(true)
      return "ok"
    }

    function status(): string {
      return JSON.stringify({
        state: root.fetchState,
        phase: root.pollPhase,
        message: root.message,
        prs: root.prCount,
        running: root.runningCount,
        worst: root.worstState,
        failureStreak: root.failureStreak,
        lastRequests: root.lastRequestCount,
        generatedAt: root.generatedAt,
        presenceActive: root.presenceActive,
        passColor: String(root.passColor),
        runColor: String(root.runColor)
      })
    }
  }
}
