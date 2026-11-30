import QtQuick
import Quickshell

QtObject {
    id: root

    property var command: []
    property bool running: false
    property bool stdinEnabled: false
    property bool printErrors: true
    property bool extendedEnvironment: false
    property var environment: ({})
    property var stdin: null
    property var stdout: null
    property var stderr: null
    property string filter: ""

    signal started()
    signal exited(int exitCode, int exitStatus)
    signal notified()

    function tryStart() {
        root.running = true
    }

    function write(message) {}
    function signal(sig) {}

    onRunningChanged: if (root.running) root.started()
    Component.onCompleted: Quickshell.shimProcesses.push(root)
}
