import QtQuick

// Stand-in for Quickshell's ShortcutInhibitor (blocks global shortcuts
// while a window is focused). Tests only need it to compile and hold state.
QtObject {
    property var window: null
    property bool enabled: true
}
