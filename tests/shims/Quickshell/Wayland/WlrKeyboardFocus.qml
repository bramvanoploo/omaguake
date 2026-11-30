pragma Singleton
import QtQuick

// Stand-in for Quickshell.Wayland's WlrKeyboardFocus. QML cannot declare
// upper-case (enum-style) properties, but the generated Testables strip
// every WlrLayershell.* assignment, so no member is ever referenced.
QtObject {
}
