import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "vhr.prbuilds"

  // No IpcHandler here. This panel is instantiated once per monitor, so a
  // handler would register N times on one target and the shell would warn and
  // drop all but the first. The singleton service owns the IPC target instead,
  // and `omarchy-shell shell toggle` already routes to the right monitor's bar
  // widget through Bar.findPanelWidget.
  ipcTarget: ""
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  property var service: null

  // The bar tracks the widget mounted in its slot, not this nested panel, so
  // popout coordination has to identify as that widget.
  readonly property var barIdentity: hostWidget || root

  // The panel draws on the POPUP CARD, so it takes the popup surface's text
  // token - not the bar's. bar.foreground is chosen against the bar, which on a
  // transparent bar means "against the wallpaper"; that is the wrong contrast
  // reference for a card, and a theme defining popups.text separately would be
  // ignored outright.
  readonly property color fg: Color.popups.text
  readonly property color dim: Qt.darker(fg, 1.6)

  readonly property string jiraSite: String(setting("jiraSite", ""))
  readonly property string groupBy: String(setting("groupBy", "target"))
  readonly property int panelWidth: {
    var v = parseInt(String(setting("panelWidth", 820)), 10)
    if (!isFinite(v)) v = 820
    return Math.max(360, Math.min(1400, v))
  }
  readonly property var prs: service ? service.prsRaw : []
  readonly property int prCount: prs ? prs.length : 0
  readonly property bool refreshing: !!service && service.loading

  readonly property var rows: Model.buildRows(prs, groupBy)

  property int expandedId: -1
  property var detailById: ({})

  // Relative timestamps would freeze whenever nothing is building, because the
  // service clock stops with the last running build. A slow tick while the
  // panel is open keeps "12m ago" honest without waking anything when closed.
  //
  // triggeredOnStart matters: the panel stays loaded while closed, so without
  // an immediate tick on open, panelNow still holds the moment it last closed,
  // and for the first 30s everything newer than that - the header included -
  // clamps to "just now".
  property int freshnessTick: 0
  Timer {
    interval: 30000
    repeat: true
    triggeredOnStart: true
    running: root.opened
    onTriggered: root.freshnessTick++
  }
  readonly property double panelNow: { freshnessTick; return Date.now() }

  Connections {
    target: root.service
    function onDetailReady(prId, detail) {
      var next = ({})
      for (var k in root.detailById) next[k] = root.detailById[k]
      next[prId] = detail
      root.detailById = next   // whole-object replace; QML does not notify on
    }                          // in-place mutation of a `var` map
  }

  function toggleRow(pr) {
    if (!pr) return
    if (expandedId === pr.id) {
      expandedId = -1
      if (service) service.stopProgress()
      return
    }
    expandedId = pr.id
    if (service && (pr.buildState === "FAILED" || pr.buildState === "STOPPED"))
      service.requestDetail(pr)
    // A running build is the only thing worth following live, and only for as
    // long as it is on screen. The watch is torn down again in
    // onOpenedChanged, so closing the panel stops the polling too.
    if (service) {
      if (pr.buildState === "INPROGRESS") service.watchProgress(pr)
      else service.stopProgress()
    }
  }

  onOpenedChanged: {
    if (!opened) {
      // Nobody is looking, so nothing should be polling Jenkins every 3s.
      if (service) service.stopProgress()
      return
    }
    expandedId = -1
    if (panelFlick) panelFlick.contentY = 0
    // Not an unconditional refresh: reopening the panel repeatedly would
    // otherwise hammer Bitbucket for data that is seconds old.
    if (service) service.refreshIfStale(30)
    Qt.callLater(function () { keyCatcher.forceActiveFocus() })
  }

  KeyboardPanel {
    id: panel

    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(root.panelWidth))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(620))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // Constantly false today: there is no inline editor yet. Written out
      // because PanelKeyCatcher takes keys before its descendants, so the day a
      // filter field lands this must become `filterField.inputFocused` or Esc
      // and the arrows will never reach it.
      blocked: false

      onCloseRequested: root.close()
      onTabRequested: function (d) { root.switchPanel(d) }
      onTextKey: function (t) {
        if (String(t).toLowerCase() === "r" && root.service) root.service.refresh(true)
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(10)

          // --- header ---------------------------------------------------------
          // Anchored rather than laid out in a Row with a computed spacer: the
          // spacer has to subtract the Row's own spacing too, and getting that
          // wrong pushes the right-hand text past the edge where it is clipped.
          Item {
            // PrRow insets its content by Style.space(8) on each side, so the
            // header has to match or it sits proud of every row - and the extra
            // 8px on the right is exactly where the scrollbar overlays, which
            // was clipping the last character off the timestamp. Column manages
            // y only, so x is ours to set.
            x: Style.space(8)
            width: parent.width - Style.space(16)
            implicitHeight: Math.max(title.implicitHeight, meta.implicitHeight)

            Text {
              id: title
              anchors.left: parent.left
              anchors.right: meta.left
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              text: Model.GLYPH.pr + "  " + qsTr("Pull requests")
              color: root.fg
              elide: Text.ElideRight
              font.family: Style.font.family
              font.pixelSize: Style.font.subtitle
            }

            Row {
              id: meta
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)

              Spinner {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.refreshing
                color: root.dim
                font.pixelSize: Style.font.caption
              }
  
              Text {
                anchors.verticalCenter: parent.verticalCenter
                color: root.dim
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                text: {
                  if (!root.service) return ""
                  var s = root.service
                  if (root.refreshing) return qsTr("refreshing…")
                  // "Stale" is the visible half of the never-discard rule: the
                  // data is real, it is just not current, and saying so is more
                  // useful than either hiding it or crying wolf in urgent red.
                  if (s.fetchState !== "ok" && s.prCount > 0)
                    return qsTr("stale · ") + Model.relativeTime(s.generatedAt, root.panelNow)
                  if (s.fetchState === "paused") return qsTr("paused while idle")
                  if (s.generatedAt) return Model.relativeTime(s.generatedAt, root.panelNow)
                  return ""
                }
              }
            }
          }

          PanelSeparator { width: parent.width }

          // --- states ---------------------------------------------------------
          Text {
            width: parent.width
            visible: root.service && root.service.fetchState === "unconfigured"
            text: qsTr("Not connected to Bitbucket.\nRun  prbuilds-auth setup  in a terminal.")
            color: root.dim
            wrapMode: Text.WordWrap
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            width: parent.width
            visible: root.service && root.service.fetchState === "keyring-unavailable"
            text: qsTr("The system keyring did not answer.\nCheck that gnome-keyring is running.")
            color: root.dim
            wrapMode: Text.WordWrap
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            width: parent.width
            visible: root.service && root.service.fetchState === "error"
                     && root.prCount === 0
            text: root.service ? root.service.message : ""
            color: root.dim
            wrapMode: Text.WordWrap
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            width: parent.width
            visible: root.service && root.service.healthy && root.prCount === 0
            text: qsTr("No open pull requests.")
            color: root.dim
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          // --- rows -----------------------------------------------------------
          // One flat model carrying both group headings and pull requests, so
          // the ordering, nesting and counts are decided in Model.buildRows
          // (which is unit-tested) rather than in a QML layout.
          Repeater {
            model: root.rows

            delegate: Item {
              required property var modelData
              width: column.width
              implicitHeight: modelData.type === "group"
                            ? heading.implicitHeight : prrow.implicitHeight

              Item {
                id: heading
                visible: modelData.type === "group"
                width: parent.width
                implicitHeight: visible
                  ? groupLabel.implicitHeight + Style.space(14) : 0

                Text {
                  id: groupLabel
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.bottom: parent.bottom
                  text: modelData.type === "group" ? modelData.label : ""
                  color: root.fg
                  font.family: Style.font.family
                  font.pixelSize: Style.font.bodySmall
                  font.bold: true
                }

                Text {
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(8)
                  anchors.baseline: groupLabel.baseline
                  text: modelData.type === "group" ? String(modelData.count) : ""
                  color: root.dim
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }
              }

              PrRow {
                id: prrow
                visible: modelData.type === "pr"
                width: parent.width
                pr: modelData.type === "pr" ? modelData.pr : null
                depth: modelData.type === "pr" ? modelData.depth : 0
                last: modelData.type === "pr" ? modelData.last : true
                parentFailing: modelData.type === "pr" && modelData.parentFailing === true
                parentKey: modelData.type === "pr" ? String(modelData.parentKey || "") : ""
                service: root.service
                jiraSite: root.jiraSite
                panelNow: root.panelNow
                expanded: modelData.type === "pr" && root.expandedId === modelData.pr.id
                detail: (modelData.type === "pr"
                         && root.detailById[modelData.pr.id] !== undefined)
                      ? root.detailById[modelData.pr.id] : null
                // Read straight off the service rather than mirrored into a
                // map: exactly one row is ever watched, and a copy here could
                // only ever be a staler version of the same object.
                progress: (modelData.type === "pr" && root.service
                           && root.service.progressForPr === modelData.pr.id)
                        ? root.service.progressData : null
                onToggleRequested: if (modelData.type === "pr") root.toggleRow(modelData.pr)
              }
            }
          }

          PanelSeparator { width: parent.width; visible: root.prCount > 0 }

          // --- footer ---------------------------------------------------------
          // Makes the polling state machine observable without reading a log.
          Row {
            x: Style.space(8)
            width: parent.width - Style.space(16)
            visible: !!root.service

            Text {
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              text: {
                if (!root.service) return ""
                var s = root.service
                var bits = [s.pollPhase]
                if (s.lastRequestCount > 0) bits.push(s.lastRequestCount + qsTr(" requests"))
                if (s.failureStreak > 0) bits.push(s.failureStreak + qsTr(" failures"))
                return bits.join("  ·  ") + "   ·   "
              }
            }

            // The hint itself answers the key press: a fetch takes several
            // seconds and usually changes nothing else on screen (304s all
            // round), so without this `r` reads as dead.
            Spinner {
              visible: root.refreshing
              color: root.dim
              font.pixelSize: Style.font.caption
            }

            Text {
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              text: root.refreshing ? "  " + qsTr("refreshing…") : qsTr("r to refresh")
            }
          }
        }
      }
    }
  }
}
