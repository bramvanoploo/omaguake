import QtQuick
import qs.Commons
import qs.Ui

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

  visible: root.open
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
    height: contentCol.implicitHeight + Style.space(32)
    anchors.centerIn: parent
    radius: Style.cornerRadius
    color: Color.background
    border.color: Color.urgent
    border.width: 1

    Column {
      id: contentCol
      anchors.fill: parent
      anchors.margins: Style.space(16)
      spacing: Style.space(14)

      Row {
        spacing: Style.spacing.sm
        Text {
          text: "⚠"
          font.family: Style.font.family
          font.pixelSize: Style.font.heading
          color: Color.urgent
          anchors.verticalCenter: parent.verticalCenter
        }
        Text {
          text: root.title
          font.family: Style.font.family
          font.pixelSize: Style.font.heading
          font.bold: true
          color: Color.foreground
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      // Conflict description box
      Rectangle {
        width: parent.width
        height: msgText.implicitHeight + 16
        radius: Style.cornerRadius > 0 ? 4 : 0
        color: Qt.rgba(0.9, 0.2, 0.2, 0.15)
        border.color: Color.urgent
        border.width: 1

        Text {
          id: msgText
          anchors.fill: parent
          anchors.margins: 8
          text: root.message
          textFormat: Text.PlainText
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
          color: Color.urgent
          verticalAlignment: Text.AlignVCenter
        }
      }

      Text {
        visible: root.proceedLabel.length > 0
        text: root.proceedLabel
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        color: Color.foreground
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
          text: root.cancelLabel
          onClicked: root.closed()
        }
      }
    }
  }
}
