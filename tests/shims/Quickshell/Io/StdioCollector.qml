import QtQuick
import Quickshell

QtObject {
    id: root

    property bool waitForEnd: false
    property string text: ""

    signal streamFinished()

    // Test helper: feeds `text` and fires streamFinished, like real output.
    function simulate(s) {
        root.text = s
        root.streamFinished()
    }

    Component.onCompleted: Quickshell.shimStdio.push(root)
}
