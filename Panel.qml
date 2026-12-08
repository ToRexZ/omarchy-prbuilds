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

  // Search by ticket or PR number. `/` opens the line; a digit or `#` opens it
  // already holding that character, since a number is the common case.
  property bool searching: false
  property string query: ""
  readonly property var rows: Model.filterRows(Model.buildRows(prs, groupBy), query)
  readonly property int matchCount: {
    var n = 0
    for (var i = 0; i < rows.length; i++) if (rows[i].type === "pr") n++
    return n
  }

  // Keyboard cursor: j/k (arrows too) move it, Enter/Space expand the row under
  // it. (No g/G jumps: g opens Bitbucket.) It holds a PR id so a poll that reorders the list
  // leaves it on the same PR. When its PR is not on screen it falls back to the
  // first match while searching (so Enter opens that), and to nothing otherwise.
  property int cursorId: -1
  readonly property var rowIds: Model.prIds(rows)
  readonly property int cursorShown: rowIds.indexOf(cursorId) >= 0 ? cursorId
    : (query.trim() !== "" && rowIds.length ? rowIds[0] : -1)

  // Which of the cursor row's buttons h/l are on, as an index into its
  // `actions`; -1 for none. Anything that moves the cursor or folds the row
  // drops it, so Enter never presses a button on a row you have left.
  property int actionIndex: -1

  // Resets of query reach the search line; its edits come back through onTextChanged.
  // A new query puts the cursor back on its first match.
  onQueryChanged: {
    if (filterInput.text !== query) filterInput.text = query
    cursorId = -1
    actionIndex = -1
  }

  function moveCursor(delta) {
    cursorId = Model.stepCursor(rowIds, cursorShown, delta)
    actionIndex = -1
    revealCursor()
  }


  function activateCursor() {
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].type !== "pr" || rows[i].pr.id !== cursorShown) continue
      cursorId = cursorShown
      actionIndex = -1
      toggleRow(rows[i].pr)
      revealCursor()
      return
    }
  }

  // The PrRow under the cursor, or null.
  function cursorRow() {
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].type !== "pr" || rows[i].pr.id !== cursorShown) continue
      var item = rowRepeater.itemAt(i)
      return item ? item.row : null
    }
    return null
  }

  // l: unfold the row, then step through its buttons. h: back through the
  // buttons, then fold the row. Like opening and closing a node in a tree.
  function moveAction(dx) {
    var row = cursorRow()
    if (!row) return
    var unfolded = expandedId === cursorShown
    if (dx > 0) {
      if (!unfolded) { activateCursor(); return }
      actionIndex = Model.stepAction(row.actions.length, actionIndex, 1)
    } else if (actionIndex >= 0) {
      actionIndex = Model.stepAction(row.actions.length, actionIndex, -1)
    } else if (unfolded) {
      activateCursor()
    }
  }

  // Enter/Space: the picked button if there is one, else fold/unfold the row.
  function pressCursor() {
    var row = cursorRow()
    if (row && actionIndex >= 0 && actionIndex < row.actions.length)
      pressAction(row.actions[actionIndex])
    else
      activateCursor()
  }

  // A link handed to the browser closes the panel, the way a launcher does:
  // the page is what you wanted to look at next.
  function pressAction(name) {
    var row = cursorRow()
    if (row && row.runAction(name)) close()
  }

  // Scrolls just enough to show the cursor row, plus its group heading when it
  // is the first row of a group. Deferred a tick: an expansion that was just
  // toggled has not been laid out yet, so its height would still be the old one.
  function revealCursor() {
    Qt.callLater(function () {
      for (var i = 0; i < root.rows.length; i++) {
        if (root.rows[i].type !== "pr" || root.rows[i].pr.id !== root.cursorShown) continue
        var item = rowRepeater.itemAt(i)
        if (!item) return
        var top = item.y
        var bottom = item.y + item.height
        // The first row brings the header and search line back into view too.
        if (root.cursorShown === root.rowIds[0]) top = 0
        else if (i > 0 && root.rows[i - 1].type === "group" && rowRepeater.itemAt(i - 1))
          top = rowRepeater.itemAt(i - 1).y
        var view = panelFlick.height
        var maxY = Math.max(0, panelFlick.contentHeight - view)
        if (top < panelFlick.contentY) panelFlick.contentY = Math.max(0, top)
        else if (bottom > panelFlick.contentY + view)
          panelFlick.contentY = Math.min(maxY, Math.min(top, bottom - view))
        return
      }
    })
  }

  function startSearch(seed) {
    query = seed
    searching = true
    Qt.callLater(function () { filterInput.forceActiveFocus() })
  }

  // Enter in the search line: leave the search on the highlighted match, with
  // its row unfolded, so g/b/t act on it straight away. Staying in the search
  // instead would turn the next letter into part of the query.
  function acceptSearch() {
    var id = cursorShown
    endSearch()
    if (id !== -1 && expandedId !== id) activateCursor()
  }

  // Leaving the search keeps the cursor on the PR it found, so typing a number,
  // Esc, then g/b/t opens that PR's page.
  function endSearch() {
    var keep = cursorShown
    searching = false
    query = ""
    cursorId = keep
    revealCursor()
    Qt.callLater(function () { keyCatcher.forceActiveFocus() })
  }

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
    // A search is a question about this visit; reopening starts unfiltered.
    searching = false
    query = ""
    cursorId = -1
    actionIndex = -1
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
    // The panel re-focuses this whenever it regains the keyboard, so it has to
    // follow the search line or a refocus would strand the typed query.
    focusTarget: root.searching ? filterInput : keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(root.panelWidth))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(620))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // PanelKeyCatcher takes keys before its descendants, so while the search
      // line is open it must stand aside or it would eat j/k/h/l/x and Esc.
      blocked: root.searching

      onCloseRequested: root.close()
      onTabRequested: function (d) { root.switchPanel(d) }
      // j/k and the arrows move between rows (dy); h/l and left/right move
      // through the cursor row's buttons (dx).
      onMoveRequested: function (dx, dy) {
        if (dy !== 0) root.moveCursor(dy)
        else if (dx !== 0) root.moveAction(dx)
      }
      onActivateRequested: root.pressCursor()
      onTextKey: function (t) {
        var s = String(t)
        var action = Model.actionForKey(s)
        if (action !== "") root.pressAction(action)
        else if (s.toLowerCase() === "r" && root.service) root.service.refresh(true)
        else if (s === "/") root.startSearch("")
        else if (s === "#" || /^[0-9]$/.test(s)) root.startSearch(s)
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

          // --- search ---------------------------------------------------------
          // Only there while searching: an always-on empty field would cost a
          // line on every open for something used now and then.
          Item {
            x: Style.space(8)
            width: parent.width - Style.space(16)
            visible: root.searching
            implicitHeight: Math.max(searchGlyph.implicitHeight, filterInput.implicitHeight,
                                     matchLabel.implicitHeight)

            Text {
              id: searchGlyph
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              text: Model.GLYPH.search
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.body
            }

            Text {
              id: matchLabel
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: root.query.trim() === "" ? qsTr("↑↓ move · Enter picks · Esc leaves")
                  : (root.matchCount === 1 ? qsTr("1 match · Enter picks")
                                           : qsTr("%1 matches · Enter picks").arg(root.matchCount))
              color: root.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            FilterInput {
              id: filterInput
              anchors.left: searchGlyph.right
              anchors.leftMargin: Style.space(10)
              anchors.right: matchLabel.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              keyHandler: searchKeys
              color: root.fg
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              onTextChanged: if (text !== root.query) root.query = text
            }

            Text {
              anchors.fill: filterInput
              verticalAlignment: Text.AlignVCenter
              visible: filterInput.text === "" && !filterInput.preeditText
              textFormat: Text.PlainText
              text: qsTr("Ticket or PR number…")
              color: root.dim
              elide: Text.ElideRight
              font.family: Style.font.family
              font.pixelSize: Style.font.body
            }

            // Sees every key before the search line; what it leaves unaccepted
            // is typed. Esc clears and hands the keyboard back, so a second Esc
            // closes the panel as usual.
            Item {
              id: searchKeys
              Keys.onPressed: function (event) {
                if (event.key === Qt.Key_Escape) {
                  root.endSearch(); event.accepted = true
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  root.acceptSearch(); event.accepted = true
                } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Up
                           || ((event.modifiers & Qt.ControlModifier)
                               && (event.key === Qt.Key_J || event.key === Qt.Key_K))) {
                  // Plain j/k are letters of the query here, so the list moves
                  // on the arrows and on Ctrl+j/k instead.
                  root.moveCursor(event.key === Qt.Key_Down || event.key === Qt.Key_J ? 1 : -1)
                  event.accepted = true
                } else if (event.key === Qt.Key_Backspace && root.query === "") {
                  root.endSearch(); event.accepted = true
                } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab
                           || event.text === "/") {
                  // `/` is what opened the line; pressed again it must not
                  // become part of a query no ticket or PR number contains.
                  event.accepted = true
                }
              }
            }
          }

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
            id: rowRepeater
            model: root.rows

            delegate: Item {
              required property var modelData
              // Lets the panel press the cursor row's buttons from the keyboard.
              property alias row: prrow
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
                cursor: modelData.type === "pr" && root.cursorShown === modelData.pr.id
                detail: (modelData.type === "pr"
                         && root.detailById[modelData.pr.id] !== undefined)
                      ? root.detailById[modelData.pr.id] : null
                // Read straight off the service rather than mirrored into a
                // map: exactly one row is ever watched, and a copy here could
                // only ever be a staler version of the same object.
                progress: (modelData.type === "pr" && root.service
                           && root.service.progressForPr === modelData.pr.id)
                        ? root.service.progressData : null
                // A click moves the cursor too, so j/k carry on from there.
                actionCursor: modelData.type === "pr" && root.cursorShown === modelData.pr.id
                            ? root.actionIndex : -1
                onToggleRequested: if (modelData.type === "pr") {
                  root.cursorId = modelData.pr.id
                  root.actionIndex = -1
                  root.toggleRow(modelData.pr)
                }
              }
            }
          }

          Text {
            x: Style.space(8)
            width: parent.width - Style.space(16)
            visible: root.query.trim() !== "" && root.matchCount === 0 && root.prCount > 0
            textFormat: Text.PlainText
            text: qsTr("No open pull request matches %1.").arg(root.query.trim())
            color: root.dim
            wrapMode: Text.WordWrap
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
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
              text: root.refreshing ? "  " + qsTr("refreshing…")
                  : (root.searching ? qsTr("Enter picks the match  ·  Esc leaves search")
                                    : qsTr("j/k move  ·  h/l buttons  ·  g b t open  ·  r refresh  ·  / or a number to search"))
            }
          }
        }
      }
    }
  }
}
