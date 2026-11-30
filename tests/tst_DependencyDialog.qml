import QtQuick
import QtTest

import ".."

Item {
    id: root
    width: 800
    height: 600

    SignalSpy {
        id: canceledSpy
        signalName: "canceled"
    }

    SignalSpy {
        id: confirmedSpy
        signalName: "confirmed"
    }

    TestCase {
        name: "DependencyDialogTests"
        when: windowShown

        function createDialog() {
            let comp = Qt.createComponent(Qt.resolvedUrl("DependencyDialogTestable.qml"))
            verify(comp.status === Component.Ready, comp.errorString())
            // Parented to the test root: a top-level QQuickItem outside any
            // Window always reads visible=false in Qt6, which would break the
            // visible:open binding checks.
            let dialog = comp.createObject(root)
            verify(!!dialog, "Component exists")
            return dialog
        }

        function test_componentExists() {
            let dialog = createDialog()
            dialog.destroy()
            verify(true)
        }

        function test_defaultSelectedIndex() {
            let dialog = createDialog()
            compare(dialog.selectedIndex, 1)
            dialog.destroy()
        }

        function test_openResetsSelectedIndex() {
            let dialog = createDialog()
            dialog.open = true
            dialog.selectedIndex = 0
            compare(dialog.selectedIndex, 0)
            dialog.open = false
            dialog.open = true
            tryCompare(dialog, "selectedIndex", 1)
            dialog.destroy()
        }

        function test_openControlsVisibility() {
            let dialog = createDialog()
            compare(dialog.visible, false)
            dialog.open = true
            tryCompare(dialog, "visible", true)
            dialog.destroy()
        }

        function test_cancelClickEmitsCanceled() {
            let dialog = createDialog()
            dialog.open = true
            tryCompare(dialog, "visible", true)
            let cancelMouse = findChild(dialog, "cancelMouse")
            verify(!!cancelMouse, "Object exists")
            canceledSpy.target = dialog
            canceledSpy.clear()
            mouseClick(cancelMouse)
            tryCompare(canceledSpy, "count", 1)
            dialog.destroy()
        }

        function test_installClickEmitsConfirmed() {
            let dialog = createDialog()
            dialog.open = true
            tryCompare(dialog, "visible", true)
            let installMouse = findChild(dialog, "installMouse")
            verify(!!installMouse, "Object exists")
            confirmedSpy.target = dialog
            confirmedSpy.clear()
            mouseClick(installMouse)
            tryCompare(confirmedSpy, "count", 1)
            dialog.destroy()
        }

        function test_installClickSelectsInstallBeforeConfirm() {
            let dialog = createDialog()
            dialog.open = true
            tryCompare(dialog, "visible", true)
            let installMouse = findChild(dialog, "installMouse")
            verify(!!installMouse, "Object exists")
            let installButton = installMouse.parent
            compare(installButton.selected, true)
            confirmedSpy.target = dialog
            confirmedSpy.clear()
            mouseClick(installMouse)
            tryCompare(confirmedSpy, "count", 1)
            dialog.destroy()
        }
    }
}
