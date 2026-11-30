import QtQuick
import QtQuick.Controls
import QtTest

import ".."

Item {
    id: root
    width: 800
    height: 600

    Component {
        id: conflictDialogComponent
        ConflictDialog {}
    }

    SignalSpy {
        id: closedSpy
        signalName: "closed"
    }

    TestCase {
        name: "ConflictDialogTests"
        when: windowShown

        function test_componentExists() {
            let dialog = createTemporaryObject(conflictDialogComponent, root)
            verify(!!dialog, "Component exists")
        }

        function test_openControlsVisibility() {
            let dialog = createTemporaryObject(conflictDialogComponent, root)
            verify(!!dialog, "Component exists")
            compare(dialog.visible, false)
            dialog.open = true
            tryCompare(dialog, "visible", true)
        }

        function test_messageTextMirrorsMessage() {
            let dialog = createTemporaryObject(conflictDialogComponent, root)
            verify(!!dialog, "Component exists")
            let msgText = findChild(dialog, "msgText")
            verify(!!msgText, "Object exists")
            compare(msgText.text, "")
            dialog.message = qsTr("super+space already bound to another plugin")
            compare(msgText.text, qsTr("super+space already bound to another plugin"))
        }

        function test_cancelButtonEmitsClosed() {
            let dialog = createTemporaryObject(conflictDialogComponent, root)
            verify(!!dialog, "Component exists")
            dialog.open = true
            tryCompare(dialog, "visible", true)
            let cancelButton = findChild(dialog, "cancelButton")
            verify(!!cancelButton, "Object exists")
            closedSpy.target = dialog
            closedSpy.clear()
            mouseClick(cancelButton)
            tryCompare(closedSpy, "count", 1)
        }

        function test_cancelClickKeepsDialogOpen() {
            let dialog = createTemporaryObject(conflictDialogComponent, root)
            verify(!!dialog, "Component exists")
            dialog.open = true
            tryCompare(dialog, "visible", true)
            let cancelButton = findChild(dialog, "cancelButton")
            verify(!!cancelButton, "Object exists")
            closedSpy.target = dialog
            closedSpy.clear()
            mouseClick(cancelButton)
            tryCompare(closedSpy, "count", 1)
            compare(dialog.open, true)
        }

        function test_optionsAcceptCallerButtons() {
            // Callers supply option buttons inline (as SettingsOverlay does);
            // the default-property alias only collects inline children, not
            // objects made with createObject.
            let withButtons = Qt.createQmlObject(
                'import QtQuick; import QtQuick.Controls; import ".."; '
                + 'ConflictDialog { Button {} Button {} }', root)
            verify(!!withButtons, "Dialog with buttons exists")
            compare(withButtons.options.length, 2)
            let dialog = createTemporaryObject(conflictDialogComponent, root)
            verify(!!dialog, "Component exists")
            compare(dialog.options.length, 0)
        }
    }
}
