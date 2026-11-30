import QtQuick

// Stand-in for Quickshell's Region (window input mask). Records the values
// instead of masking anything.
QtObject {
    property var item: null
    property real width: 0
    property real height: 0
    property real x: 0
    property real y: 0
}
