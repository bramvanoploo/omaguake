import QtQuick
import QtTest
import Quickshell

import ".."

Item {
    id: root
    width: 200
    height: 200

    Component {
        id: configManagerComponent
        ConfigManager {}
    }

    SignalSpy {
        id: settingsLoadedSpy
        signalName: "settingsLoaded"
    }

    TestCase {
        name: "ConfigManagerTests"
        when: windowShown

        function test_componentExists() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
        }

        function test_defaultSettings() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            compare(cm.heightPercent, 50)
            compare(cm.widthPercent, 100)
            compare(cm.overlayOpacityPercent, 90)
            compare(cm.scrollSpeed, 3)
            compare(cm.tabsPosition, "bottom")
            compare(cm.panelAlignment, "center")
            compare(cm.gesturesEnabled, false)
            compare(cm.gestureFingers, 3)
            compare(cm.autoHideOnFocusLoss, true)
        }

        function test_defaultFollowThemeAndVersionSeed() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            compare(cm.followTheme, true)
            // Seed default vs. shipped manifest version is pinned by
            // scripts/test_version_sync.py (no file I/O inside qmltestrunner).
            verify(cm.version.length > 0)
            cm.followTheme = false
            cm.applyDefaults()
            compare(cm.followTheme, true)
        }

        function test_loadSettingsFollowTheme() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.loadSettings('{"followTheme": false}')
            compare(cm.followTheme, false)
            cm.loadSettings('{"followTheme": "junk"}')
            compare(cm.followTheme, true)
            cm.loadSettings('{}')
            compare(cm.followTheme, true)
        }

        function test_saveSettingsFollowThemeRoundTrip() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.saveSettings({ followTheme: false })
            compare(cm.followTheme, false)
            let written = JSON.parse(cm._settingsFile.content)
            compare(written.followTheme, false)
        }

        function test_clampStep() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            compare(cm.clampStep("7", 1, 5, 3), 5)
            compare(cm.clampStep("0", 1, 5, 3), 1)
            // parseInt truncates: "3.6" parses to 3 before the round/clamp.
            compare(cm.clampStep("3.6", 1, 5, 3), 3)
            compare(cm.clampStep("abc", 1, 5, 3), 3)
        }

        function test_clampInt() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            compare(cm.clampInt(37, 20, 100, 90), 35)
            compare(cm.clampInt(110, 20, 100, 90), 100)
            compare(cm.clampInt(10, 20, 100, 90), 20)
            compare(cm.clampInt("x", 20, 100, 90), 90)
        }

        function test_clampPercent() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            compare(cm.clampPercent(150, 20, 100, 50), 100)
            compare(cm.clampPercent(5, 20, 100, 50), 20)
            compare(cm.clampPercent("garbage", 20, 100, 50), 50)
            compare(cm.clampPercent("37.5", 20, 100, 50), 37.5)
            compare(cm.clampPercent(25.123, 20, 100, 50), 25.12)
        }

        function test_normalizeAlignment() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            compare(cm.normalizeAlignment("LEFT"), "left")
            compare(cm.normalizeAlignment(" Right "), "right")
            compare(cm.normalizeAlignment("middle"), "center")
            compare(cm.normalizeAlignment(undefined), "center")
        }

        function test_loadSettingsClampsCorruptValues() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.loadSettings('{"heightPercent": 150, "widthPercent": 5, "overlayOpacityPercent": 200, "scrollSpeed": "9", "tabsPosition": "top", "panelAlignment": "left", "gestureFingers": 4, "gesturesEnabled": true, "autoHideOnFocusLoss": false}')
            compare(cm.heightPercent, 100)
            compare(cm.widthPercent, 20)
            compare(cm.overlayOpacityPercent, 100)
            compare(cm.scrollSpeed, 5)
            compare(cm.tabsPosition, "top")
            compare(cm.panelAlignment, "left")
            compare(cm.gestureFingers, 4)
            compare(cm.gesturesEnabled, true)
            compare(cm.autoHideOnFocusLoss, false)
        }

        function test_loadSettingsInvalidJsonFallsBackToDefaults() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.heightPercent = 80
            cm.loadSettings("{not json")
            compare(cm.heightPercent, 50)
            compare(cm.widthPercent, 100)
        }

        function test_loadSettingsEmptyFallsBackToDefaults() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.widthPercent = 40
            cm.loadSettings("   ")
            compare(cm.widthPercent, 100)
            compare(cm.gestureFingers, 3)
        }

        function test_loadSettingsGestureFingersRejectsUnknown() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.loadSettings('{"gestureFingers": 5}')
            compare(cm.gestureFingers, 3)
        }

        function test_loadSettingsTabsPositionRejectsUnknown() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.loadSettings('{"tabsPosition": "sideways"}')
            compare(cm.tabsPosition, "bottom")
        }

        function test_applyDefaults() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.heightPercent = 75
            cm.scrollSpeed = 5
            cm.panelAlignment = "left"
            cm.autoHideOnFocusLoss = false
            cm.applyDefaults()
            compare(cm.heightPercent, 50)
            compare(cm.scrollSpeed, 3)
            compare(cm.panelAlignment, "center")
            compare(cm.autoHideOnFocusLoss, true)
        }

        function test_settingsLoadedEmittedOnLoad() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            settingsLoadedSpy.target = cm
            settingsLoadedSpy.clear()
            let before = settingsLoadedSpy.count
            cm.loadSettings('{"scrollSpeed": 2}')
            tryCompare(settingsLoadedSpy, "count", before + 1)
            compare(cm.scrollSpeed, 2)
        }

        function test_configPathUnderStateDir() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            compare(cm.configPath, cm.stateDir + "/settings.json")
            verify(cm.configPath.endsWith("/settings.json"))
        }

        function test_legacyConfigPathUnderPluginDir() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            verify(cm.legacyConfigPath.indexOf("/.config/omarchy/plugins/bramvanoploo.omaguake/settings.json") !== -1)
        }

        function test_saveSettingsRoundTrip() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.saveSettings({
                heightPercent: 42.5, widthPercent: 60, overlayOpacityPercent: 77,
                scrollSpeed: 4, tabsPosition: "top", panelAlignment: "LEFT",
                keybinding: "SUPER+SPACE", gesturesEnabled: true, gestureFingers: 4,
                autoHideOnFocusLoss: false
            })
            compare(cm.heightPercent, 42.5)
            compare(cm.widthPercent, 60)
            let written = JSON.parse(cm._settingsFile.content)
            compare(written.heightPercent, 42.5)
            compare(written.overlayOpacityPercent, 75)
            compare(written.scrollSpeed, 4)
            compare(written.tabsPosition, "top")
            compare(written.panelAlignment, "left")
            compare(written.keybinding, "SUPER+SPACE")
            compare(written.gesturesEnabled, true)
            compare(written.gestureFingers, 4)
            compare(written.autoHideOnFocusLoss, false)
        }

        function test_saveSettingsClampsBeforeWrite() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.saveSettings({ heightPercent: 150, overlayOpacityPercent: 3 })
            let written = JSON.parse(cm._settingsFile.content)
            compare(written.heightPercent, 100)
            compare(written.overlayOpacityPercent, 20)
        }

        function test_manifestVersionLoaded() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            verify(!!cm._manifestFile, "Object exists")
            cm._manifestFile.fakeLoad('{"version": "2.3.4"}')
            compare(cm.version, "2.3.4")
            cm._manifestFile.fakeLoad("garbage")
            compare(cm.version, "2.3.4")
        }

        function test_pluginDirTriggersEnsureBlur() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            Quickshell.execLog = []
            cm.pluginDir = "/plugins/omaguake"
            compare(cm.conflictCheckerScript, "/plugins/omaguake/scripts/conflict-checker.py")
            // The change handler may run before the dependent
            // conflictCheckerScript binding re-evaluates (observed with the
            // empty prefix), so match the argument, not the full path.
            verify(Quickshell.execLog.some(function (e) {
                return e.endsWith("\u0000ensure-blur")
            }))
        }

        function test_applyTmuxScrollSpeedExecsAndDedupes() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.pluginDir = "/plugins/omaguake"
            Quickshell.execLog = []
            cm.loadSettings('{"scrollSpeed": 4}')
            cm.loadSettings('{"scrollSpeed": 4}')
            let speedExecs = Quickshell.execLog.filter(function (e) {
                return e === "/plugins/omaguake/scripts/set-scroll-speed.sh\u00004"
            })
            compare(speedExecs.length, 1)
            cm.applyTmuxScrollSpeed(2)
            verify(Quickshell.execLog.some(function (e) {
                return e === "/plugins/omaguake/scripts/set-scroll-speed.sh\u00002"
            }))
        }

        function test_applyTmuxScrollSpeedNeedsPluginDir() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            Quickshell.execLog = []
            cm.applyTmuxScrollSpeed(2)
            compare(Quickshell.execLog.length, 0)
        }

        function test_migrationCarriesLegacySettings() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            verify(!!cm._legacySettingsFile, "Object exists")
            verify(!!cm._settingsFile, "Object exists")
            cm._stateConfigMissing = true
            cm._migrationHandled = false
            cm._legacyStatus = 1
            cm._legacySettingsFile.content = '{"heightPercent": 70, "scrollSpeed": 5}'
            cm._resolveMissingStateConfig()
            compare(cm._migrationHandled, true)
            compare(cm.heightPercent, 70)
            compare(cm.scrollSpeed, 5)
            let written = JSON.parse(cm._settingsFile.content)
            compare(written.heightPercent, 70)
        }

        function test_migrationMissingLegacyUsesDefaults() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm.heightPercent = 80
            cm._stateConfigMissing = true
            cm._migrationHandled = false
            cm._legacyStatus = 2
            cm._resolveMissingStateConfig()
            compare(cm._migrationHandled, true)
            compare(cm.heightPercent, 50)
        }

        function test_migrationWaitsForLegacyFileView() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            cm._stateConfigMissing = true
            cm._migrationHandled = false
            cm._legacyStatus = 0
            cm._resolveMissingStateConfig()
            compare(cm._migrationHandled, false)
        }

        function test_settingsFileLoadedAppliesJson() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            settingsLoadedSpy.target = cm
            settingsLoadedSpy.clear()
            cm._settingsFile.fakeLoad('{"heightPercent": 33.3}')
            tryCompare(settingsLoadedSpy, "count", 1)
            compare(cm.heightPercent, 33.3)
        }

        function test_settingsFileLoadFailureTriggersMigrationPath() {
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "Component exists")
            settingsLoadedSpy.target = cm
            settingsLoadedSpy.clear()
            cm._legacyStatus = 2
            cm._settingsFile.fakeFail()
            // Legacy copy is also absent (status 2) -> defaults + settingsLoaded.
            tryCompare(settingsLoadedSpy, "count", 1)
            compare(cm._migrationHandled, true)
            compare(cm.heightPercent, 50)
        }
    }
}
