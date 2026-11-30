import QtQuick
import Quickshell

// No disk I/O: tests drive load/fail with fakeLoad()/fakeFail() and read
// setText() results back from `content`.
QtObject {
    id: root

    property string path: ""
    property bool watchChanges: false
    property bool blockLoading: false
    property bool atomicWrites: false
    property bool printErrors: true
    property string content: ""

    signal loaded()
    signal loadFailed()
    signal fileChanged()

    function text() {
        return root.content
    }

    function setText(s) {
        root.content = s
    }

    function reload() {
        root.loaded()
    }

    // Test helpers (not in the real Quickshell API).
    function fakeLoad(s) {
        root.content = s
        root.loaded()
    }

    function fakeFail() {
        root.loadFailed()
    }

    Component.onCompleted: Quickshell.shimFileViews.push(root)
}
