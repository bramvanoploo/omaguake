pragma Singleton
import QtQuick

// Stand-in for Quickshell.Wayland's WlrLayer (see WlrKeyboardFocus.qml:
// enum-style members cannot be declared in pure QML, and the generated
// Testables strip every assignment that would reference them).
QtObject {
}
