import QtQuick
import QtTest

import ".."

Item {
    id: root
    width: 200
    height: 200

    Component {
        id: barWidgetComponent
        BarWidgetTestable {}
    }

    TestCase {
        name: "BarWidgetTests"
        when: windowShown

        function test_componentExists() {
            let w = createTemporaryObject(barWidgetComponent, root)
            verify(!!w, "Component exists")
            let button = findChild(w, "button")
            verify(!!button, "Object exists")
        }

        function test_defaultState() {
            let w = createTemporaryObject(barWidgetComponent, root)
            verify(!!w, "Component exists")
            compare(w.settingsOpen, false)
            compare(w.depDialogOpen, false)
            compare(w.isInstalling, false)
            compare(w.pendingOpen, false)
        }

        function test_toggleSettings() {
            let w = createTemporaryObject(barWidgetComponent, root)
            verify(!!w, "Component exists")
            w.toggleSettings()
            compare(w.settingsOpen, true)
            w.toggleSettings()
            compare(w.settingsOpen, false)
        }

        function test_closeResetsBothDialogs() {
            let w = createTemporaryObject(barWidgetComponent, root)
            verify(!!w, "Component exists")
            w.settingsOpen = true
            w.depDialogOpen = true
            w.close()
            compare(w.settingsOpen, false)
            compare(w.depDialogOpen, false)
        }

        function test_rightClickTogglesSettings() {
            let w = createTemporaryObject(barWidgetComponent, root)
            verify(!!w, "Component exists")
            let button = findChild(w, "button")
            verify(!!button, "Object exists")
            // The plugin-side wiring is BarIconButton.onPressed -> toggleSettings;
            // the qs.Ui Button click->pressed chain is shell code and qmltest
            // mouse events land late through the shim chain, so emit it directly.
            button.pressed(Qt.RightButton)
            tryCompare(w, "settingsOpen", true)
            button.pressed(Qt.RightButton)
            tryCompare(w, "settingsOpen", false)
        }

        function test_checkAndOpenSkippedWhileInstalling() {
            let w = createTemporaryObject(barWidgetComponent, root)
            verify(!!w, "Component exists")
            w.isInstalling = true
            w.checkAndOpen()
            compare(w.pendingOpen, false)
            compare(w.depDialogOpen, false)
        }
    }
}
