import QtQuick

// Pure-QML stand-in for Quickshell's PanelWindow (a real QQuickWindow
// subclass). Tests only care about the QML-side API surface: dimensions,
// visibility, color and the mask/attached-property slots the sources set.
Item {
    id: root

    property color color: "black"
    property bool focusable: false
    property var mask: null
    property string title: ""
    // Real PanelWindows report their screen; geometry bindings read it.
    readonly property var screen: QtObject {
        property int width: 1920
        property int height: 1080
        property string name: "test"
    }
    default property alias data: root.data
}
