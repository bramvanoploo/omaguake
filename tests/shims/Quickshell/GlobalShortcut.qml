import QtQuick

// Stand-in for Quickshell's GlobalShortcut (Hyprland global keys). Tests
// trigger the shortcuts by emitting pressed().
QtObject {
    property string appid: ""
    property string name: ""
    property string description: ""
    property bool enabled: true
    property bool blockWhenPressed: false

    signal pressed()
    signal released()
    signal activated()
}
