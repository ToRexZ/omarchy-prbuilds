import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "Model.js" as Model

// One pull request: a collapsed entry carrying the full title, and an inline
// expansion with the distilled failure cause and the jump-out buttons.
//
// A stacked pull request (one whose destination is another open PR's source
// branch) is drawn indented under its parent with a connector, because that
// dependency is invisible in Bitbucket's own list view.
Item {
  id: row

  property var pr: null
  property var service: null
  property string jiraSite: ""
  property bool expanded: false
  property bool cursor: false
  property double panelNow: 0
  property var detail: null
  // Live container/step progress while a build runs; null when nothing is
  // being watched. Read straight off the service by the panel.
  property var progress: null
  property int depth: 0
  property bool last: true
  property bool parentFailing: false
  property string parentKey: ""

  // Two-step arm rather than a modal: a stray click costs nothing and expires
  // on its own, while a real rebuild still needs a deliberate second click.
  property bool rebuildArmed: false
  readonly property string rebuildPhase:
    service ? service.rebuildPhase(pr ? pr.id : -1) : ""
  readonly property bool rebuildAllowed:
    service && String(service.setting("allowRebuild", true)) !== "false"

  // Only offered once Jenkins actually turned out to be unreachable, and only
  // when a connection name is configured.
  readonly property bool vpnOffered: !!detail && detail.state === "unreachable"
    && !!service && String(service.setting("vpnConnection", "")) !== ""

  // The buttons in drawing order; their visibility and the keyboard both read
  // this. actionCursor is the panel's h/l position among them, -1 for none.
  readonly property var actions: Model.rowActions(pr,
    { jiraSite: jiraSite, rebuildAllowed: rebuildAllowed, vpnOffered: vpnOffered })
  property int actionCursor: -1
  readonly property string cursorAction:
    actionCursor >= 0 && actionCursor < actions.length ? actions[actionCursor] : ""

  // Presses a button by name, for the mouse and the keyboard alike. Returns
  // true when it handed a link to the browser, so the panel can step aside.
  function runAction(name) {
    if (!pr || actions.indexOf(name) < 0) return false
    switch (name) {
      case "bitbucket":
        Quickshell.execDetached(["xdg-open", String(pr.url)]); return true
      case "jenkins":
        Quickshell.execDetached(["xdg-open", String(pr.buildUrl)]); return true
      case "jira":
        Quickshell.execDetached(["xdg-open", Model.jiraUrl(jiraSite, jiraKey)]); return true
      case "rebuild":
        // The only action that writes anywhere: the first press arms it for
        // four seconds, only the second queues a build.
        if (!service || rebuildPhase === "queueing" || rebuildPhase === "queued") return false
        if (!rebuildArmed) { rebuildArmed = true; armTimer.restart(); return false }
        rebuildArmed = false
        armTimer.stop()
        service.requestRebuild(pr)
        return false
      case "vpn":
        if (!service) return false
        service.pendingDetailPr = pr.id
        service.connectVpn()
        return false
    }
    return false
  }

  signal toggleRequested()

  readonly property color fg: Color.popups.text
  readonly property color dim: Qt.darker(fg, 1.6)
  readonly property string jiraKey: pr ? Model.jiraKey(pr.branch) : ""
  // Bitbucket's own "#1448" form: what titles, comments and the web UI use, so
  // a reference like "supersedes #1448" can be matched against the list.
  readonly property string prNumber: pr && pr.id !== undefined ? "#" + pr.id : ""
  readonly property string buildState: pr ? String(pr.buildState || "") : ""
  readonly property bool isDraft: pr ? pr.draft === true : false
  readonly property int approvals: pr ? (pr.approvals || 0) : 0
  readonly property int changesRequested: pr ? (pr.changesRequested || 0) : 0
  // -1 means the count was never fetched (the comment call failed); that is
  // different from 0, and showing "0 unresolved" when we do not know would be
  // a lie, so the badge simply stays hidden.
  readonly property int unresolved: pr && pr.unresolved !== undefined ? pr.unresolved : -1
  readonly property int commentThreads: pr && pr.commentThreads !== undefined ? pr.commentThreads : -1

  // The row already shows the key, and the conventional-commit prefix says
  // nothing the repo does not. Stripping both is what makes the full title fit.
  readonly property string cleanTitle: pr ? Model.stripTitle(pr.title, jiraKey) : ""

  readonly property real indent: Style.space(8) + depth * Style.space(20)

  readonly property color stateColor: {
    if (!service) return fg
    switch (buildState) {
      case "FAILED": return service.failColor
      case "INPROGRESS": return service.runColor
      case "SUCCESSFUL": return service.passColor
      case "STOPPED": return service.stoppedColor
      default: return Color.muted
    }
  }

  readonly property string stateGlyph: {
    switch (buildState) {
      case "FAILED": return Model.GLYPH.fail
      case "INPROGRESS": return Model.GLYPH.running
      case "SUCCESSFUL": return Model.GLYPH.pass
      case "STOPPED": return Model.GLYPH.stopped
      default: return Model.GLYPH.pr
    }
  }

  readonly property string timeText: {
    if (!pr || !service) return ""
    if (buildState === "INPROGRESS" && pr.buildStartedAt)
      return Model.formatElapsed(Model.elapsedMs(pr.buildStartedAt, service.nowMs))
    if (pr.buildUpdatedAt) return Model.relativeTime(pr.buildUpdatedAt, panelNow)
    return Model.relativeTime(pr.updatedAt, panelNow)
  }

  // Only a failed or aborted build has a log worth reading. A green build's
  // console is a large download that answers a question nobody asked.
  readonly property bool detailWorthFetching:
    buildState === "FAILED" || buildState === "STOPPED"

  implicitHeight: head.implicitHeight + (expanded ? expansion.implicitHeight + Style.space(6) : 0)
                  + Style.space(8)

  Rectangle {
    anchors.fill: parent
    radius: Style.cornerRadius
    color: row.cursor ? Util.alpha(row.fg, 0.10)
         : (hover.hovered ? Util.alpha(row.fg, 0.06) : "transparent")
  }

  // An armed button that is walked away from must not stay armed.
  Timer {
    id: armTimer
    interval: 4000
    repeat: false
    onTriggered: row.rebuildArmed = false
  }

  onExpandedChanged: if (!expanded) { rebuildArmed = false; armTimer.stop() }

  HoverHandler { id: hover }
  TapHandler { onTapped: row.toggleRequested() }

  // --- collapsed entry --------------------------------------------------------
  // Anchored rather than laid out in a Row: the title wraps, so its height is
  // not known up front and a Row would not give it the remaining width.
  Item {
    id: head
    anchors.top: parent.top
    anchors.topMargin: Style.space(4)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.leftMargin: row.indent
    anchors.rightMargin: Style.space(8)
    implicitHeight: Math.max(leftGroup.implicitHeight, titleText.implicitHeight,
                             timeLabel.implicitHeight)

    Row {
      id: leftGroup
      anchors.left: parent.left
      anchors.top: parent.top
      spacing: Style.space(6)

      Text {
        visible: row.depth > 0
        // Closes the branch on the last child, continues it otherwise.
        text: row.last ? "└─" : "├─"
        color: row.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      Text {
        id: stateIcon
        text: row.stateGlyph
        color: row.stateColor
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        transformOrigin: Item.Center

        // Same shape the shell uses for its own spinning icons
        // (Ui/Button.qml:172). Only runs while this PR is actually building, so
        // a settled list animates nothing.
        RotationAnimation on rotation {
          from: 0
          to: 360
          duration: 900
          loops: Animation.Infinite
          running: row.buildState === "INPROGRESS"
        }
      }

      Text {
        visible: row.jiraKey !== ""
        textFormat: Text.PlainText
        text: row.jiraKey
        color: Color.accent
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      // Always shown, dim, beside the key. Without a key it is the only
      // identifier, which replaces the old "PR-1448" fallback label.
      Text {
        visible: row.prNumber !== ""
        textFormat: Text.PlainText
        text: row.prNumber
        color: row.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.body
      }

      // Drafts are included but marked, so work in progress is never mistaken
      // for something waiting on review.
      Rectangle {
        visible: row.isDraft
        width: draftLabel.implicitWidth + Style.space(8)
        height: draftLabel.implicitHeight + Style.space(2)
        radius: Style.cornerRadius
        color: Util.alpha(row.fg, 0.12)
        anchors.verticalCenter: parent.verticalCenter
        Text {
          id: draftLabel
          anchors.centerIn: parent
          text: qsTr("draft")
          color: row.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      // Glyph and count are separate items with real spacing rather than one
      // concatenated string: these Nerd Font glyphs advance narrower than their
      // ink, so an appended digit renders on top of the glyph.
      Row {
        visible: row.approvals > 0
        spacing: Style.space(3)
        anchors.verticalCenter: parent.verticalCenter
        Text {
          text: Model.GLYPH.approve
          color: row.service ? row.service.passColor : row.fg
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
        Text {
          text: row.approvals
          color: row.service ? row.service.passColor : row.fg
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      // Glyph and count are separate items with real spacing rather than one
      // concatenated string: these Nerd Font glyphs advance narrower than their
      // ink, so an appended digit renders on top of the glyph.
      Row {
        visible: row.changesRequested > 0
        spacing: Style.space(3)
        anchors.verticalCenter: parent.verticalCenter
        // Yellow, not red: changes requested is someone asking for work, not a
        // broken build. Red stays reserved for the thing that is actually
        // failing, so the two do not compete for the same alarm.
        Text {
          text: Model.GLYPH.changes
          color: row.service ? row.service.runColor : row.fg
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
        Text {
          text: row.changesRequested
          color: row.service ? row.service.runColor : row.fg
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      // Glyph and count are separate items with real spacing rather than one
      // concatenated string: these Nerd Font glyphs advance narrower than their
      // ink, so an appended digit renders on top of the glyph.
      Row {
        // Both numbers: unresolved of total threads. Bitbucket resolves
        // threads, so "0/1" means the one conversation on this PR is settled.
        visible: row.commentThreads > 0
        spacing: Style.space(3)
        anchors.verticalCenter: parent.verticalCenter
        Text {
          text: Model.GLYPH.comment
          color: row.unresolved > 0 ? row.fg : row.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
        Text {
          text: row.unresolved + "/" + row.commentThreads
          color: row.unresolved > 0 ? row.fg : row.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }
      }
    }

    Text {
      id: timeLabel
      anchors.right: parent.right
      anchors.top: parent.top
      text: row.timeText
      color: row.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    Text {
      id: titleText
      anchors.left: leftGroup.right
      anchors.leftMargin: Style.space(8)
      anchors.right: timeLabel.left
      anchors.rightMargin: Style.space(10)
      anchors.top: parent.top
      text: row.cleanTitle
      color: row.isDraft ? row.dim : row.fg
      wrapMode: Text.WordWrap
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }
  }

  // --- expansion --------------------------------------------------------------
  Column {
    id: expansion
    visible: row.expanded
    anchors.top: head.bottom
    anchors.topMargin: Style.space(6)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.leftMargin: row.indent + Style.space(24)
    anchors.rightMargin: Style.space(8)
    spacing: Style.space(6)

    Text {
      width: parent.width
      visible: text !== ""
      text: {
        if (!row.detailWorthFetching) return row.pr ? String(row.pr.repoName || row.pr.repo || "") : ""
        if (!row.detail) return qsTr("Reading the Jenkins log…")
        if (row.detail.state === "ok") return String(row.detail.line || "")
        if (row.detail.state === "unreachable" && row.detail.log)
          return String(row.detail.line || "")
        return String(row.detail.message || "")
      }
      color: (row.detail && row.detail.state === "ok" && row.detail.matched)
           ? row.stateColor : row.dim
      wrapMode: Text.WordWrap
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    // --- a running build ----------------------------------------------------
    // Which step Jenkins is on, and — for the stage that builds the container
    // images — how far through them it is. Populated only while this row is
    // expanded on an open panel; the service stops polling when either stops
    // being true.

    Text {
      width: parent.width
      visible: row.buildState === "INPROGRESS"
      text: {
        if (!row.progress) {
          var err = row.service ? String(row.service.progressError || "") : ""
          return err !== "" ? err : qsTr("Asking Jenkins where it is…")
        }
        var stage = String(row.progress.stage || "")
        var step = row.progress.step || 0
        var steps = row.progress.stepTotal || 0
        if (step <= 0) return stage
        // No denominator when the previous build cannot supply one; "Step 4"
        // is still worth saying, "Step 4/4" every time would be a lie.
        var prefix = steps > 0 ? qsTr("Step %1/%2").arg(step).arg(steps)
                               : qsTr("Step %1").arg(step)
        return stage === "" ? prefix : prefix + " · " + stage
      }
      color: row.progress ? row.stateColor : row.dim
      wrapMode: Text.WordWrap
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    // The container bar appears only for a stage that actually builds
    // containers. Every other step just shows its name above.
    Column {
      width: parent.width
      visible: row.buildState === "INPROGRESS" && row.progress
               && row.progress.hasBlock === true
      spacing: Style.space(4)

      Row {
        spacing: Style.space(6)

        Text {
          text: row.progress
              ? qsTr("%1/%2 containers · %3%")
                  .arg(row.progress.done).arg(row.progress.total).arg(row.progress.percent)
              : ""
          color: row.dim
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }

        // The pipeline's own bar counts a failed container as completed, so
        // without this a build with five dead containers reads as a healthy
        // 98% and the panel would be the thing hiding it.
        Text {
          visible: row.progress && row.progress.failedCount > 0
          text: row.progress
              ? qsTr("· %1 failed").arg(row.progress.failedCount) : ""
          color: row.service ? row.service.failColor : row.fg
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      Rectangle {
        width: parent.width
        height: Style.space(4)
        radius: height / 2
        color: Util.alpha(row.fg, 0.12)

        Rectangle {
          height: parent.height
          radius: parent.radius
          width: parent.width * (row.progress ? row.progress.percent : 0) / 100
          color: row.service ? row.service.runColor : row.fg
          // Containers land in bursts; without this the bar jumps.
          Behavior on width { NumberAnimation { duration: 250 } }
        }
      }
    }

    // Near the end the useful question stops being "how many" and becomes
    // "which, and is it stuck". Only shown when the block accounted for every
    // container still outstanding: naming a subset would read as the full list.
    Column {
      id: waitList
      width: parent.width
      visible: row.buildState === "INPROGRESS" && row.progress
               && row.progress.namesComplete === true
               && row.progress.remaining <= 3
      spacing: Style.space(2)

      readonly property string repoKey:
        row.pr ? String(row.pr.repoName || row.pr.repo || "") : ""

      Text {
        text: qsTr("waiting on")
        color: row.dim
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Repeater {
        model: (row.progress && row.progress.outstanding) ? row.progress.outstanding : []

        delegate: Item {
          id: entry
          width: waitList.width
          height: Math.max(nameText.implicitHeight, times.implicitHeight)

          // -1 when there is under two builds of history for this container.
          readonly property int avgSecs: row.service
            ? row.service.averageSeconds(waitList.repoKey, String(modelData.name))
            : -1

          Row {
            id: times
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(10)

            Text {
              // This container's own elapsed time, straight off its line —
              // not the build's. One container wedged for an hour next to one
              // that started a minute ago must not read the same.
              text: Model.formatElapsed((modelData.seconds || 0) * 1000)
              color: row.service ? row.service.runColor : row.fg
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            Text {
              // Blank rather than a placeholder: an empty column says "no
              // history yet" without pretending one build is an average.
              text: entry.avgSecs > 0
                  ? qsTr("avg ") + Model.formatElapsed(entry.avgSecs * 1000) : ""
              color: row.dim
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
          }

          Text {
            id: nameText
            anchors.left: parent.left
            anchors.right: times.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            text: String(modelData.name)
            color: row.fg
            elide: Text.ElideRight
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }
      }
    }

    // Recognised nothing: show the tail so the row still hands over something
    // real rather than only admitting defeat.
    Text {
      width: parent.width
      visible: row.detail && row.detail.matched === false
               && row.detail.tail && row.detail.tail.length > 0
      text: row.detail && row.detail.tail ? row.detail.tail.join("\n") : ""
      color: row.dim
      wrapMode: Text.NoWrap
      elide: Text.ElideRight
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    Text {
      visible: row.detail && row.detail.cached === true
      text: qsTr("cached · ") + (row.detail ? Model.relativeTime(row.detail.cachedAt, row.panelNow) : "")
      color: row.dim
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    // Retrying a child stacked on a failing parent normally just reproduces the
    // parent's failure, so say so before the button is reached.
    Text {
      width: parent.width
      visible: row.parentFailing
      text: qsTr("Stacked on ") + row.parentKey + qsTr(", which is also failing — rebuild that first.")
      color: row.dim
      wrapMode: Text.WordWrap
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    Text {
      width: parent.width
      visible: row.rebuildPhase === "error"
      text: row.service ? row.service.rebuildNote(row.pr ? row.pr.id : -1) : ""
      color: row.service ? row.service.failColor : row.dim
      wrapMode: Text.WordWrap
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }

    Row {
      spacing: Style.space(8)

      // The three jump-outs wear their service's brand mark: at a glance the
      // colour says where the click lands, which a one-colour glyph cannot.
      // The glyphs stay on as `iconText` fallbacks if an SVG will not load.
      LogoButton {
        logo: "bitbucket"
        iconText: "\ue703"
        text: qsTr("Pull request")
        visible: row.actions.indexOf("bitbucket") >= 0
        hasCursor: row.cursorAction === "bitbucket"
        onClicked: row.runAction("bitbucket")
      }

      LogoButton {
        logo: "jenkins"
        iconText: "\ue767"
        text: qsTr("Jenkins build")
        visible: row.actions.indexOf("jenkins") >= 0
        hasCursor: row.cursorAction === "jenkins"
        onClicked: row.runAction("jenkins")
      }

      LogoButton {
        logo: "jira"
        iconText: "\udb81\udf71"
        text: row.jiraKey
        visible: row.actions.indexOf("jira") >= 0
        hasCursor: row.cursorAction === "jira"
        onClicked: row.runAction("jira")
      }

      // The only control here that writes anywhere. Reads Rebuild, arms to
      // Confirm? for four seconds, and only the second click queues a build.
      Button {
        id: rebuildButton
        bordered: true
        visible: row.actions.indexOf("rebuild") >= 0
        hasCursor: row.cursorAction === "rebuild"
        enabled: row.rebuildPhase !== "queueing" && row.rebuildPhase !== "queued"
        iconText: "\uf021"
        text: row.rebuildPhase === "queueing" ? qsTr("Queueing…")
            : row.rebuildPhase === "queued" ? qsTr("Queued")
            : row.rebuildPhase === "error" ? qsTr("Retry rebuild")
            : row.rebuildArmed ? qsTr("Confirm?") : qsTr("Rebuild")
        accent: row.rebuildArmed && row.service ? row.service.runColor : Color.accent
        onClicked: row.runAction("rebuild")
      }

      // Only offered once Jenkins actually turned out to be unreachable, and
      // only when a connection name is configured.
      Button {
        bordered: true
        iconText: "\uf023"
        text: row.service && row.service.vpnBusy ? qsTr("Connecting…")
            : (row.service && row.service.vpnError !== "" ? row.service.vpnError
                                                          : qsTr("Connect VPN"))
        visible: row.actions.indexOf("vpn") >= 0
        hasCursor: row.cursorAction === "vpn"
        onClicked: row.runAction("vpn")
      }
    }

    // Says what the keyboard can do here, only on the row the keyboard is on.
    Text {
      width: parent.width
      visible: row.cursor && row.actions.length > 0
      textFormat: Text.PlainText
      text: {
        var bits = [qsTr("h/l pick · Enter press")]
        if (row.actions.indexOf("bitbucket") >= 0) bits.push(qsTr("p Bitbucket"))
        if (row.actions.indexOf("jenkins") >= 0) bits.push(qsTr("b Jenkins"))
        if (row.actions.indexOf("jira") >= 0) bits.push(qsTr("t Jira"))
        return bits.join("   ")
      }
      color: row.dim
      wrapMode: Text.WordWrap
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
  }
}
