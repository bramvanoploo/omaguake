import QtQuick

// No-op stand-in for HyprlandFocusGrab (outside-click dismissal). Tests can
// fire cleared() to exercise the dismiss path.
QtObject {
    property bool active: false
    property var windows: []
    signal cleared()
}
