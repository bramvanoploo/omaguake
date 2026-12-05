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

        function createSettingsOverlay(parentItem) {
            // Window-rooted (PanelWindow); the generated Testable variant
            // strips the real-window-only members so the shim can host it.
            // Pass parentItem when the test needs mouse delivery (items
            // parented straight to the TestCase never get events offscreen).
            let comp = Qt.createComponent(Qt.resolvedUrl("SettingsOverlayTestable.qml"))
            verify(comp.status === Component.Ready, comp.errorString())
            let so = comp.createObject(parentItem || null)
            verify(!!so, "Component exists")
            return so
        }

        function test_clickInsideCardDoesNotClose() {
            // Review D-001: presses on non-control card areas (header,
            // margins, tab gaps) used to fall through to the scrim MouseArea
            // and close the panel. The card now swallows its own clicks.
            let so = createSettingsOverlay(root)
            so.width = 800
            so.height = 500
            so.open = true
            tryCompare(so, "visible", true)
            let spy = Qt.createQmlObject(
                'import QtTest; SignalSpy { signalName: "closeRequested" }', so)
            spy.target = so
            // Point inside the card's top margin strip: only non-accepting
            // surfaces (blocker under them) are there.
            const cardTop = (so.height - so.settingsCardHeight) / 2
            mouseClick(so, so.width / 2, cardTop + 5)
            tryCompare(spy, "count", 0)
            // Sanity: the scrim still closes the panel on outside clicks.
            mouseClick(so, 5, 5)
            tryCompare(spy, "count", 1)
            spy.destroy()
            so.destroy()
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

        function test_selectTabSwitchesTab() {
            let so = createSettingsOverlay()
            so.selectTab("about")
            compare(so.settingsTab, "about")
            so.selectTab("general")
            compare(so.settingsTab, "general")
            so.destroy()
        }

        function test_moveTabStepsAndClamps() {
            let so = createSettingsOverlay()
            compare(so.settingsTab, "panel")
            so.moveTab(-1)
            compare(so.settingsTab, "panel") // clamped at the rail start
            so.moveTab(1)
            compare(so.settingsTab, "input")
            so.moveTab(5)
            compare(so.settingsTab, "about")
            so.moveTab(1)
            compare(so.settingsTab, "about") // clamped at the rail end
            so.moveTab(-2)
            compare(so.settingsTab, "input") // 3 steps back from "about" lands on index 1
            so.destroy()
        }

        function test_moveTabMovesFocus() {
            // Review D-002: keyboard tab moves must carry focus with the
            // selection, or the next arrow key would keep moving the
            // selection while the screen reader focus stays behind.
            let so = createSettingsOverlay(root)
            so.width = 800
            so.height = 500
            so.open = true
            tryCompare(so, "visible", true)
            let panelBtn = findChild(so, "tabBtn_panel")
            verify(!!panelBtn, "panel tab delegate exists")
            panelBtn.forceActiveFocus()
            tryCompare(panelBtn, "focus", true)
            so.moveTab(1)
            compare(so.settingsTab, "input")
            let inputBtn = findChild(so, "tabBtn_input")
            verify(!!inputBtn, "input tab delegate exists")
            tryCompare(inputBtn, "focus", true)
            compare(panelBtn.focus, false)
            so.destroy()
        }

        function test_nudgeSliderEmitsSteppedValue() {
            let so = createSettingsOverlay()
            // Duck-typed stand-in: nudgeSlider only touches value/step/
            // mirrored and emits moved(), exactly as a drag tick would.
            let fake = Qt.createQmlObject("import QtQuick; QtObject {"
                + " property real value: 50; property real step: 5;"
                + " property bool mirrored: false; signal moved(real v) }", so)
            let spy = Qt.createQmlObject(
                'import QtTest; SignalSpy { signalName: "moved" }', so)
            spy.target = fake
            so.nudgeSlider(fake, 1)
            so.nudgeSlider(fake, -1)
            fake.mirrored = true
            so.nudgeSlider(fake, 1)
            compare(spy.count, 3)
            compare(spy.signalArguments[0][0], 55)
            compare(spy.signalArguments[1][0], 45)
            compare(spy.signalArguments[2][0], 45) // RTL flips the arrow
            so.destroy()
        }

        function test_accessibleNamesResolveTranslatedStrings() {
            // Smoke test for the keyboard/a11y layer: a typo'd tr() key in
            // an Accessible.name would silently render as the raw key, so
            // assert the attached properties match the same translation the
            // visible label uses.
            let so = createSettingsOverlay()

            let tab = findChild(so, "tabBtn_panel") // first delegate = Panel tab
            verify(!!tab, "Object exists")
            compare(tab.Accessible.role, Accessible.Button)
            compare(tab.Accessible.name, String(so.settingsTabModel[0].title))

            let slider = findChild(so, "heightSlider")
            verify(!!slider, "Object exists")
            compare(slider.Accessible.role, Accessible.Slider)
            compare(slider.Accessible.name,
                so.tr("panel_height", { val: so.panelHeightPercent }))

            let toggle = findChild(so, "followThemeToggle")
            verify(!!toggle, "Object exists")
            compare(toggle.Accessible.role, Accessible.CheckBox)
            compare(toggle.Accessible.name, so.tr("follow_theme_title"))
            compare(toggle.Accessible.checked, so.followTheme)

            so.destroy()
        }

        function test_cardHeightIndependentOfActiveTab() {
            // The card sizes to the tallest tab, so switching tabs must never
            // resize it (the whole point of the auto-height design).
            let so = createSettingsOverlay()
            so.height = 1080
            verify(so.tallestTabHeight > 0, "tab content must measure on-screen")
            let tabs = ["panel", "input", "general", "about"]
            let first = so.settingsCardHeight
            for (let i = 0; i < tabs.length; i++) {
                so.settingsTab = tabs[i]
                compare(so.settingsCardHeight, first)
            }
            so.destroy()
        }

        function test_cardFitsTallestTabWhenScreenAllows() {
            let so = createSettingsOverlay()
            so.height = 4000
            // No screen cap in play: the card must fully contain the tallest
            // tab plus the pinned footer strip.
            verify(so.settingsCardHeight >= so.tallestTabHeight + so.settingsFooterHeight,
                "card must fit tallest tab and footer")
            so.height = 300
            // Tiny screen: card is capped by the screen but never below its floor.
            verify(so.settingsCardHeight <= so.height, "capped card must stay on screen or at the floor")
            so.destroy()
        }

        function test_separateConfirmationArgsForKeyAndGestures() {
            let so = createSettingsOverlay()
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "ConfigManager exists")
            so.configManager = cm

            so.applyKeybindingDirectly("CTRL + SPACE", true)
            let applyProc = findChild(so, "applyProc")
            verify(!!applyProc, "applyProc exists")
            // argv: [script, "apply", chord, gestures, fingers, unbindKey, disableGestures, retry]
            compare(applyProc.command[5], "1")
            compare(applyProc.command[6], "0")

            // Complete the in-flight key apply so isApplying resets.
            let out = findChild(so, "applyProcStdout")
            verify(!!out, "applyProcStdout exists")
            out.simulate(JSON.stringify({ success: true }))

            so.applyGesturesDirectly(true, 3, true, [])
            compare(applyProc.command[5], "0")
            compare(applyProc.command[6], "1")
            compare(applyProc.command[8], "[]")
            out.simulate(JSON.stringify({ success: true }))
            so.destroy()
        }

        function test_partialFailureDoesNotPersistAndAllowsRetryAndRestore() {
            let so = createSettingsOverlay()
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "ConfigManager exists")
            cm.loadSettings('{"keybinding": "F12", "gesturesEnabled": false, "gestureFingers": 3}')
            so.configManager = cm
            so.loadCurrentSettings()

            let applyProc = findChild(so, "applyProc")
            let applyOut = findChild(so, "applyProcStdout")
            let restoreProc = findChild(so, "restoreProc")
            let restoreOut = findChild(so, "restoreProcStdout")
            verify(!!applyProc && !!applyOut && !!restoreProc && !!restoreOut)

            so.applyGesturesDirectly(true, 3, true, [])
            compare(so.gesturesEnabled, true)

            applyOut.simulate(JSON.stringify({
                success: false,
                partial: true,
                bindings_updated: true,
                gestures_updated: ["/home/u/.config/hypr/input.lua"],
                gestures_failed: [{ path: "/home/u/.config/hypr/other.lua", error: "Permission denied" }],
                reload_ok: false,
                reload_error: "hyprctl failed",
                can_restore: true,
                error: "other.lua: Permission denied"
            }))

            // Never persist partial failure as success in ConfigManager.
            compare(cm.gesturesEnabled, false)
            compare(so.applyResultDialogOpen, true)
            compare(so.applyResultCanRestore, true)
            compare(so.keyConflictDialogOpen, false)
            compare(so.gestureConflictDialogOpen, false)
            verify(so.applyResultMessage.indexOf("bindings.lua") >= 0)
            verify(so.applyResultMessage.indexOf("input.lua") >= 0)
            verify(so.applyResultMessage.indexOf("other.lua") >= 0)

            // Retry passes retry=1 and persists only once success=true arrives.
            so.retryLastApply()
            compare(applyProc.command[7], "1")
            applyOut.simulate(JSON.stringify({
                success: false,
                partial: true,
                bindings_updated: true,
                gestures_updated: ["/home/u/.config/hypr/input.lua"],
                gestures_failed: [],
                reload_ok: false,
                reload_error: "still down",
                can_restore: true,
                error: "Hyprland reload failed: still down"
            }))
            compare(cm.gesturesEnabled, false)
            compare(so.applyResultDialogOpen, true)

            // Restore rolls UI back to pre-apply ConfigManager values.
            so.restorePendingConfig()
            compare(restoreProc.command[1], "restore")
            restoreOut.simulate(JSON.stringify({ success: true }))
            compare(so.gesturesEnabled, false)
            compare(so.currentKeybinding, "F12")
            compare(so.applyResultDialogOpen, false)
            compare(cm.gesturesEnabled, false)

            // Non-partial error on a custom chord opens applyResultDialog, not CTRL+SPACE dialog.
            so.applyKeybindingDirectly("F11", false)
            applyOut.simulate(JSON.stringify({
                success: false,
                partial: false,
                conflict_type: "key",
                error: "Conflicts with existing binding: F11"
            }))
            compare(so.keyConflictDialogOpen, false)
            compare(so.applyResultDialogOpen, true)
            compare(so.applyResultCanRestore, false)
            compare(so.currentKeybinding, "F12")

            so.destroy()
        }

        function test_journalMismatchDisablesRetryAndOffersExplicitDiscardRecovery() {
            let so = createSettingsOverlay(root)
            so.width = 800
            so.height = 500
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "ConfigManager exists")
            cm.loadSettings('{"keybinding": "F12", "gesturesEnabled": false, "gestureFingers": 3}')
            so.configManager = cm
            so.open = true
            tryCompare(so, "visible", true)
            so.loadCurrentSettings()

            let applyProc = findChild(so, "applyProc")
            let applyOut = findChild(so, "applyProcStdout")
            let discardProc = findChild(so, "discardProc")
            let discardOut = findChild(so, "discardProcStdout")
            let retryBtn = findChild(so, "applyRetryBtn")
            let discardBtn = findChild(so, "applyDiscardBtn")
            verify(!!applyProc && !!applyOut && !!discardProc && !!discardOut && !!retryBtn && !!discardBtn)

            so.applyKeybindingDirectly("CTRL + SPACE", false)
            let beforeCmd = applyProc.command
            applyOut.simulate(JSON.stringify({
                success: false,
                partial: true,
                journal_mismatch: true,
                can_restore: false,
                can_discard_recovery: true,
                error: "Configuration changed outside OmaGuake"
            }))

            compare(so.currentKeybinding, "F12")
            compare(cm.keybinding, "F12")
            compare(so.applyResultDialogOpen, true)
            compare(so.applyResultCanRetry, false)
            compare(so.applyResultCanRestore, false)
            compare(so.applyResultCanDiscard, true)
            compare(retryBtn.visible, false)
            compare(discardBtn.visible, true)

            // Blind retry must be blocked while journal mismatch is unresolved.
            applyProc.command = ["sentinel"]
            so.retryLastApply()
            compare(applyProc.command[0], "sentinel")

            // Explicit discard-recovery clears recovery and closes the dialog without saving unapplied settings.
            so.discardPendingRecovery()
            compare(discardProc.command[1], "discard-recovery")
            discardOut.simulate(JSON.stringify({ success: true }))
            compare(so.applyResultDialogOpen, false)
            compare(so.hasPendingRestore, false)
            compare(so.applyResultCanDiscard, false)
            compare(cm.keybinding, "F12")

            so.destroy()
        }

        function test_gestureConflictPropagatesRewriteFilesAndRePromptsOnUndisclosed() {
            let so = createSettingsOverlay(root)
            so.width = 800
            so.height = 500
            let cm = createTemporaryObject(configManagerComponent, root)
            verify(!!cm, "ConfigManager exists")
            cm.loadSettings('{"keybinding": "F12", "gesturesEnabled": false, "gestureFingers": 3}')
            so.configManager = cm
            so.open = true
            tryCompare(so, "visible", true)
            so.loadCurrentSettings()

            let statusOut = findChild(so, "statusProcStdout")
            let applyProc = findChild(so, "applyProc")
            let applyOut = findChild(so, "applyProcStdout")
            verify(!!applyProc && !!applyOut)

            let initialTargets = [
                {
                    path: "/hypr/input.lua",
                    resolved: "/hypr/input.lua",
                    identity: [1, 100, 50, 33188, 1000, 1000, null],
                    content_sha256: "aaaa",
                    planned_sha256: "bbbb"
                },
                {
                    path: "/hypr/t2-trackpad.lua",
                    resolved: "/hypr/t2-trackpad.lua",
                    identity: [2, 100, 50, 33188, 1000, 1000, null],
                    content_sha256: "cccc",
                    planned_sha256: "dddd"
                }
            ]
            so.suggestedGestureConflict = true
            so.suggestedGestureConflictMessage = "Conflicts in input.lua and t2-trackpad.lua"
            so.suggestedGestureRewriteTargets = initialTargets

            // Approve replacing disclosed targets -> passes full target bindings to apply CLI.
            so.applyGesturesDirectly(true, 3, true, so.suggestedGestureRewriteTargets)
            compare(applyProc.command[8], JSON.stringify(initialTargets))

            // If an undisclosed conflicting file or modified target appeared meanwhile,
            // apply returns conflict_type: gesture and re-opens the dialog with updated targets.
            let updatedTargets = initialTargets.concat([{
                path: "/hypr/extra.lua",
                resolved: "/hypr/extra.lua",
                identity: [3, 100, 50, 33188, 1000, 1000, null],
                content_sha256: "eeee",
                planned_sha256: "ffff"
            }])
            applyOut.simulate(JSON.stringify({
                success: false,
                partial: false,
                conflict_type: "gesture",
                error: "3-finger swipe up in input.lua, t2-trackpad.lua, extra.lua",
                rewrite_targets: updatedTargets
            }))
            compare(so.gestureConflictDialogOpen, true)
            compare(so.suggestedGestureRewriteTargets.length, 3)
            compare(so.suggestedGestureRewriteTargets[2].resolved, "/hypr/extra.lua")
            compare(so.gesturesEnabled, false)

            // Missing or non-array approval payload must never launch a gesture replacement.
            applyProc.command = ["sentinel"]
            so.applyGesturesDirectly(true, 3, true)
            compare(applyProc.command[0], "sentinel")
            compare(so.gesturesEnabled, false)

            so.applyGesturesDirectly(true, 3, true, { bad: true })
            compare(applyProc.command[0], "sentinel")
            compare(so.gesturesEnabled, false)

            so.destroy()
        }
    }
}
