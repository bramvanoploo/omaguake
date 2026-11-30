pragma Singleton
import QtQuick

// Pure-QML stand-in for the Quickshell singleton, for qmltestrunner runs
// outside a quickshell session (the shipped plugin is not loadable).
// env() is a lookup table so tests control the environment deterministically;
// execDetached() records its argv instead of running anything.
QtObject {
    id: root

    property var envs: ({})
    property var execLog: []

    // Test-visible registries: shim instances register here so tests can
    // reach the Process/FileView/StdioCollector objects created inside the
    // components under test (their ids are file-scoped in the sources).
    property var shimProcesses: []
    property var shimFileViews: []
    property var shimStdio: []
    property var shimTermWidgets: []
    readonly property string displayName: "qmltestrunner"
    readonly property var args: []
    readonly property int serial: 1
    property var configTarget: null

    function env(name) {
        var v = root.envs[name]
        return v === undefined ? "" : String(v)
    }

    function execDetached(command) {
        root.execLog.push(Array.isArray(command) ? command.join("\u0000") : String(command))
    }

    function exec(command) {
        var key = Array.isArray(command) ? command.join("\u0000") : String(command)
        root.execLog.push(key)
        return { stdout: "", stderr: "", errorOutput: "", exitCode: 1, processId: 0 }
    }

    function quit() {}
    function restart() {}
}
