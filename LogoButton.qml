import QtQuick
import qs.Commons
import qs.Ui

// A jump-out button whose icon is a brand mark rather than a glyph.
//
// qs.Ui.Button paints its icon as text, so it can only ever be one flat
// colour. Bitbucket, Jenkins and Jira are recognised by their marks far
// faster than by a generic glyph, so this mirrors Button's surface tokens
// (same fills, same border specs, same reserved-border trick) and swaps the
// glyph Text for an Image. Everything visual still comes from qs.Commons, so
// themes keep control of the button; only the icon is off the palette.
//
// If the SVG cannot be loaded the button falls back to `iconText`, so a
// missing or unreadable asset degrades to the old glyph instead of an
// unlabelled button.
BorderSurface {
  id: root

  property string text: ""
  // Bare mark name; the file is icons/<logo>.svg next to this component. A
  // relative url handed in by the call site would be resolved against this
  // file anyway, so name the mark and keep the path in one place.
  property string logo: ""
  property string iconText: ""

  property color foreground: Color.foreground
  property color background: "transparent"
  property color accent: Color.accent

  property string fontFamily: Style.font.family
  property real fontSize: Style.font.body
  property real iconSize: Style.font.icon
  property real horizontalPadding: Style.spacing.controlPaddingX
  property real verticalPadding: Style.spacing.controlPaddingY

  signal clicked()

  leftPadding: horizontalPadding
  rightPadding: horizontalPadding
  topPadding: verticalPadding
  bottomPadding: verticalPadding

  // Same contract as qs.Ui.Button: the keyboard cursor draws the hover state.
  property bool hasCursor: false
  readonly property bool hot: mouseArea.containsMouse || hasCursor
  readonly property var _hoverBorderSpec: Border.controlSpec("hover-cursor", root.foreground, root.accent)
  readonly property var _normalBorderSpec: Border.controlSpec("normal", root.foreground, root.accent)

  // Reserve the widest border any state paints, or the button grows a pixel
  // per side on hover and shoves its neighbours along the row.
  readonly property real _reservedTop: Math.max(Border.top(_hoverBorderSpec), Border.top(_normalBorderSpec))
  readonly property real _reservedRight: Math.max(Border.right(_hoverBorderSpec), Border.right(_normalBorderSpec))
  readonly property real _reservedBottom: Math.max(Border.bottom(_hoverBorderSpec), Border.bottom(_normalBorderSpec))
  readonly property real _reservedLeft: Math.max(Border.left(_hoverBorderSpec), Border.left(_normalBorderSpec))

  implicitWidth: row.implicitWidth + horizontalPadding * 2 + _reservedLeft + _reservedRight
  implicitHeight: row.implicitHeight + verticalPadding * 2 + _reservedTop + _reservedBottom
  radius: Style.cornerRadius

  color: mouseArea.pressed ? Style.pressedFillFor(root.foreground, root.accent)
    : hot                  ? Style.hoverFillFor(root.foreground, root.accent)
    : background
  borderSpec: hot ? _hoverBorderSpec : _normalBorderSpec

  Behavior on color { ColorAnimation { duration: 120 } }

  Row {
    id: row
    anchors.verticalCenter: parent.verticalCenter
    anchors.horizontalCenter: parent.horizontalCenter
    spacing: Style.spacing.controlGap

    Image {
      id: mark
      visible: root.logo !== "" && status !== Image.Error
      source: root.logo === "" ? "" : "icons/" + root.logo + ".svg"
      width: root.iconSize
      height: root.iconSize
      fillMode: Image.PreserveAspectFit
      // Decode at physical pixels, or the mark is a blurry upscale on HiDPI.
      sourceSize.width: width * Screen.devicePixelRatio
      sourceSize.height: height * Screen.devicePixelRatio
      // Synchronous: these are a few hundred bytes off local disk, and an
      // async load would pop the row wider a frame after it is drawn.
      asynchronous: false
      anchors.verticalCenter: parent.verticalCenter
    }

    Text {
      textFormat: Text.PlainText
      visible: !mark.visible && root.iconText !== ""
      text: root.iconText
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: root.iconSize
      anchors.verticalCenter: parent.verticalCenter
    }

    Text {
      textFormat: Text.PlainText
      visible: root.text !== ""
      text: root.text
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: root.fontSize
      anchors.verticalCenter: parent.verticalCenter
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: root.clicked()
  }
}
