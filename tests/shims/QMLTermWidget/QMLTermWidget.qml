import QtQuick
import Quickshell

// Pure-QML stand-in for the QMLTermWidget terminal item: records the calls
// TerminalView.qml makes instead of rendering a real terminal (no pty, no
// tmux client) so the component can be instantiated inside tests.
Item {
    id: root

    property var session: null
    property string colorScheme: ""
    property color fillColor: "transparent"
    property font font: Qt.font()

    property int pasteClipboardCalls: 0
    property int copyClipboardCalls: 0
    property int updateImageCalls: 0
    property int updateCursorCalls: 0
    property var lastBackground: null
    property var lastForeground: null
    property var lastCursorColor: null

    signal termLostFocus()

    function pasteClipboard() { root.pasteClipboardCalls++ }
    function copyClipboard() { root.copyClipboardCalls++ }
    function updateImage() { root.updateImageCalls++ }
    function updateCursor() { root.updateCursorCalls++ }
    function setBackgroundColor(c) { root.lastBackground = c }
    function setForegroundColor(c) { root.lastForeground = c }
    function setKeyboardCursorColor(useWallpaper, c) { root.lastCursorColor = c }

    Component.onCompleted: Quickshell.shimTermWidgets.push(root)
}
