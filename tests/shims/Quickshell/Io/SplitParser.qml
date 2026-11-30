import QtQuick

// Stand-in for Quickshell.Io's SplitParser: tests feed lines with readLine().
QtObject {
    property var source: null
    property string separator: "\n"
    property bool splitOnNull: false

    signal read(string line)

    // Test helper: emit one line, like real process output would.
    function readLine(line) {
        root.read(line)
    }
}
