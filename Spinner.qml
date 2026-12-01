import QtQuick
import qs.Commons
import "Model.js" as Model

// The glyph a building PR row wears (PrRow.qml stateIcon), spinning the same
// way, so "refreshing" and "building" read as the same kind of in-progress.
// Animates only while visible: a hidden spinner should cost nothing.
Text {
  id: spinner

  text: Model.GLYPH.running
  font.family: Style.font.family
  transformOrigin: Item.Center

  RotationAnimation on rotation {
    from: 0
    to: 360
    duration: 900
    loops: Animation.Infinite
    running: spinner.visible
  }
}
