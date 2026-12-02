import QtQuick
import QtTest
import qs.Ui

import ".."

Item {
    id: root
    width: 200
    height: 200

    Component {
        id: barWidgetComponent
        BarWidgetTestable {}
    }

    // Real shim PluginBarApi surface; barSize is deliberately unlike the
    // icon content (~27) so cross-axis assertions prove bar-driven sizing.
    Component {
        id: fakeBarComponent
        PluginBarApi {
            pluginId: "bramvanoploo.omaguake"
            moduleName: "BarWidget"
            barSize: 55
        }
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

        function test_slotSizeFollowsBarOrientation() {
            let w = createTemporaryObject(barWidgetComponent, root)
            verify(!!w, "Component exists")
            let fakeBar = createTemporaryObject(fakeBarComponent, root)
            verify(!!fakeBar, "Fake bar created")
            w.bar = fakeBar
            // Contract: the icon slot spans the bar's thickness across the
            // bar and follows the button's content along it. BarIconButton
            // already mirrors the bar; the root binding in BarWidget.qml
            // guards the same contract at either layer.
            fakeBar.vertical = true
            compare(w.implicitWidth, fakeBar.barSize)
            let button = findChild(w, "button")
            verify(!!button, "Button exists")
            compare(w.implicitHeight, button.implicitHeight)
            fakeBar.vertical = false
            compare(w.implicitHeight, fakeBar.barSize)
            compare(w.implicitWidth, button.implicitWidth)
        }
    }
}
