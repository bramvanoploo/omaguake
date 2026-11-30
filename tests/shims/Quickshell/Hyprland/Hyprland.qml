pragma Singleton
import QtQuick

// Bare-bones Hyprland stand-in: property accesses from qs.Commons resolve to
// harmless undefined/null instead of "unknown property" binding failures.
QtObject {
    id: root

    property var active: QtObject {
        property var workspace: ({ id: 1, name: "1" })
        property var window: ({ address: "0x0", title: "", class: "" })
        property var mouse: ({ x: 0, y: 0 })
        property var layer: null
    }
    property var currentWorkspace: ({ id: 1, name: "1" })
    property var workspaces: []
    property var windows: []
    property var devices: []
    property bool available: false

    function sendMessage() {}
}
