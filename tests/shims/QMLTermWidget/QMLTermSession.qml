import QtQuick

QtObject {
    id: root

    property string initialWorkingDirectory: ""
    property string shellProgram: ""
    property var args: []
    property string keyBindings: ""
    property int startCount: 0
    property var sentText: []

    function setKeyBindings(b) { root.keyBindings = b }
    function setShellProgram(p) { root.shellProgram = p }
    function setArgs(a) { root.args = a }
    function startShellProgram() { root.startCount++ }
    function sendText(t) { root.sentText.push(t) }

    signal finished()
}
