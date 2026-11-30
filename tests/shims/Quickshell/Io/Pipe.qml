import QtQuick

QtObject {
    property var command: []
    property var stdin: null
    property var stdout: null
    property var stderr: null
    function write(message) {}
}
