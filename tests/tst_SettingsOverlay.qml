import QtQuick
import QtTest

import ".."

Item {
    id: root
    width: 400
    height: 400

    Component {
        id: configManagerComponent
        ConfigManager {}
    }

    TestCase {
        name: "SettingsOverlayTests"
        when: windowShown

        function createSettingsOverlay() {
            let comp = Qt.createComponent(Qt.resolvedUrl("../SettingsOverlay.qml"))
            verify(comp.status === Component.Ready, comp.errorString())
            let so = comp.createObject(null, { bar: null, anchorItem: root })
            verify(!!so, "Component exists")
            return so
        }

        function test_componentExists() {
            let so = createSettingsOverlay()
            so.destroy()
            verify(true)
        }

        function test_defaultSettings() {
            let so = createSettingsOverlay()
            compare(so.panelHeightPercent, 50)
            compare(so.panelWidthPercent, 100)
            compare(so.overlayOpacityPercent, 90)
            compare(so.scrollSpeed, 3)
            compare(so.tabsPosition, "bottom")
            compare(so.panelAlignment, "center")
            compare(so.gesturesEnabled, false)
            compare(so.gestureFingers, 3)
            compare(so.autoHideOnFocusLoss, true)
            compare(so.recordingDialogOpen, false)
            so.destroy()
        }

        function test_snapPercentWithoutConfigManagerReturnsFallback() {
            let so = createSettingsOverlay()
            compare(so.configManager, null)
            compare(so.snapPercent(50, 42), 42)
            so.destroy()
        }

        function test_snapPercentDelegatesToConfigManager() {
            let so = createSettingsOverlay()
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Object exists")
            so.configManager = cm
            compare(so.snapPercent(150, 50), 100)
            compare(so.snapPercent(5, 50), 20)
            compare(so.snapPercent("garbage", 90), 90)
            so.destroy()
        }

        function test_loadCurrentSettingsCopiesConfigManager() {
            let so = createSettingsOverlay()
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Object exists")
            so.configManager = cm
            cm.loadSettings('{"scrollSpeed": 4, "tabsPosition": "top", "panelAlignment": "left", "heightPercent": 62.5}')
            so.loadCurrentSettings()
            compare(so.scrollSpeed, 4)
            compare(so.tabsPosition, "top")
            compare(so.panelAlignment, "left")
            compare(so.panelHeightPercent, 62.5)
            so.destroy()
        }

        function test_scrollSpeedLabelClamps() {
            let so = createSettingsOverlay()
            compare(so.scrollSpeedLabel(7), so.scrollSpeedLabel(5))
            compare(so.scrollSpeedLabel(0), so.scrollSpeedLabel(3))
            verify(so.scrollSpeedLabel(1) !== so.scrollSpeedLabel(5))
            so.destroy()
        }

        function test_languageDisplayName() {
            let so = createSettingsOverlay()
            compare(so.languageDisplayName("zz-INVALID"), "zz-INVALID")
            compare(so.languageDisplayName(""), so.languageDisplayName(null))
            so.destroy()
        }

        function test_openRecordingModalResetsAndOpens() {
            let so = createSettingsOverlay()
            so.recordedChord = "stale"
            so.recordedConflict = true
            so.isCheckingRecordedKey = true
            so.openRecordingModal()
            tryCompare(so, "recordingDialogOpen", true)
            compare(so.recordedChord, "")
            compare(so.recordedConflict, false)
            compare(so.isCheckingRecordedKey, false)
            so.destroy()
        }
    }
}
