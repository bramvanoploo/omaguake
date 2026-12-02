import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "i18n.js" as I18n

// Shared skeleton for the conflict-resolution dialogs (keybinding, gesture):
// scrim + escape handling, card with a warning header, red conflict message
// box, caller-supplied option buttons (default property) and a cancel footer.
Rectangle {
  id: root

  property bool open: false
  property string title: ""
  property string message: ""
  property string proceedLabel: ""
  property string cancelLabel: ""

  signal closed()

  default property alias options: optionsCol.data

  // Text-role contrast variants: Color.muted/Color.urgent are legible as
  // borders but fail WCAG AA as text on Omarchy's flat themes (see
  // SettingsOverlay.qml for the measured ratios).
  readonly property color secondaryText: Util.alpha(Commons.Color.foreground, 0.72)
  readonly property color errorText: Qt.lighter(Commons.Color.urgent, 1.6)

  // The language can change while the dialog is hidden, so re-evaluate on open.
  LayoutMirroring.enabled: { var _o = root.open; return I18n.isRtl() }
  LayoutMirroring.childrenInherit: true

  visible: root.open
  // 150ms fade-in. visible flips in the same pass as the opacity binding,
  // so force the start value and let the Behavior animate on the next frame.
  onOpenChanged: if (open) { opacity = 0; Qt.callLater(function() { opacity = 1 }) }
  Behavior on opacity { NumberAnimation { duration: Style.duration(150) } }
  anchors.fill: parent
  color: Qt.rgba(0, 0, 0, 0.7)
  radius: Style.cornerRadius
  z: 110

  MouseArea {
    anchors.fill: parent
    onClicked: {} // Block clicks outside the dialog
  }

  Item {
    anchors.fill: parent
    focus: root.open

    Keys.priority: Keys.BeforeItem
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Escape) {
        root.closed()
        event.accepted = true
      }
    }
  }

  Rectangle {
    width: parent.width - Style.space(32)
    // Cap the card to the window height: long suggestion lists scroll
    // inside the Flickable instead of overflowing the screen.
    height: Math.min(parent.height - Style.space(32), contentCol.implicitHeight + Style.space(32))
    anchors.centerIn: parent
    radius: Style.cornerRadius
    color: Commons.Color.background
    border.color: Commons.Color.urgent
    border.width: 1

    Flickable {
      id: contentFlick
      anchors.fill: parent
      anchors.margins: Style.space(16)
      contentHeight: contentCol.implicitHeight
      contentWidth: width
      boundsBehavior: Flickable.StopAtBounds
      clip: true

      Column {
        id: contentCol
        width: contentFlick.width
        spacing: Style.space(14)

        Row {
          spacing: Style.spacing.sm
          Text {
            text: "⚠"
            font.family: Style.font.family
            font.pixelSize: Style.font.heading
            color: root.errorText
            anchors.verticalCenter: parent.verticalCenter
          }
          Text {
            text: root.title
            font.family: Style.font.family
            font.pixelSize: Style.font.heading
            font.bold: true
            color: Commons.Color.foreground
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        // Conflict description box
        Rectangle {
          width: parent.width
          height: msgText.implicitHeight + 16
          radius: Style.cornerRadius > 0 ? 4 : 0
          color: Qt.rgba(0.9, 0.2, 0.2, 0.15)
          border.color: Commons.Color.urgent
          border.width: 1

          Text {
            id: msgText
            objectName: "msgText"
            anchors.fill: parent
            anchors.margins: 8
            text: root.message
            textFormat: Text.PlainText
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            wrapMode: Text.WordWrap
            color: root.errorText
            verticalAlignment: Text.AlignVCenter
          }
        }

        Text {
          visible: root.proceedLabel.length > 0
          text: root.proceedLabel
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          font.bold: true
          color: Commons.Color.foreground
        }

        // Action Options (supplied by the caller)
        Column {
          id: optionsCol
          width: parent.width
          spacing: Style.space(8)
        }

        // Footer / Cancel
        Row {
          anchors.right: parent.right
          spacing: Style.spacing.sm

          Button {
            objectName: "cancelButton"
            focusable: true
            text: root.cancelLabel
            onClicked: root.closed()
          }
        }
      }
    }
  }
}
