import QtQuick
import QtTest
import Quickshell
import qs.Commons as Commons

import ".."

Item {
    id: root
    width: 800
    height: 600

    Component {
        id: terminalViewComponent
        TerminalView {}
    }

    Component {
        id: tab3Component
        TerminalView { tabId: "3" }
    }

    SignalSpy { id: titleSpy; signalName: "titleUpdated" }
    SignalSpy { id: commandSpy; signalName: "commandUpdated" }
    SignalSpy { id: processSpy; signalName: "processExited" }
    SignalSpy { id: newTabSpy; signalName: "newTabRequested" }
    SignalSpy { id: closeTabSpy; signalName: "closeTabRequested" }
    SignalSpy { id: nextTabSpy; signalName: "nextTabRequested" }
    SignalSpy { id: previousTabSpy; signalName: "previousTabRequested" }
    SignalSpy { id: switchTabSpy; signalName: "switchTabNumberRequested" }
    SignalSpy { id: toggleSpy; signalName: "toggleRequested" }
    SignalSpy { id: increaseHeightSpy; signalName: "increaseHeightRequested" }
    SignalSpy { id: decreaseHeightSpy; signalName: "decreaseHeightRequested" }

    TestCase {
        name: "TerminalViewTests"
        when: windowShown

        // Find a shimmed Process by matching a fragment of its argv (doPaste
        // rewrites the command to a sh -c wrapper containing wl-paste).
        function findProc(fragment) {
            let procs = Quickshell.shimProcesses
            for (let i = procs.length - 1; i >= 0; i--) {
                let c = procs[i].command
                if (c && String(c).indexOf(fragment) !== -1)
                    return procs[i]
            }
            return null
        }

        // qmltest key events arrive corrupted on this Qt build (key 0, mods =
        // char ascii), so the shortcut chain is exercised by calling
        // TerminalView.handleTerminalKey directly with a duck-typed event.
        function keyEvent(key, mods) {
            return { key: key, modifiers: mods, accepted: false }
        }

        function init() {
            // Registry arrays are global; scope them to the test being run.
            Quickshell.shimProcesses = []
            Quickshell.shimStdio = []
            Quickshell.shimTermWidgets = []
            Quickshell.execLog = []
        }

        function test_componentExists() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
        }

        function test_defaultProperties() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            compare(tv.tabId, "")
            compare(tv.activeTab, false)
            compare(tv.cardOpacity, 1.0)
            compare(tv.toggleKeybinding, "")
            compare(tv.lastCommand, "")
            compare(tv.clipboardBinds, null)
        }

        function test_matchKeyBind() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let binds = [{ modmask: 64, key: "c" }, { modmask: 4, key: "INSERT" }]
            compare(tv.matchKeyBind({ key: Qt.Key_C, modifiers: Qt.MetaModifier }, binds), true)
            compare(tv.matchKeyBind({ key: Qt.Key_Insert, modifiers: Qt.ControlModifier }, binds), true)
            compare(tv.matchKeyBind({ key: Qt.Key_C, modifiers: Qt.ControlModifier }, binds), false)
            compare(tv.matchKeyBind({ key: Qt.Key_D, modifiers: Qt.MetaModifier }, binds), false)
            compare(tv.matchKeyBind({ key: Qt.Key_C, modifiers: Qt.MetaModifier }, []), false)
            compare(tv.matchKeyBind({ key: Qt.Key_C, modifiers: Qt.MetaModifier }, null), false)
        }

        function test_matchChord() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            compare(tv.matchChord({ key: Qt.Key_Space, modifiers: Qt.MetaModifier }, "SUPER+SPACE"), true)
            compare(tv.matchChord({ key: Qt.Key_V, modifiers: Qt.ControlModifier | Qt.ShiftModifier }, "CTRL+SHIFT+V"), true)
            compare(tv.matchChord({ key: Qt.Key_F5, modifiers: 0 }, "F5"), true)
            compare(tv.matchChord({ key: Qt.Key_Space, modifiers: Qt.AltModifier }, "SUPER+SPACE"), false)
            compare(tv.matchChord({ key: Qt.Key_Space, modifiers: Qt.MetaModifier }, ""), false)
            compare(tv.matchChord({ key: Qt.Key_Space, modifiers: Qt.MetaModifier }, null), false)
        }

        function test_matchChordPlusMinus() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            compare(tv.matchChord({ key: Qt.Key_Equal, modifiers: Qt.ControlModifier | Qt.ShiftModifier }, "CTRL+SHIFT++"), true)
            compare(tv.matchChord({ key: Qt.Key_Minus, modifiers: Qt.ControlModifier }, "CTRL+-"), true)
            compare(tv.matchChord({ key: Qt.Key_Minus, modifiers: Qt.MetaModifier }, "CTRL+-"), false)
        }

        function test_matchesAny() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let pairs = [[Qt.MetaModifier, Qt.Key_C]]
            compare(tv.matchesAny({ key: Qt.Key_C, modifiers: Qt.MetaModifier }, pairs), true)
            compare(tv.matchesAny({ key: Qt.Key_C, modifiers: Qt.MetaModifier | Qt.ShiftModifier }, pairs), true)
            compare(tv.matchesAny({ key: Qt.Key_C, modifiers: Qt.ControlModifier }, pairs), false)
            compare(tv.matchesAny({ key: Qt.Key_V, modifiers: Qt.MetaModifier }, pairs), false)
        }

        function test_checkIsCopyFallbacks() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            compare(tv.checkIsCopy({ key: Qt.Key_C, modifiers: Qt.MetaModifier }), true)
            compare(tv.checkIsCopy({ key: Qt.Key_C, modifiers: Qt.ControlModifier | Qt.ShiftModifier }), true)
            compare(tv.checkIsCopy({ key: Qt.Key_Insert, modifiers: Qt.ControlModifier }), true)
            compare(tv.checkIsCopy({ key: Qt.Key_C, modifiers: Qt.ControlModifier }), false)
        }

        function test_checkIsPasteFallbacks() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            compare(tv.checkIsPaste({ key: Qt.Key_V, modifiers: Qt.MetaModifier }), true)
            compare(tv.checkIsPaste({ key: Qt.Key_V, modifiers: Qt.ControlModifier | Qt.ShiftModifier }), true)
            compare(tv.checkIsPaste({ key: Qt.Key_Insert, modifiers: Qt.ShiftModifier }), true)
            compare(tv.checkIsPaste({ key: Qt.Key_V, modifiers: Qt.ControlModifier }), false)
        }

        function test_checkIsCopyUsesClipboardBinds() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            tv.clipboardBinds = { copy: [{ modmask: 64, key: "x" }], paste: [{ modmask: 8, key: "v" }] }
            compare(tv.checkIsCopy({ key: Qt.Key_X, modifiers: Qt.MetaModifier }), true)
            compare(tv.checkIsPaste({ key: Qt.Key_V, modifiers: Qt.AltModifier }), true)
        }

        function test_pluginDirResolvesToProjectDir() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            verify(tv.pluginDir.endsWith("/omaguake"))
        }

        function test_sessionBootstrapped() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            let session = widget.session
            verify(!!session, "Object exists")
            compare(session.shellProgram, tv.pluginDir + "/scripts/tmux-session.sh")
            compare(session.args.join(","), "omaguake_tab_1,attach")
            compare(session.startCount, 1)
            compare(session.keyBindings, "default")
        }

        function test_sessionArgsFollowTabId() {
            let tv = createTemporaryObject(tab3Component, root)
            verify(!!tv, "Component exists")
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            compare(widget.session.args.join(","), "omaguake_tab_3,attach")
        }

        function test_queryPaneStateBuildsCommand() {
            let tv = createTemporaryObject(tab3Component, root)
            verify(!!tv, "Component exists")
            tv.queryPaneState()
            let proc = findProc("session-manager.py")
            verify(!!proc, "Object exists")
            compare(proc.running, true)
            verify(proc.command.join(" ").indexOf("query omaguake_tab_3") !== -1)
            // Guard: a second request while running must not restart it.
            let cmdBefore = proc.command.join(" ")
            tv.queryPaneState()
            compare(proc.command.join(" "), cmdBefore)
        }

        function test_paneStateStreamUpdatesTitleAndCommand() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            titleSpy.target = tv
            commandSpy.target = tv
            titleSpy.clear()
            commandSpy.clear()
            let proc = findProc("session-manager.py")
            verify(!!proc, "Object exists")
            proc.stdout.simulate('{"cwd": "/home/bram/dev", "command": "vim"}')
            tryCompare(titleSpy, "count", 1)
            compare(titleSpy.signalArguments[0][0], "/home/bram/dev")
            tryCompare(commandSpy, "count", 1)
            compare(tv.lastCommand, "vim")
            // Same command again: no duplicate commandUpdated.
            proc.stdout.simulate('{"cwd": "/home/bram/dev", "command": "vim"}')
            tryCompare(titleSpy, "count", 2)
            compare(commandSpy.count, 1)
            // Shell processes are filtered out of lastCommand.
            proc.stdout.simulate('{"cwd": "/home/bram/dev", "command": "bash"}')
            compare(commandSpy.count, 1)
        }

        function test_paneStateStreamIgnoresGarbage() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            titleSpy.target = tv
            titleSpy.clear()
            let proc = findProc("session-manager.py")
            verify(!!proc, "Object exists")
            proc.stdout.simulate("not json at all")
            proc.stdout.simulate("")
            compare(titleSpy.count, 0)
            compare(tv.lastCommand, "")
        }

        function test_doPasteIdleStartsProcess() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let proc = findProc("wl-paste")
            verify(!!proc, "Object exists")
            compare(proc.running, false)
            tv.doPaste()
            compare(proc.running, true)
            verify(proc.command.join(" ").indexOf("omaguake_tab_1") !== -1)
        }

        function test_doPasteBusyUsesClipboardFallback() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let proc = findProc("wl-paste")
            verify(!!proc, "Object exists")
            proc.running = true
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            tv.doPaste()
            compare(widget.pasteClipboardCalls, 1)
        }

        function test_pasteProcFailureUsesClipboardFallback() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let proc = findProc("wl-paste")
            verify(!!proc, "Object exists")
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            proc.exited(1, 0)
            compare(widget.pasteClipboardCalls, 1)
        }

        function test_pasteStreamSendsTextToSession() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let proc = findProc("wl-paste")
            verify(!!proc, "Object exists")
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            proc.stdout.simulate("pasted text")
            compare(widget.session.sentText.length, 1)
            compare(widget.session.sentText[0], "pasted text")
        }

        function test_sessionFinishedEmitsProcessExited() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            processSpy.target = tv
            processSpy.clear()
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            widget.session.finished()
            tryCompare(processSpy, "count", 1)
        }

        function test_cancelTmuxCopyModeExecs() {
            let tv = createTemporaryObject(tab3Component, root)
            verify(!!tv, "Component exists")
            tv.cancelTmuxCopyMode()
            verify(Quickshell.execLog.some(function (e) {
                return e.indexOf("if-shell") !== -1 && e.indexOf("omaguake_tab_3") !== -1
            }))
        }

        function test_marginStripClickCancelsCopyMode() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            tv.width = 400
            tv.height = 300
            let strip = findChild(tv, "leftMarginStrip")
            verify(!!strip, "Object exists")
            mouseClick(strip, 5, 150)
            verify(Quickshell.execLog.some(function (e) {
                return e.indexOf("if-shell") !== -1
            }))
        }

        function test_marginStripColorsTrackFollowTheme() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            // follow-theme on: strips match the theme surface (unchanged behavior).
            let left = findChild(tv, "leftMarginStrip")
            let right = findChild(tv, "rightMarginStrip")
            verify(!!left && !!right, "Object exists")
            compare(left.color, Commons.Color.background)
            compare(right.color, Commons.Color.background)
            // off: strips must match the terminal's base-scheme background,
            // otherwise they read as darker side bars (the reported bug).
            tv.followTheme = false
            compare(left.color, tv.baseSchemeBackground)
            compare(right.color, tv.baseSchemeBackground)
            // Anti-tautology: pin the constants to the fixture's literals
            // (scripts/test_sync_theme.py pins the fixture to the scheme file).
            compare(tv.baseSchemeBackground, "#2c2c2c")
            compare(tv.baseSchemeForeground, "#dcdccc")
        }

        function test_followThemeOffRestoresBaseScheme() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            // On: terminal carries the live theme colors.
            compare(String(widget.lastBackground), String(Commons.Color.background))
            // Off: the handler must re-push the base scheme, not just flip
            // the flag - OSC resets cannot undo these API-set colors.
            tv.followTheme = false
            compare(String(widget.lastBackground), String(tv.baseSchemeBackground))
            compare(String(widget.lastForeground), String(tv.baseSchemeForeground))
            compare(String(widget.lastCursorColor), String(tv.baseSchemeForeground))
        }

        function test_activeTabRefreshesTerminal() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            let before = widget.updateImageCalls
            tv.activeTab = true
            tryCompare(widget, "updateImageCalls", before + 1)
        }

        function test_cardOpacityReloadsColors() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            let before = widget.updateImageCalls
            tv.cardOpacity = 0.5
            tryCompare(widget, "updateImageCalls", before + 1)
            compare(String(widget.fillColor), "#00000000")
        }

        function test_toggleKeybindingEmitsToggle() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            tv.width = 400
            tv.height = 300
            tv.activeTab = true
            tv.toggleKeybinding = "SUPER+G"
            toggleSpy.target = tv
            toggleSpy.clear()
            let ev = keyEvent(Qt.Key_G, Qt.MetaModifier)
            tv.handleTerminalKey(ev)
            compare(toggleSpy.count, 1)
            compare(ev.accepted, true)
        }

        function test_copyShortcutCopiesAndPipes() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            tv.width = 400
            tv.height = 300
            tv.activeTab = true
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            tv.handleTerminalKey(keyEvent(Qt.Key_C, Qt.MetaModifier))
            compare(widget.copyClipboardCalls, 1)
            verify(Quickshell.execLog.some(function (e) {
                return e.indexOf("copy-pipe-no-clear") !== -1
            }))
        }

        function test_pasteShortcutStartsPaste() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            tv.width = 400
            tv.height = 300
            tv.activeTab = true
            tv.handleTerminalKey(keyEvent(Qt.Key_V, Qt.MetaModifier))
            let proc = findProc("wl-paste")
            verify(!!proc, "Object exists")
            tryCompare(proc, "running", true)
        }

        function test_ctrlShiftTabShortcuts() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            tv.width = 400
            tv.height = 300
            tv.activeTab = true
            newTabSpy.target = tv
            closeTabSpy.target = tv
            increaseHeightSpy.target = tv
            decreaseHeightSpy.target = tv
            newTabSpy.clear()
            closeTabSpy.clear()
            increaseHeightSpy.clear()
            decreaseHeightSpy.clear()
            let mods = Qt.ControlModifier | Qt.ShiftModifier
            tv.handleTerminalKey(keyEvent(Qt.Key_T, mods))
            compare(newTabSpy.count, 1)
            tv.handleTerminalKey(keyEvent(Qt.Key_W, mods))
            compare(closeTabSpy.count, 1)
            tv.handleTerminalKey(keyEvent(Qt.Key_Minus, mods))
            compare(decreaseHeightSpy.count, 1)
            tv.handleTerminalKey(keyEvent(Qt.Key_Equal, mods))
            compare(increaseHeightSpy.count, 1)
        }

        function test_ctrlTabNavigationShortcuts() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            tv.width = 400
            tv.height = 300
            tv.activeTab = true
            nextTabSpy.target = tv
            previousTabSpy.target = tv
            switchTabSpy.target = tv
            nextTabSpy.clear()
            previousTabSpy.clear()
            switchTabSpy.clear()
            tv.handleTerminalKey(keyEvent(Qt.Key_Tab, Qt.ControlModifier))
            compare(nextTabSpy.count, 1)
            tv.handleTerminalKey(keyEvent(Qt.Key_Tab, Qt.ControlModifier | Qt.ShiftModifier))
            compare(previousTabSpy.count, 1)
            tv.handleTerminalKey(keyEvent(Qt.Key_3, Qt.ControlModifier))
            compare(switchTabSpy.count, 1)
            compare(switchTabSpy.signalArguments[0][0], 3)
        }

        function test_termLostFocusRefocusesActiveTerminal() {
            let tv = createTemporaryObject(terminalViewComponent, root)
            verify(!!tv, "Component exists")
            tv.width = 400
            tv.height = 300
            tv.activeTab = true
            let widget = Quickshell.shimTermWidgets[0]
            verify(!!widget, "Object exists")
            widget.forceActiveFocus()
            tryCompare(widget, "activeFocus", true)
            widget.termLostFocus()
            tryCompare(widget, "activeFocus", true)
        }
    }
}
