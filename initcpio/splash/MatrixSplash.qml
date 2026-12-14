import QtQuick
import "mx/Story.js" as Story

// The Plymouth design of Enter the Matrix, drawn over Omarchy's boot splash
// from the same PNGs and the same frame table. Every size is a fraction of the
// screen, as the Plymouth script had it. Keys, clicks and the unlock itself
// stay Omarchy's: this only draws.
Rectangle {
  id: mx

  required property var shell
  color: "#000000"
  // Only while this theme is current: the splash colors are the current
  // theme's. Without the box there is no prompt to see. Otherwise Omarchy's
  // screen shows, untouched.
  readonly property bool themed: ["background", "foreground", "accent", "error"]
    .every(name => String(shell.colors[name]).toLowerCase() === Story.theme[name])
  visible: themed && probe.status === Image.Ready

  readonly property real dpr: Screen.devicePixelRatio
  readonly property real cell: width * 0.32 / 21
  readonly property real lineH: Math.round(cell * 1.8977)
  readonly property real boxW: Math.round(width * 0.3)
  readonly property real boxH: Math.round(boxW * 0.3588)
  readonly property real boxX: Math.round((width - boxW) / 2)
  // Omarchy's Plymouth put its field 40 device px under the centred 523 px logo.
  readonly property real boxY: Math.round(height / 2 + (523 / 2 + 40) / dpr - height * 0.2)
  readonly property real dot: boxW * 0.04241
  readonly property real rowX: boxX + Math.round((boxW - 21 * dot) / 2)
  readonly property real rowY: boxY + Math.round(boxH * 0.552795)
  readonly property real rowH: Math.round(boxH * 0.099551 * 2.5165)
  readonly property color green: "#b4e3c8"

  readonly property bool asking: shell.phase === "password"
  readonly property bool verifying: shell.phase === "progress" && !unlocked
  property bool unlocked: false
  property bool denied: false
  property bool barOn: false
  readonly property int typed: Math.min(21, [...shell.password.text].length)
  // While the password is checked the field is already empty: keep its dots.
  property int lastTyped: 0
  onTypedChanged: if (asking && typed > 0) {
    lastTyped = typed
    denied = false
  }
  onAskingChanged: if (asking) {
    unlocked = false
    barOn = false
  }

  Connections {
    target: mx.shell
    function onMatrixGrantedChanged() {
      mx.unlocked = true
      grantedFor.restart()
    }
  }
  Connections {
    target: mx.shell.password
    function onFailedChanged() {
      if (!mx.shell.password.failed) return
      mx.denied = true
      mx.lastTyped = 0
      deniedFor.restart()
    }
  }
  Timer { id: deniedFor; interval: 1500; onTriggered: mx.denied = false }
  Timer { id: grantedFor; interval: 600; onTriggered: mx.barOn = true }

  // The one font the boot image carries. There is no fontconfig to find it by
  // name.
  FontLoader {
    id: mono
    source: "file:///usr/share/fonts/noto/NotoSansMono-Regular.ttf"
  }

  Image {
    id: probe
    visible: false
    source: Qt.resolvedUrl("mx/box-key.png")
  }

  // The typed lines. "Knock, knock, Neo." holds while the prompt is up. The
  // splash ends about a second after the unlock, so the lines after it are
  // typed at once, one frame a key.
  property int step: 0
  property int frame: 0
  Timer {
    interval: 20
    repeat: true
    running: mx.step < Story.steps.length - 1
    onTriggered: {
      if (mx.unlocked && mx.step < Story.after) {
        mx.step = Story.after
        mx.frame = 0
        return
      }
      if (mx.step === Story.gate && !mx.unlocked) return
      if (++mx.frame < (mx.unlocked ? 1 : Story.steps[mx.step][2])) return
      mx.frame = 0
      mx.step++
    }
  }
  readonly property int line: Story.steps[step][0]
  readonly property int shown: Story.steps[step][1]

  Repeater {
    model: [{ name: "lineglow", alpha: 0.85 }, { name: "line", alpha: 1 }]
    Item {
      required property var modelData
      x: Math.round(mx.width * 0.055)
      y: Math.round(mx.height * 0.085)
      width: Math.round(mx.shown * mx.cell)
      height: mx.lineH
      clip: true
      visible: mx.shown > 0
      Image {
        source: Qt.resolvedUrl("mx/" + modelData.name + "-boot-" + mx.line + ".png")
        width: Math.round(Story.chars[mx.line] * mx.cell)
        height: mx.lineH
        opacity: modelData.alpha
      }
    }
  }

  Item {
    anchors.fill: parent
    // Nothing to type into until the disk asks.
    visible: mx.shell.phase !== "splash"

    Image {
      x: mx.boxX
      y: mx.boxY
      width: mx.boxW
      height: mx.boxH
      source: Qt.resolvedUrl("mx/box-" + (mx.denied ? "denied" : mx.barOn ? "bar" : mx.unlocked ? "granted" : "key") + ".png")
    }

    // Typed characters, pulsing while the disk checks them.
    Item {
      x: mx.rowX + Math.round((21 - count) / 2 * mx.dot)
      y: mx.rowY
      width: Math.round(count * mx.dot)
      height: mx.rowH
      clip: true
      readonly property int count: mx.asking ? mx.typed : mx.verifying ? mx.lastTyped : 0
      visible: count > 0 && !mx.denied && !(mx.asking && mx.shell.password.revealed)
      Image {
        source: Qt.resolvedUrl("mx/keydots.png")
        width: Math.round(21 * mx.dot)
        height: mx.rowH
      }
      SequentialAnimation on opacity {
        running: mx.verifying
        loops: Animation.Infinite
        alwaysRunToEnd: true
        NumberAnimation { to: 0.3; duration: 350 }
        NumberAnimation { to: 1; duration: 350 }
      }
    }

    // Tab still shows the password, as in Omarchy's own field.
    Text {
      x: mx.rowX
      y: mx.rowY
      width: Math.round(21 * mx.dot)
      height: mx.rowH
      visible: mx.asking && mx.shell.password.revealed
      text: mx.shell.password.text
      textFormat: Text.PlainText
      elide: Text.ElideLeft
      horizontalAlignment: Text.AlignHCenter
      verticalAlignment: Text.AlignVCenter
      font.family: mono.name
      font.pixelSize: Math.round(mx.rowH * 0.7)
      color: "#b2dde5"
    }

    // The progress track and its percentage, fed by the splash's own progress.
    Item {
      visible: mx.barOn && !mx.denied
      readonly property int percent: Math.round(Math.min(1, mx.shell.progress) * 100)
      Image {
        x: mx.rowX; y: mx.rowY; width: Math.round(16 * mx.dot); height: mx.rowH
        opacity: 0.25
        source: Qt.resolvedUrl("mx/bar.png")
      }
      Item {
        x: mx.rowX; y: mx.rowY; height: mx.rowH; clip: true
        width: Math.round(Math.floor(parent.percent * 16 / 100) * mx.dot)
        Image { width: Math.round(16 * mx.dot); height: mx.rowH; source: Qt.resolvedUrl("mx/bar.png") }
      }
      Repeater {
        model: 4
        Item {
          required property int index
          readonly property int p: parent.percent
          // Cells of digits.png: 0-9, then % (10) and space (11).
          readonly property int glyph: index === 3 ? 10
            : index === 2 ? p % 10
            : index === 1 ? (p >= 10 ? Math.floor(p / 10) % 10 : 11)
            : (p >= 100 ? 1 : 11)
          x: mx.rowX + Math.round((17 + index) * mx.dot)
          y: mx.rowY
          width: Math.round(mx.dot)
          height: mx.rowH
          clip: true
          Image {
            x: -Math.round(parent.glyph * mx.dot)
            width: Math.round(12 * mx.dot)
            height: mx.rowH
            source: Qt.resolvedUrl("mx/digits.png")
          }
        }
      }
    }
  }

  // A boot hook's message, such as a snapshot restore's.
  Text {
    x: (parent.width - width) / 2
    y: mx.boxY + mx.boxH + 24
    width: Math.min(implicitWidth, parent.width - 80)
    text: mx.shell.message ?? ""
    textFormat: Text.PlainText
    elide: Text.ElideRight
    font.family: mono.name
    font.pixelSize: 16
    color: mx.green
  }

  // The keyboard layout, where Omarchy's switch sits: a click passes through
  // to it, and Shift+Tab switches too.
  Text {
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.margins: 32
    visible: mx.asking && mx.shell.layouts.count > 1
    text: "[ " + mx.shell.layouts.label + " ]"
    textFormat: Text.PlainText
    font.family: mono.name
    font.pixelSize: 16
    color: mx.green
  }

  Image {
    anchors.fill: parent
    source: Qt.resolvedUrl("mx/crt-vignette.png")
    opacity: 0.08
  }
}
