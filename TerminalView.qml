import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import QMLTermWidget

Item {
  id: root

  property string tabId: ""
  property bool activeTab: false
  // When false the terminal keeps its base qmltermwidget scheme instead of
  // the Omarchy theme palette (set at creation and on config change).
  property bool followTheme: true

  property string lastCommand: ""

  signal titleUpdated(string newTitle)
  signal commandUpdated(string commandText)
  // QMLTermSession.finished carries no exit status; there is no code to pass.
  signal processExited()

  signal newTabRequested()
  signal closeTabRequested()

  // Set true when this item is being torn down (plugin reload / shell
  // restart). qmltermwidget kills its child (the tmux attach client) when
  // the session object is destroyed, which fires session.onFinished. That
  // exit is NOT the pane closing, so it must not trigger the auto-close
  // path, or teardown would tmux-kill the very session we persist across
  // reloads (and with it every other tab, via tmux exit-empty).
  property bool _destroying: false
  signal nextTabRequested()
  signal previousTabRequested()
  signal switchTabNumberRequested(int tabNumber)
  signal toggleRequested()
  signal increaseHeightRequested()
  signal decreaseHeightRequested()

  property string toggleKeybinding: ""
  property real cardOpacity: 1.0

  onCardOpacityChanged: {
    root.reloadColorScheme()
  }

  // The widget colors are set imperatively, so flipping follow-theme must
  // re-apply (or restore) them right away - otherwise the terminal keeps
  // the previous palette until the next theme change or new session,
  // mismatching the declaratively-bound margin strips.
  onFollowThemeChanged: {
    root.reloadColorScheme()
  }


  function queryPaneState() {
    if (!paneQueryProc.running) {
      paneQueryProc.command = [root.pluginDir + "/scripts/session-manager.py", "query", "omaguake_tab_" + (root.tabId || "1")]
      paneQueryProc.running = true
    }
  }

  // The key chord chain is exposed as a function: qmltest key event delivery
  // is broken in this Qt build (events arrive with key 0), so tests call this
  // directly with a plain {key, modifiers, accepted} object.
  function handleTerminalKey(event) {
      if (root.toggleKeybinding && root.matchChord(event, root.toggleKeybinding)) {
        root.toggleRequested()
        event.accepted = true
        return
      }

      var isCopy = root.checkIsCopy(event)
      var isPaste = root.checkIsPaste(event)

      if (isCopy) {
        terminal.copyClipboard()
        var sessionName = "omaguake_tab_" + (root.tabId || "1")
        Quickshell.execDetached([
          "tmux", "-L", "omaguake", "send-keys", "-t", sessionName,
          "-X", "copy-pipe-no-clear", "wl-copy"
        ])
        event.accepted = true
        return
      } else if (isPaste) {
        root.doPaste()
        event.accepted = true
        return
      }

      // Tab Management & Panel Height Shortcuts
      if (event.modifiers & Qt.ControlModifier) {
        if (!(event.modifiers & (Qt.AltModifier | Qt.MetaModifier))) {
          if (event.modifiers & Qt.ShiftModifier) {
            if (event.key === Qt.Key_Plus || event.key === Qt.Key_Equal) {
              root.increaseHeightRequested()
              event.accepted = true
              return
            } else if (event.key === Qt.Key_Minus || event.key === Qt.Key_Underscore) {
              root.decreaseHeightRequested()
              event.accepted = true
              return
            } else if (event.key === Qt.Key_T) {
              root.newTabRequested()
              event.accepted = true
              return
            } else if (event.key === Qt.Key_W) {
              root.closeTabRequested()
              event.accepted = true
              return
            }
          }
          // Plain Ctrl+W / Ctrl+T are readline bindings (delete word,
          // transpose chars): pass them to the shell instead of killing tabs.
          if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            if (event.modifiers & Qt.ShiftModifier || event.key === Qt.Key_Backtab) {
              root.previousTabRequested()
            } else {
              root.nextTabRequested()
            }
            event.accepted = true
            return
          } else if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9 && !(event.modifiers & Qt.ShiftModifier)) {
            var tabNum = (event.key - Qt.Key_1) + 1
            root.switchTabNumberRequested(tabNum)
            event.accepted = true
            return
          }
        }
      }

      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
        immediateQueryTimer.restart()
      }
  }

  Process {
    id: paneQueryProc
    command: [root.pluginDir + "/scripts/session-manager.py", "query", "omaguake_tab_" + (root.tabId || "1")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (raw.length > 0) {
          try {
            var data = JSON.parse(raw)
            if (data) {
              if (data.cwd) {
                root.titleUpdated(data.cwd)
              }
              if (data.command && data.command !== "bash" && data.command !== "sh" && data.command !== "zsh" && data.command !== "fish" && data.command !== "tmux") {
                if (!root.lastCommand || root.lastCommand !== data.command) {
                  root.lastCommand = data.command
                  root.commandUpdated(data.command)
                }
              }
            }
          } catch(e) {}
        }
      }
    }
  }

  Timer {
    id: immediateQueryTimer
    interval: 50
    repeat: false
    onTriggered: root.queryPaneState()
  }

  // Poll tmux pane state at a relaxed cadence, only while this tab is the
  // visible/active one. A 500ms subprocess spawn per tab is wasteful; titles
  // update on <Enter> via immediateQueryTimer, so a slower poll suffices.
  Timer {
    id: procCheckTimer
    interval: 1500
    repeat: true
    running: root.activeTab && root.visible
    onTriggered: root.queryPaneState()
  }

  property var clipboardBinds: null

  function matchKeyBind(event, bindList) {
    if (!bindList || !bindList.length) return false
    for (var i = 0; i < bindList.length; i++) {
      var item = bindList[i]
      var modmask = item.modmask || 0
      var keyStr = String(item.key || "").trim().toUpperCase()

      // Convert modmask bits: 64 -> Meta, 4 -> Control, 1 -> Shift, 8 -> Alt
      var expectedMods = 0
      if (modmask & 64) expectedMods |= Qt.MetaModifier
      if (modmask & 4)  expectedMods |= Qt.ControlModifier
      if (modmask & 1)  expectedMods |= Qt.ShiftModifier
      if (modmask & 8)  expectedMods |= Qt.AltModifier

      var activeMods = event.modifiers & (Qt.MetaModifier | Qt.ControlModifier | Qt.ShiftModifier | Qt.AltModifier)
      if (activeMods !== expectedMods) continue

      var matchesKey = false
      if (keyStr.length === 1 && keyStr >= "A" && keyStr <= "Z") {
        matchesKey = (event.key === (Qt.Key_A + (keyStr.charCodeAt(0) - 65)))
      } else if (keyStr.length === 1 && keyStr >= "0" && keyStr <= "9") {
        matchesKey = (event.key === (Qt.Key_0 + (keyStr.charCodeAt(0) - 48)))
      } else if (keyStr === "INSERT") {
        matchesKey = (event.key === Qt.Key_Insert)
      } else if (keyStr === "DELETE") {
        matchesKey = (event.key === Qt.Key_Delete)
      } else if (keyStr === "RETURN" || keyStr === "ENTER") {
        matchesKey = (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
      } else if (keyStr === "SPACE") {
        matchesKey = (event.key === Qt.Key_Space)
      } else if (keyStr === "BACKSPACE") {
        matchesKey = (event.key === Qt.Key_Backspace)
      }

      if (matchesKey) return true
    }
    return false
  }

  function matchChord(event, chordStr) {
    if (!chordStr || !chordStr.trim()) return false
    var trimmed = chordStr.trim().toUpperCase()
    var hasTrailingPlus = /(?:^|\+)\s*\+$/.test(trimmed)
    var body = hasTrailingPlus ? trimmed.replace(/\+\s*$/, "") : trimmed
    var parts = body.split("+").map(function(s) { return s.trim() }).filter(function(s) { return s.length > 0 })
    if (hasTrailingPlus) parts.push("+")

    var expectedMods = 0
    var expectedKeyStr = ""
    for (var i = 0; i < parts.length; i++) {
      var p = parts[i]
      if (p === "CTRL" || p === "CONTROL") expectedMods |= Qt.ControlModifier
      else if (p === "ALT") expectedMods |= Qt.AltModifier
      else if (p === "SUPER" || p === "META") expectedMods |= Qt.MetaModifier
      else if (p === "SHIFT") expectedMods |= Qt.ShiftModifier
      else expectedKeyStr = p
    }

    var activeMods = event.modifiers & (Qt.MetaModifier | Qt.ControlModifier | Qt.ShiftModifier | Qt.AltModifier)
    if (activeMods !== expectedMods) return false

    var k = event.key
    if (expectedKeyStr === "+" || expectedKeyStr === "PLUS" || expectedKeyStr === "EQUAL" || expectedKeyStr === "=") return (k === Qt.Key_Plus || k === Qt.Key_Equal)
    if (expectedKeyStr === "-" || expectedKeyStr === "MINUS" || expectedKeyStr === "UNDERSCORE" || expectedKeyStr === "_") return (k === Qt.Key_Minus || k === Qt.Key_Underscore)
    if (expectedKeyStr === "SPACE") return (k === Qt.Key_Space)
    if (expectedKeyStr === "GRAVE" || expectedKeyStr === "`" || expectedKeyStr === "~") return (k === Qt.Key_QuoteLeft || k === Qt.Key_AsciiTilde)
    if (expectedKeyStr === "RETURN" || expectedKeyStr === "ENTER") return (k === Qt.Key_Return || k === Qt.Key_Enter)
    if (expectedKeyStr === "TAB") return (k === Qt.Key_Tab || k === Qt.Key_Backtab)
    if (expectedKeyStr === "ESCAPE" || expectedKeyStr === "ESC") return (k === Qt.Key_Escape)
    if (expectedKeyStr === "BACKSPACE") return (k === Qt.Key_Backspace)
    if (expectedKeyStr === "UP") return (k === Qt.Key_Up)
    if (expectedKeyStr === "DOWN") return (k === Qt.Key_Down)
    if (expectedKeyStr === "LEFT") return (k === Qt.Key_Left)
    if (expectedKeyStr === "RIGHT") return (k === Qt.Key_Right)
    if (expectedKeyStr === "PAGEUP") return (k === Qt.Key_PageUp)
    if (expectedKeyStr === "PAGEDOWN") return (k === Qt.Key_PageDown)
    if (expectedKeyStr === "HOME") return (k === Qt.Key_Home)
    if (expectedKeyStr === "END") return (k === Qt.Key_End)
    if (expectedKeyStr.indexOf("F") === 0 && expectedKeyStr.length >= 2) {
      var fNum = parseInt(expectedKeyStr.slice(1), 10)
      if (fNum >= 1 && fNum <= 12) return (k === (Qt.Key_F1 + fNum - 1))
    }
    if (expectedKeyStr.length === 1 && expectedKeyStr >= "A" && expectedKeyStr <= "Z") {
      return (k === (Qt.Key_A + (expectedKeyStr.charCodeAt(0) - 65)))
    }
    if (expectedKeyStr.length === 1 && expectedKeyStr >= "0" && expectedKeyStr <= "9") {
      return (k === (Qt.Key_0 + (expectedKeyStr.charCodeAt(0) - 48)))
    }
    if (event.text && event.text.toUpperCase() === expectedKeyStr) return true
    return false
  }

  // Shared shape for the standard fallback chords: [modifier mask, key].
  function matchesAny(event, pairs) {
    for (var i = 0; i < pairs.length; i++) {
      if ((event.modifiers & pairs[i][0]) === pairs[i][0] && event.key === pairs[i][1])
        return true
    }
    return false
  }

  function checkIsCopy(event) {
    if (clipboardBinds && clipboardBinds.copy && matchKeyBind(event, clipboardBinds.copy)) {
      return true
    }
    // Standard terminal fallbacks: Super+C, Ctrl+Shift+C, Ctrl+Insert
    return matchesAny(event, [
      [Qt.MetaModifier, Qt.Key_C],
      [Qt.ControlModifier | Qt.ShiftModifier, Qt.Key_C],
      [Qt.ControlModifier, Qt.Key_Insert]
    ])
  }

  function checkIsPaste(event) {
    if (clipboardBinds && clipboardBinds.paste && matchKeyBind(event, clipboardBinds.paste)) {
      return true
    }
    // Standard terminal fallbacks: Super+V, Ctrl+Shift+V, Shift+Insert
    return matchesAny(event, [
      [Qt.MetaModifier, Qt.Key_V],
      [Qt.ControlModifier | Qt.ShiftModifier, Qt.Key_V],
      [Qt.ShiftModifier, Qt.Key_Insert]
    ])
  }

  Process {
    id: pasteProc
    command: ["wl-paste", "--no-newline"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var str = String(text || "")
        if (str.length > 0) {
          if (terminal && typeof terminal.bracketedPasteMode === "function" && terminal.bracketedPasteMode()) {
            termSession.sendText("\u001b[200~" + str + "\u001b[201~")
          } else {
            termSession.sendText(str)
          }
        }
      }
    }
    onExited: function(exitCode, exitStatus) {
      if (exitCode !== 0) {
        terminal.pasteClipboard()
      }
    }
  }

  function doPaste() {
    var sessionName = "omaguake_tab_" + (root.tabId || "1")
    if (!pasteProc.running) {
      pasteProc.command = [
        "sh", "-c",
        "tmux -L omaguake send-keys -t \"$1\" -X cancel 2>/dev/null || true; exec wl-paste --no-newline",
        "_", sessionName
      ]
      pasteProc.running = true
    } else {
      terminal.pasteClipboard()
    }
  }

  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace("file://", "").replace(/\/$/, "")

  // Clicks that land on the decorative margin strips must behave like clicks
  // inside the terminal: return keyboard focus to the terminal and leave tmux
  // copy-mode. Without this, a click next to the text area is swallowed here
  // and the pane stays stuck in copy-mode swallowing keystrokes.
  function cancelTmuxCopyMode() {
    var sessionName = "omaguake_tab_" + (root.tabId || "1")
    Quickshell.execDetached([
      "tmux", "-L", "omaguake", "if-shell", "-F", "-t", sessionName,
      "#{pane_in_mode}", "send-keys -t " + sessionName + " -X cancel"
    ])
  }

  function focusTerminal() {
    if (root.activeTab) {
      terminal.forceActiveFocus()
    }
  }

  Rectangle {
    id: leftMarginStrip
    objectName: "leftMarginStrip"
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    width: 20
    // Must match the terminal's own background: with follow-theme off the
    // terminal reverts to the base scheme and a theme-colored strip would
    // read as a darker side bar.
    color: root.followTheme ? Commons.Color.background : root.baseSchemeBackground

    MouseArea {
      anchors.fill: parent
      onClicked: {
        root.focusTerminal()
        root.cancelTmuxCopyMode()
      }
    }
  }

  Rectangle {
    id: rightMarginStrip
    objectName: "rightMarginStrip"
    anchors.right: parent.right
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    width: 20
    color: root.followTheme ? Commons.Color.background : root.baseSchemeBackground

    MouseArea {
      anchors.fill: parent
      onClicked: {
        root.focusTerminal()
        root.cancelTmuxCopyMode()
      }
    }
  }

  QMLTermWidget {
    id: terminal
    anchors.left: leftMarginStrip.right
    anchors.right: rightMarginStrip.left
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    fillColor: "transparent"
    focus: root.activeTab
    Keys.priority: Keys.BeforeItem

    colorScheme: "DarkPastels"
    font.family: (Style.resolvedFontFamily && Style.resolvedFontFamily !== "monospace")
      ? Style.resolvedFontFamily
      : "JetBrainsMono Nerd Font"
    // Follow the shell's base font size instead of a hardcoded 10pt.
    font.pointSize: Math.max(8, Math.round(10 * Style.fontScale))

    session: QMLTermSession {
      id: termSession
      initialWorkingDirectory: Quickshell.env("HOME") || "."

      onFinished: {
        if (!root._destroying) {
          root.processExited()
        }
      }
    }

    Keys.onPressed: function(event) { root.handleTerminalKey(event) }

    Component.onCompleted: {
      var wrapperScript = root.pluginDir + "/scripts/tmux-session.sh"
      var sessionName = "omaguake_tab_" + (root.tabId || "1")
      if (typeof termSession.setKeyBindings === "function") {
        termSession.setKeyBindings("default")
      }
      if (typeof termSession.setShellProgram === "function") {
        termSession.setShellProgram(wrapperScript)
      }
      if (typeof termSession.setArgs === "function") {
        termSession.setArgs([sessionName, "attach"])
      }
      termSession.startShellProgram()
      root.reloadColorScheme()
      immediateQueryTimer.restart()
      if (root.activeTab) {
        root.refreshTerminal()
        terminal.forceActiveFocus()
      }
    }
  }

  // MouseArea removed to prevent deselection on click
  // (a MouseArea over the terminal steals presses from qmltermwidget; the
  // margin strips above intentionally forward clicks, the terminal area does
  // not need any QML-side click handling at all).

  // QQC2 buttons in the tab bar (pin, +, settings, hide) take Qt active
  // focus on click. The `focus: root.activeTab` binding cannot reclaim it
  // (the bound value never changes), and qmltermwidget's TerminalDisplay
  // never re-grabs focus on mouse press, so keystrokes stay stranded on the
  // button. Re-assert focus whenever the active visible terminal loses it.
  Connections {
    target: terminal
    function onTermLostFocus() {
      if (root.activeTab && root.visible) {
        Qt.callLater(function() { root.focusTerminal() })
      }
    }
  }

  function refreshTerminal() {
    if (terminal) {
      try {
        if (typeof terminal.updateImage === "function") {
          terminal.updateImage()
        }
      } catch(e) {}
      try {
        if (typeof terminal.updateCursor === "function") {
          terminal.updateCursor()
        }
      } catch(e) {}
      try {
        if (typeof terminal.update === "function") {
          terminal.update()
        }
      } catch(e) {}
    }
  }

  // Base scheme's own colors (DarkPastels), used to restore the terminal when
  // follow-theme is switched off. Must match the terminal's colorScheme name
  // and the scheme file at scripts/sync-theme.py BASE_SCHEME_PATH;
  // scripts/test_sync_theme.py pins these against that file.
  readonly property color baseSchemeForeground: "#dcdccc"
  readonly property color baseSchemeBackground: "#2c2c2c"

  // Re-applies the live theme palette to the terminal. The palette itself
  // arrives via OSC 4/10/11 bytes written to the pty by sync-theme.py; this
  // covers the qmltermwidget-level colors (background/foreground/cursor).
  function reloadColorScheme() {
    if (!terminal) return
    if (root.followTheme) {
      if (typeof terminal.setBackgroundColor === "function" && Commons.Color.background) {
        terminal.setBackgroundColor(Commons.Color.background)
      }
      if (typeof terminal.setForegroundColor === "function" && Commons.Color.foreground) {
        terminal.setForegroundColor(Commons.Color.foreground)
      }
      if (typeof terminal.setKeyboardCursorColor === "function" && Commons.Color.accent) {
        terminal.setKeyboardCursorColor(false, Commons.Color.accent)
      }
      if (typeof terminal.fillColor !== "undefined") {
        terminal.fillColor = "transparent"
      }

      root.refreshTerminal()
    } else {
      // Follow-theme off: the widget-level colors set through the API above
      // are not undone by sync-theme.py's OSC 10/11 (the API layer wins over
      // the emulation default, verified live), so push the base scheme's own
      // colors back through that same API. The scheme defines no cursor
      // color, so qtermwidget falls back to its foreground. These constants
      // must match the terminal's colorScheme; scripts/test_sync_theme.py
      // pins them against the scheme file.
      if (typeof terminal.setBackgroundColor === "function") {
        terminal.setBackgroundColor(root.baseSchemeBackground)
      }
      if (typeof terminal.setForegroundColor === "function") {
        terminal.setForegroundColor(root.baseSchemeForeground)
      }
      if (typeof terminal.setKeyboardCursorColor === "function") {
        terminal.setKeyboardCursorColor(false, root.baseSchemeForeground)
      }
    }
  }

  Connections {
    target: Commons.Color
    function onBackgroundChanged() {
      if (root.followTheme && terminal && typeof terminal.setBackgroundColor === "function" && Commons.Color.background) {
        terminal.setBackgroundColor(Commons.Color.background)
      }
      recolorTimer.restart()
    }
    function onForegroundChanged() {
      if (root.followTheme && terminal && typeof terminal.setForegroundColor === "function" && Commons.Color.foreground) {
        terminal.setForegroundColor(Commons.Color.foreground)
      }
      recolorTimer.restart()
    }
  }

  Timer {
    id: recolorTimer
    interval: 50
    repeat: false
    onTriggered: {
      root.reloadColorScheme()
    }
  }

  Component.onDestruction: {
    root._destroying = true
  }

  onActiveTabChanged: {
    if (activeTab) {
      refreshTerminal()
      refreshTimer.count = 0
      refreshTimer.restart()
      Qt.callLater(function() { root.focusTerminal() })
    }
  }

  onVisibleChanged: {
    if (visible && activeTab) {
      refreshTerminal()
      refreshTimer.count = 0
      refreshTimer.restart()
      Qt.callLater(function() { root.focusTerminal() })
    }
  }

  Timer {
    id: refreshTimer
    interval: 60
    repeat: true
    property int count: 0
    onTriggered: {
      count++
      root.refreshTerminal()
      if (count >= 5) {
        refreshTimer.stop()
        count = 0
      }
    }
  }
}

