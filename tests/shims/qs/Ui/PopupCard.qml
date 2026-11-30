import QtQuick
import qs.Commons

// Pure-QML stand-in for qs.Ui's PopupCard, written for qmltestrunner runs:
// the real card lives in a quickshell PopupWindow whose C++ plugin is not
// loadable outside a quickshell session. Implements the same QML API the
// plugin's SettingsOverlay uses (open, content sizing, fit helpers).
Item {
    id: root

    required property Item anchorItem
    required property QtObject bar
    property var owner: null
    property int margin: Style.gapsOut
    property int padding: Style.spacing.popupPadding
    property int contentWidth: Style.space(280)
    property int contentHeight: Style.space(200)
    property bool open: false
    property bool centerOnBar: false
    property string triggerMode: "click"

    readonly property var coordinatorKey: owner || root
    readonly property real screenW: 0
    readonly property real screenH: 0
    readonly property real barThickness: 0
    readonly property real availableCardWidth: 593
    readonly property real availableCardHeight: 800
    readonly property real verticalContentInset: padding * 2

    default property alias contentItem: root.data

    function fittedContentWidth(width, cap) {
        var desired = Math.max(1, Number(width) || 1)
        var maxWidth = root.availableCardWidth > 0 ? root.availableCardWidth : desired
        if (cap !== undefined && Number(cap) > 0) maxWidth = Math.min(maxWidth, Number(cap))
        return Math.round(Math.min(desired, maxWidth))
    }

    function fittedContentHeight(implicitHeight, cap) {
        var desired = Math.max(root.verticalContentInset, (Number(implicitHeight) || 0) + root.verticalContentInset)
        var maxHeight = root.availableCardHeight > 0 ? root.availableCardHeight : desired
        if (cap !== undefined && Number(cap) > 0) maxHeight = Math.min(maxHeight, Number(cap))
        return Math.round(Math.min(desired, maxHeight))
    }

    function cappedContentHeight(height) {
        var desired = Math.max(root.padding * 2, Number(height) || root.padding * 2)
        var maxHeight = root.availableCardHeight > 0 ? root.availableCardHeight : desired
        return Math.round(Math.min(desired, maxHeight))
    }

    function close() {
        if (owner && "close" in owner) owner.close()
        else root.open = false
    }
}
