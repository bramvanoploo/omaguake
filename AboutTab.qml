import QtQuick
import qs.Commons
import qs.Commons as Commons
import "i18n.js" as I18n

// TAB 4: About (plugin identity, dependencies, project links) of the
// settings card. Extracted from SettingsOverlay.qml; the card keeps the
// height references through the instance id.
Column {
  id: at

  required property var configManager
  // Language is only a binding dependency for tr() below (I18n.t itself is
  // not dependency-tracked); mirrors the SettingsOverlay pattern.
  property string language: ""
  required property color secondaryText

  function tr(key, params) {
    var _ = at.language
    return I18n.t(key, params)
  }

  width: parent.width
  spacing: Style.space(12)

  // Plugin identity block
  Column {
    width: parent.width
    spacing: Style.space(4)

    Text {
      text: "OmaGuake"
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      font.bold: true
      color: Commons.Color.accent
    }

    Text {
      text: "bramvanoploo.omaguake"
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      color: at.secondaryText
    }

    Text {
      width: parent.width
      wrapMode: Text.WordWrap
      text: tr("about_description")
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      color: Commons.Color.foreground
    }

    Text {
      width: parent.width
      wrapMode: Text.WordWrap
      text: tr("about_by_author", { author: "Bram van Oploo" })
        + (at.configManager && at.configManager.version ? "  \u00b7  v" + at.configManager.version : "")
        + "  \u00b7  MIT"
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      color: at.secondaryText
    }
  }

  Rectangle {
    width: parent.width
    height: 1
    color: Util.alpha(Commons.Color.foreground, 0.08)
  }

  // Third-party dependencies
  Column {
    width: parent.width
    spacing: Style.space(10)

    Text {
      text: tr("about_dependencies_title")
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      font.bold: true
      color: Commons.Color.foreground
    }

    Repeater {
      model: [
        {
          name: "QMLTermWidget",
          license: "GPL-2.0",
          url: "https://github.com/Swordfish90/qmltermwidget",
          desc: tr("about_dep_qmltermwidget_desc")
        },
        {
          name: "tmux",
          license: "ISC/BSD",
          url: "https://github.com/tmux/tmux",
          desc: tr("about_dep_tmux_desc")
        },
        {
          name: "Quickshell",
          license: "MIT",
          url: "https://quickshell.org",
          desc: tr("about_dep_quickshell_desc")
        }
      ]
      delegate: Column {
        width: parent.width
        spacing: Style.space(2)

        Text {
          text: modelData.name
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: Commons.Color.foreground
        }

        Text {
          width: parent.width
          wrapMode: Text.WordWrap
          text: modelData.desc
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          color: at.secondaryText
        }

        Row {
          spacing: Style.space(6)
          Text {
            text: modelData.license + "  \u00b7"
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            color: at.secondaryText
          }
          Text {
            text: modelData.url
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.underline: true
            color: Commons.Color.accent
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: Qt.openUrlExternally(modelData.url)
            }
          }
        }
      }
    }
  }

  Rectangle {
    width: parent.width
    height: 1
    color: Util.alpha(Commons.Color.foreground, 0.08)
  }

  // Project links
  Column {
    width: parent.width
    spacing: Style.space(6)

    Text {
      text: tr("about_links_title")
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      font.bold: true
      color: Commons.Color.foreground
    }

    Repeater {
      model: [
        { label: tr("about_link_license"), url: "https://github.com/bramvanoploo/omaguake/blob/main/LICENSE" },
        { label: tr("about_link_source"), url: "https://github.com/bramvanoploo/omaguake" },
        { label: tr("about_link_issues"), url: "https://github.com/bramvanoploo/omaguake/issues" },
        { label: tr("about_link_marketplace"), url: "https://plugins.omarchy.org/plugin.html?id=bramvanoploo.omaguake" }
      ]
      delegate: Text {
        text: modelData.label
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.underline: true
        color: Commons.Color.accent
        MouseArea {
          anchors.fill: parent
          cursorShape: Qt.PointingHandCursor
          onClicked: Qt.openUrlExternally(modelData.url)
        }
      }
    }
  }
}
