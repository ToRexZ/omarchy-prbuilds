import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "Model.js" as Model

// One instance per monitor. Holds no state and makes no requests: everything
// costly lives in the singleton service, which this resolves and reads.
BarWidget {
  id: root

  property var service: null

  // --- service resolution ---------------------------------------------------
  // serviceFor() reads a plain `var` map on the shell root that the plugin
  // facade never exposes as a property, so a BINDING through it is never
  // invalidated when the service lands a moment later, nor when rescanPlugins
  // destroys and recreates it. It has to be resolved imperatively and retried.
  function resolveService() {
    var s = (bar && bar.shell && typeof bar.shell.serviceFor === "function")
          ? bar.shell.serviceFor("vhr.prbuilds") : null
    if (s === service) return
    service = s
    pushSettings()
    injectPanel()
  }

  function pushSettings() {
    if (service && typeof service.adoptSettings === "function")
      service.adoptSettings(root.settings)
  }

  // injectPanel() too: the Loader can finish before the bar hands this widget
  // its PluginBarApi, and Panel's KeyboardPanel bails to Qt.point(margin, margin)
  // -- the screen's top-left corner -- whenever its `bar` is falsy. onLoaded
  // alone injects a null bar and never revisits it, so the panel opened in the
  // corner on whichever monitor lost that race. The built-in clock and weather
  // widgets re-inject here for the same reason.
  onBarChanged: { resolveService(); serviceRetry.restart(); injectPanel() }
  onSettingsChanged: { pushSettings(); injectPanel() }
  Component.onCompleted: { resolveService(); serviceRetry.restart() }

  Timer {
    id: serviceRetry
    interval: 250
    repeat: true
    running: false
    property int tries: 0
    onRunningChanged: if (running) tries = 0
    onTriggered: {
      root.resolveService()
      if (root.service) { stop(); return }
      // Ten seconds is long enough for startup and short enough that a
      // misconfigured `kinds`/`entryPoints` is obvious in the journal rather
      // than silently rendering nothing for ever.
      if (++tries > 40) {
        stop()
        console.warn("prbuilds: no service after 10s - check kinds/service in manifest.json")
      }
    }
  }

  // --- face -----------------------------------------------------------------

  readonly property string fetchState: service ? service.fetchState : "loading"
  readonly property var prs: service ? service.prsRaw : []
  readonly property int prCount: service ? service.prCount : 0

  readonly property var runningPr: service ? service.primaryRunning : null
  readonly property var failedPr: Model.primaryFailed(prs)

  readonly property string elapsedText: (service && runningPr && runningPr.buildStartedAt)
    ? Model.formatElapsed(Model.elapsedMs(runningPr.buildStartedAt, service.nowMs))
    : ""

  readonly property var face: Model.barFace({
    count: prCount,
    running: service ? service.runningCount : 0,
    failed: Model.countByState(prs, "FAILED"),
    passed: Model.countByState(prs, "SUCCESSFUL"),
    stopped: Model.countByState(prs, "STOPPED"),
    runningKey: runningPr ? Model.jiraKey(runningPr.branch) : "",
    failedKey: failedPr ? Model.jiraKey(failedPr.branch) : "",
    elapsedText: elapsedText,
    fetchState: fetchState
  })

  // Hide ONLY on a successful fetch that genuinely found nothing. An
  // unconfigured credential or a failed run must stay on the bar - collapsing
  // those into the same blank space hides exactly the states worth seeing.
  visible: !(service && service.emptyAndWell)

  readonly property color toneColor: {
    if (!service) return bar ? bar.barForeground : Color.foreground
    switch (face.tone) {
      case "fail": return service.failColor
      case "run": return service.runColor
      case "pass": return service.passColor
      case "stopped": return service.stoppedColor
      default: return bar ? bar.barForeground : Color.foreground
    }
  }

  // --- width -----------------------------------------------------------------
  // The label changes every second while a build runs, and 9m59s -> 10m00s
  // widens it by a digit, shoving every widget to the left of it. Reserve the
  // worst-case width for the duration of the run so nothing jitters, then fall
  // back to -1 (size to content) the moment it settles.
  TextMetrics {
    id: widthTemplate
    font.family: root.bar ? root.bar.fontFamily : Style.font.family
    font.pixelSize: Style.font.body
    text: Model.GLYPH.running + "  MMMM-8888  88m88s"
  }

  readonly property real reservedWidth:
    (service && service.runningCount > 0 && !vertical)
      ? Math.ceil(widthTemplate.width) + 2 * Style.space(9)
      : -1

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // BarIconButton would be the obvious base, but it pins labelVisible:false
    // and fixedWidth:slotSize, so it cannot grow to fit a Jira key and reports
    // labelWidth 0 - which drops the open-panel mark back to 55% of the slot.
    text: root.vertical
      ? root.face.glyph
      : (root.face.glyph + (root.face.label ? "  " + root.face.label : ""))
    foreground: root.toneColor
    // `active` colouring would override the state colour, which is the one
    // thing this widget exists to communicate.
    useActiveColor: false
    dimmed: root.face.dimmed
    fixedWidth: root.reservedWidth
    tooltipText: root.tooltip
    onPressed: function (buttonCode) {
      if (buttonCode === Qt.MiddleButton || buttonCode === Qt.RightButton) {
        if (root.service) root.service.refresh(true)
      } else {
        root.togglePanel()
      }
    }
  }

  // Lets the bar's open-panel mark track the text actually painted rather than
  // a fraction of whatever slot the widget happens to fill.
  readonly property real openPanelIndicatorWidth: button.labelWidth

  readonly property string tooltip: {
    if (!service) return "PR Builds"
    switch (service.fetchState) {
      case "unconfigured": return qsTr("PR Builds: not connected. Run prbuilds-auth setup.")
      case "keyring-unavailable": return qsTr("PR Builds: the keyring did not answer.")
      case "error": return qsTr("PR Builds: ") + service.message
      case "paused": return qsTr("PR Builds: paused while idle")
    }
    if (prCount === 0) return qsTr("PR Builds: no open pull requests")
    var bits = []
    var f = Model.countByState(prs, "FAILED")
    var r = service.runningCount
    var p = Model.countByState(prs, "SUCCESSFUL")
    var s = Model.countByState(prs, "STOPPED")
    if (f) bits.push(f + qsTr(" failed"))
    if (r) bits.push(r + qsTr(" running"))
    if (p) bits.push(p + qsTr(" passed"))
    if (s) bits.push(s + qsTr(" stopped"))
    return prCount + qsTr(" open") + (bits.length ? "  ·  " + bits.join(", ") : "")
  }

  // --- panel ----------------------------------------------------------------

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  function injectPanel() {
    var t = panelLoader.item
    if (!t) return
    if ("bar" in t) t.bar = root.bar
    if ("settings" in t) t.settings = root.settings
    if ("anchorItem" in t) t.anchorItem = button
    // The bar tracks the widget mounted in its slot - this root - not the
    // nested panel, so popout coordination has to identify as the widget.
    if ("hostWidget" in t) t.hostWidget = root
    if ("service" in t) t.service = root.service
  }

  // Shape contract for shell summon/hide/toggle routing: Bar.findPanelWidget
  // requires open/close/opened on the BAR-WIDGET root.
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  function open() { if (panelLoader.item) panelLoader.item.open() }
  function close() { if (panelLoader.item) panelLoader.item.close() }
  function togglePanel() { if (panelLoader.item) panelLoader.item.toggle() }
  readonly property bool popoutSwitchClosing:
    panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false
  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }
}
