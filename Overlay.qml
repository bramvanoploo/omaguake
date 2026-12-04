import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "i18n.js" as I18n

Item {
  id: root

  // Injected by omarchy-shell host
  property var shell: null

  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace("file://", "").replace(/\/$/, "")

  readonly property string barPosition: (root.shell && root.shell.bar && root.shell.bar.position)
    ? String(root.shell.bar.position)
    : "top"
  readonly property bool barHidden: (root.shell && root.shell.bar)
    ? (root.shell.bar.barHidden === true)
    : false
  readonly property int liveBarSize: barHidden
    ? 0
    : ((root.shell && root.shell.bar && root.shell.bar.barSize > 0)
        ? root.shell.bar.barSize
        : ((barPosition === "left" || barPosition === "right") ? Style.bar.sizeVertical : Style.bar.sizeHorizontal))
  readonly property int topBarOffset: (barPosition === "top") ? liveBarSize : 0
  readonly property int bottomBarOffset: (barPosition === "bottom") ? liveBarSize : 0
  readonly property int leftBarOffset: (barPosition === "left") ? liveBarSize : 0
  readonly property int rightBarOffset: (barPosition === "right") ? liveBarSize : 0

  // The configured alignment, resolved to one of the three known values so
  // every consumer (placement, grip liveness, drag math) reads one value.
  readonly property string effectiveAlignment:
    (config && (config.panelAlignment === "left" || config.panelAlignment === "right"))
      ? config.panelAlignment : "center"

  // Horizontal placement of a box of `itemW` inside a `totalW` work area, for
  // the configured panel alignment. Callers pass the bar-aware work area
  // width (availableW already subtracts the left/right bar offsets), so the
  // panel stays inside the work area for any omarchy bar position.
  // `allowOverflow` is for content placement: the terminal grid keeps its
  // press-time size during a shrink drag, so it is deliberately wider than the
  // card and must hang over the free side(s) (negative x, clipped by the
  // container) instead of snapping to the leading edge.
  function alignX(totalW, itemW, allowOverflow) {
    var a = root.effectiveAlignment
    var x
    if (a === "left") return 0
    if (a === "right") x = totalW - itemW
    else x = (totalW - itemW) / 2
    x = Math.round(x)
    return allowOverflow ? x : Math.max(0, x)
  }

  property bool opened: false
  property real slideProgress: 0.0
  property bool blurActive: false

  ConfigManager {
    id: config
    objectName: "ovConfig" // findChild target for the followTheme binding test
    pluginDir: root.pluginDir
  }

  // Tab management model: starts empty, tab 1 is created on completed
  property int currentTabIndex: 0
  property int nextTabId: 1
  property var tabs: []

  readonly property string terminalIcon: "\uf489"

  // Text-role contrast variants (muted/urgent tokens fail WCAG AA as text on
  // flat themes; see SettingsOverlay.qml for the measured ratios).
  readonly property color secondaryText: Util.alpha(Commons.Color.foreground, 0.72)
  readonly property color errorText: Qt.lighter(Commons.Color.urgent, 1.6)

  // RTL languages mirror the tab strip and card chrome (config.language is a
  // binding dependency: re-evaluates when the language changes).
  LayoutMirroring.enabled: { var _lang = config.language; return I18n.isRtl() }
  LayoutMirroring.childrenInherit: true

  // Peak-end: after a dependency install the overlay confirms with a toast.
  property bool installDone: false
  function flashInstallDone(): void { installDone = true; installToastTimer.restart() }
  property var currentClipboardBinds: ({
    copy: [{ modmask: 64, key: "C" }],
    paste: [{ modmask: 64, key: "V" }]
  })

  // Theme file changes are handled by the inotifywait watcher below (it
  // covers theme.name, theme/, background/ and *colors*); the initial read
  // happens in Component.onCompleted.

  property bool _destroying: false
  property int _watcherRestarts: 0

  Timer {
    id: watcherRestartTimer
    interval: 2000
    repeat: false
    onTriggered: {
      // Cap restarts: a missing watch path or exhausted inotify limits
      // would otherwise respawn inotifywait every 2s for the whole session.
      if (!root._destroying && !omarchyThemeWatcher.running && root._watcherRestarts < 5) {
        root._watcherRestarts += 1
        omarchyThemeWatcher.running = true
        watcherHealTimer.restart()
      }
    }
  }

  // Refund the restart budget for watchers that survive: the cap should
  // only stop crash loops (death inside the heal window), not five
  // legitimate inotifywait exits spread across a long session.
  Timer {
    id: watcherHealTimer
    interval: 30000
    repeat: false
    onTriggered: {
      if (omarchyThemeWatcher.running)
        root._watcherRestarts = 0
    }
  }

  // Auto-hide the install confirmation toast.
  Timer {
    id: installToastTimer
    interval: 3000
    repeat: false
    onTriggered: root.installDone = false
  }

  // Active inotifywait process monitoring Omarchy current directory across directory swaps
  Process {
    id: omarchyThemeWatcher
    command: [
      "inotifywait",
      "-m",
      "-q",
      "-e", "close_write,moved_to",
      "--format", "%f",
      Quickshell.env("HOME") + "/.local/state/omarchy/current"
    ]
    running: true
    stdout: SplitParser {
      onRead: function(line) {
        var f = String(line || "").trim()
        if (f === "theme.name" || f === "theme" || f === "background" || f.indexOf("colors") !== -1) {
          root.reloadTheme()
        }
      }
    }
    onExited: function(exitCode, exitStatus) {
      if (!root._destroying && exitCode !== 127) {
        watcherRestartTimer.restart()
      }
    }
  }

  FileView {
    id: clipboardBindsFile
    // Runtime state under ~/.local/state/omarchy/<plugin-id>/ — never inside
    // the plugin directory itself (Omarchy reloads the plugin on any save
    // there; see ConfigManager.qml).
    path: config.stateDir + "/clipboard_binds.json"
    watchChanges: true
    printErrors: false
    onLoaded: {
      var raw = String(text() || "").trim()
      if (raw.length > 0) {
        try {
          var parsed = JSON.parse(raw)
          if (parsed && (parsed.copy || parsed.paste)) {
            root.currentClipboardBinds = parsed
            root.notifyTabsClipboardBinds()
          }
        } catch(e) {}
      }
    }
    onFileChanged: reload()
  }

  function open() { show() }
  function close() { hide() }
  function toggle() {
    if (showAnim.running) {
      hide()
    } else if (hideAnim.running) {
      show()
    } else if (root.opened) {
      hide()
    } else {
      show()
    }
  }

  function updateTerminalVisibility() {
    for (var i = 0; i < root.tabs.length; i++) {
      var item = root.tabs[i].termItem
      if (item) {
        var isCurrent = (i === root.currentTabIndex)
        item.visible = isCurrent
        item.activeTab = (isCurrent && root.opened)
      }
    }
  }

  function refreshActiveTerminal() {
    if (root.tabs.length > 0 && root.currentTabIndex >= 0 && root.currentTabIndex < root.tabs.length) {
      var item = root.tabs[root.currentTabIndex].termItem
      if (item && typeof item.refreshTerminal === "function") {
        item.refreshTerminal()
      }
    }
  }

  // Dropdown invariant: opening the panel always shows the live prompt.
  // A pane left in tmux copy-mode (scrollback frozen on screen) would
  // otherwise reappear stuck on old output every time the panel opens.
  function cancelActiveTabCopyMode() {
    if (root.currentTabIndex < 0 || root.currentTabIndex >= root.tabs.length) {
      return
    }
    var item = root.tabs[root.currentTabIndex].termItem
    if (item && typeof item.cancelTmuxCopyMode === "function") {
      item.cancelTmuxCopyMode()
    }
  }

  onCurrentTabIndexChanged: {
    root.updateTerminalVisibility()
    Qt.callLater(function() { root.refreshActiveTerminal() })
  }

  function show() {
    if (root.tabs.length === 0) {
      root.createTab()
    }
    root.opened = true
    root.blurActive = false
    hideAnim.stop()
    showAnim.start()
    root.updateTerminalVisibility()
    Qt.callLater(function() { root.refreshActiveTerminal() })
    Qt.callLater(function() { root.cancelActiveTabCopyMode() })
  }

  function hide() {
    if (!root.opened && !showAnim.running) return
    root.blurActive = false
    showAnim.stop()
    hideAnim.start()
  }

  property var terminalComponent: null

  function getTerminalComponent() {
    if (!terminalComponent || terminalComponent.status === Component.Error) {
      terminalComponent = Qt.createComponent("TerminalView.qml")
    }
    return terminalComponent
  }

  // Tab model records are QObjects so the tab-bar Repeater delegates can
  // bind to title/cwd directly: mutating a field updates the delegate in
  // place instead of rebuilding the whole tab bar on every title update.
  Component {
    id: tabRecord
    QtObject {
      property int tabId
      property string title
      property string cwd
      property string lastCommand
      property var termItem
    }
  }

  function createTab(specifiedId) {
    if (specifiedId !== undefined && specifiedId !== null) {
      var checkId = Number(specifiedId)
      for (var t = 0; t < tabs.length; t++) {
        if (tabs[t].tabId === checkId) return
      }
    }
    var newId = (specifiedId !== undefined && specifiedId !== null) ? Number(specifiedId) : nextTabId++
    if (!Number.isFinite(newId)) {
      // Non-numeric session ids (stray sessions on the tmux socket) would
      // otherwise produce "omaguake_tab_NaN" sessions on restore.
      console.warn("Ignoring invalid tab id from restore: " + specifiedId)
      newId = nextTabId++
    }
    if (newId >= nextTabId) {
      nextTabId = newId + 1
    }
    var comp = root.getTerminalComponent()
    if (!comp || comp.status === Component.Error) {
      console.warn("TerminalView component unavailable: " + (comp ? comp.errorString() : "null"))
      return
    }
    var term = comp.createObject(terminalArea, {
      tabId: String(newId),
      clipboardBinds: root.currentClipboardBinds,
      toggleKeybinding: config.keybinding || "",
      cardOpacity: container.cardOpacity,
      followTheme: config.followTheme,
      visible: false,
      activeTab: false
    })

    if (!term) {
      console.warn("Failed to create TerminalView object for tab " + newId)
      return
    }
    term.anchors.fill = terminalArea
    // createObject propertyArguments copy values, they never bind: without
    // this the toggle would never reach already-open tabs (their margin
    // strips and color scheme would keep the value from creation time).
    term.followTheme = Qt.binding(function() { return config.followTheme })

    term.titleUpdated.connect(function(newTitle) {
      root.updateTabTitleById(newId, newTitle)
    })
    term.commandUpdated.connect(function(cmdText) {
      root.updateLastCommandById(newId, cmdText)
    })
    term.processExited.connect(function() {
      // A process exit during plugin/shell teardown is qmltermwidget killing
      // the tmux attach client, not the pane closing; killing the tmux
      // session here would destroy persisted tabs on every reload.
      if (root._destroying) return
      root.closeTabById(newId)
    })
    term.newTabRequested.connect(function() {
      root.createTab()
    })
    term.closeTabRequested.connect(function() {
      root.closeTabById(newId)
    })
    term.nextTabRequested.connect(function() {
      root.nextTab()
    })
    term.previousTabRequested.connect(function() {
      root.previousTab()
    })
    term.switchTabNumberRequested.connect(function(tabNum) {
      root.selectTabByNumber(tabNum)
    })
    term.toggleRequested.connect(function() {
      root.toggle()
    })
    term.increaseHeightRequested.connect(function() {
      root.increaseHeight()
    })
    term.decreaseHeightRequested.connect(function() {
      root.decreaseHeight()
    })

    var rec = tabRecord.createObject(root)
    rec.tabId = newId
    rec.title = (tabs.length + 1) + ": ~"
    rec.cwd = "~"
    rec.lastCommand = ""
    rec.termItem = term
    var newTabs = tabs.slice()
    newTabs.push(rec)
    tabs = newTabs
    currentTabIndex = tabs.length - 1
    root.refreshTabTitles()
    root.updateTerminalVisibility()

    if (term && typeof term.reloadColorScheme === "function") {
      term.reloadColorScheme()
    }

    Qt.callLater(function() {
      if (term && typeof term.reloadColorScheme === "function") {
        term.reloadColorScheme()
      }
      root.refreshActiveTerminal()
      tabsFlick.contentX = Math.max(0, tabsRow.width - tabsFlick.width)
      // Re-push the theme palette after the wrapper's tmux session exists:
      // qmltermwidget re-applies its base color scheme at session start,
      // overwriting the OSC bytes tmux-session.sh emits before attaching.
      root.reloadTheme()
    })
  }

  function refreshTabTitles() {
    for (var i = 0; i < tabs.length; i++) {
      var tab = tabs[i]
      var cwd = tab.cwd || "~"
      var lastCmd = tab.lastCommand || ""
      var displayTitle = (i + 1) + ": " + cwd + (lastCmd ? " " + lastCmd : "")
      if (tab.title !== displayTitle) {
        tab.title = displayTitle
      }
    }
  }

  function closeTab(index) {
    if (index < 0 || index >= tabs.length) return
    var tabToClose = tabs[index]
    if (tabToClose) {
      Quickshell.execDetached([root.pluginDir + "/scripts/session-manager.py", "kill", "omaguake_tab_" + tabToClose.tabId])
      if (tabToClose.termItem) {
        try {
          tabToClose.termItem.visible = false
          tabToClose.termItem.activeTab = false
          tabToClose.termItem.destroy()
        } catch(e) {}
      }
    }

    if (tabs.length <= 1) {
      tabs = []
      root.hide()
      root.createTab()
      if (tabToClose) Qt.callLater(function() { tabToClose.destroy() })
      return
    }

    var newTabs = tabs.slice()
    newTabs.splice(index, 1)
    tabs = newTabs
    // The tab record is a QObject parented to root: destroy it once the tab
    // model has been replaced, or every closed tab leaks one object.
    if (tabToClose) Qt.callLater(function() { tabToClose.destroy() })
    if (currentTabIndex >= tabs.length) {
      currentTabIndex = tabs.length - 1
    }
    root.refreshTabTitles()
    root.updateTerminalVisibility()
    Qt.callLater(function() { root.refreshActiveTerminal() })
  }

  function closeTabById(targetId) {
    for (var i = 0; i < tabs.length; i++) {
      if (tabs[i].tabId === targetId) {
        closeTab(i)
        return
      }
    }
  }

  function updateTabTitleById(targetId, newTitle) {
    for (var i = 0; i < tabs.length; i++) {
      if (tabs[i].tabId === targetId) {
        var tab = tabs[i]
        var shortTitle = String(newTitle || "").trim()
        if (shortTitle.indexOf(":") !== -1) {
          var parts = shortTitle.split(":")
          shortTitle = parts[parts.length - 1].trim()
        }
        var home = Quickshell.env("HOME") || ""
        if (home && shortTitle.indexOf(home) === 0) {
          shortTitle = "~" + shortTitle.slice(home.length)
        }
        var cwd = shortTitle || "~"
        var lastCmd = tab.lastCommand || ""
        var displayTitle = (i + 1) + ": " + cwd + (lastCmd ? " " + lastCmd : "")
        if (tab.title === displayTitle && tab.cwd === cwd) {
          return
        }
        tab.cwd = cwd
        tab.title = displayTitle
        return
      }
    }
  }

  function updateLastCommandById(targetId, cmdText) {
    for (var i = 0; i < tabs.length; i++) {
      if (tabs[i].tabId === targetId) {
        var tab = tabs[i]
        var trimmed = String(cmdText || "").trim()
        if (trimmed.length > 0) {
          if (tab.lastCommand === trimmed) {
            return
          }
          tab.lastCommand = trimmed
          tab.title = (i + 1) + ": " + (tab.cwd || "~") + " " + trimmed
        }
        return
      }
    }
  }

  // Slide down / slide up animations
  NumberAnimation {
    id: showAnim
    target: root
    property: "slideProgress"
    to: 1.0
    duration: Style.duration(250)
    easing.type: Easing.OutCubic
    onFinished: {
      if (root.opened) {
        root.blurActive = true
      }
      root.refreshActiveTerminal()
    }
  }

  NumberAnimation {
    id: hideAnim
    target: root
    property: "slideProgress"
    to: 0.0
    // Exit accelerates (ease-in); entry decelerates. Style.duration(0) when
    // the shell's animation toggle is off.
    duration: Style.duration(250)
    easing.type: Easing.InCubic
    onFinished: {
      root.opened = false
      root.blurActive = false
      root.updateTerminalVisibility()
    }
  }

  // Hyprland Global Shortcuts
  GlobalShortcut {
    appid: "bramvanoploo.omaguake"
    name: "toggle"
    description: "Toggle OmaGuake dropdown terminal"
    onPressed: root.toggle()
  }

  GlobalShortcut {
    appid: "bramvanoploo.omaguake"
    name: "show"
    description: "Show OmaGuake dropdown terminal"
    onPressed: root.show()
  }

  GlobalShortcut {
    appid: "bramvanoploo.omaguake"
    name: "hide"
    description: "Hide OmaGuake dropdown terminal"
    onPressed: root.hide()
  }

  // Single range clamp for live-edited panel percents (key steps, edge drags,
  // and the layout bindings all share the 20..100 contract).
  function clampPct(v) { return Math.max(20, Math.min(100, v)) }

  function adjustHeightPercent(delta) {
    if (!root.opened) return
    var current = config.heightPercent !== undefined ? config.heightPercent : 50
    // Keep the 5% step but preserve fractional values left by edge dragging
    // (rounding to the 5-grid here would visibly snap a finely dragged panel).
    var next = root.clampPct(Math.round((current + delta) * 10) / 10)
    if (next !== current) {
      config.saveSettings({ heightPercent: next })
      Qt.callLater(function() { root.refreshActiveTerminal() })
    }
  }

  function increaseHeight() {
    adjustHeightPercent(5)
  }

  function decreaseHeight() {
    adjustHeightPercent(-5)
  }

  // -------------------------------------------------------------------------
  // Edge drag-to-resize. Grabbing the bottom edge adjusts height, grabbing a
  // side edge adjusts width: symmetrically while the panel is centered, or
  // from the free edge only when it is aligned left/right in the work area. While
  // dragging, the panel follows a fractional live percent through a frame-
  // rate pump (no file writes, no config churn); the exact final value is
  // persisted once on release - into the state dir, not the watched plugin
  // dir, so resizing never reloads the plugin.
  //
  // The width grips sit exactly over TerminalView's decorative 20px side
  // margin strips (never over terminal text) and span only the terminal area,
  // so tab-bar buttons stay clickable. A plain click on a width grip (no
  // movement) keeps the margin strips' behavior: leave tmux copy-mode.
  // -------------------------------------------------------------------------
  property bool resizingWidth: false
  property bool resizingHeight: false
  property bool _resizeMoved: false
  property real _resizeStartX: 0
  property real _resizeStartY: 0
  // Pixel size frozen at press; the terminal grid keeps this and is only
  // clipped by the animating card, so content never deforms mid-drag.
  property real _dragStartW: 0
  property real _dragStartH: 0
  property real _dragTermW: 0
  property real _dragTermH: 0
  // Latest pointer-derived target size and the eased size actually shown.
  // The eased values follow the target through NumberAnimation Behaviors,
  // exactly how Hyprland eases a window while its border is dragged.
  property real _dragTargetW: 0
  property real _dragTargetH: 0

  // Pointer position in window (surface-local) coordinates. The MouseEvent
  // wrapper of this Qt build does not expose sceneX/sceneY (reading them
  // yields undefined, which made every drag compute NaN and collapse the
  // panel to its minimum), so map the item-relative x/y through the scene
  // graph to the window root instead. During a drag the surface geometry is
  // fixed, so these are stable absolute reference points even though the
  // card is scaled under the cursor (the implicit pointer grab keeps motion
  // events delivered while the button is held, even outside the grip).
  function _dragPoint(item, mouse) {
    try {
      var p = item.mapToItem(null, mouse.x, mouse.y)
      if (p && isFinite(p.x) && isFinite(p.y)) return p
    } catch (e) {
      console.warn("omaguake: drag pointer mapping failed")
    }
    return null
  }

  // Pointer events arrive at the mouse polling rate (125Hz+); handlers only
  // record the latest target size and this single-shot pump applies it once
  // per frame, where the Behaviors ease it smoothly.
  Timer {
    id: resizeApplyTimer
    interval: 16
    repeat: false
    onTriggered: root._pumpResize()
  }

  function _pumpResize() {
    if (resizingHeight) {
      if (Math.abs(root._dragTargetH - panelWindow._dragVisualH) > 0.25) {
        panelWindow._dragVisualH = root._dragTargetH
        root._resizeMoved = true
      }
      resizeApplyTimer.restart()
    }
    if (resizingWidth) {
      if (Math.abs(root._dragTargetW - panelWindow._dragVisualW) > 0.25) {
        panelWindow._dragVisualW = root._dragTargetW
        root._resizeMoved = true
      }
      resizeApplyTimer.restart()
    }
  }

  function beginHeightDrag(item, mouse) {
    var p = _dragPoint(item, mouse)
    if (!p) return
    _resizeMoved = false
    _dragStartH = panelWindow.panelH
    _dragStartW = panelWindow.panelW
    _dragTermW = terminalArea.width
    _dragTermH = terminalArea.height
    _dragTargetH = _dragStartH
    // Seed the eased sizes before entering drag mode: the Behaviors are
    // disabled while not dragging, so they land instantly at the current
    // true size instead of animating up from zero (which showed as a
    // visible size glitch on press).
    panelWindow._dragVisualW = _dragStartW
    panelWindow._dragVisualH = _dragStartH
    _resizeStartY = p.y
    resizingHeight = true
  }

  function updateHeightDrag(item, mouse) {
    if (!resizingHeight) return
    var p = _dragPoint(item, mouse)
    if (!p) return
    var availH = panelWindow.availableH
    if (availH <= 0) return
    // The surface origin never moves for a height drag (top margin fixed),
    // so the pointer delta maps 1:1 onto the card height.
    var h = _dragStartH + (p.y - _resizeStartY)
    h = Math.max(Math.round(0.2 * availH), Math.min(availH, h))
    if (!isFinite(h)) return
    _dragTargetH = h
    if (!resizeApplyTimer.running) resizeApplyTimer.start()
  }

  function endHeightDrag() {
    if (!resizingHeight) return
    resizingHeight = false
    var moved = _resizeMoved
    // Commit the exact pointer target, not the mid-animation visual.
    var finalSize = (_dragTargetH > 0 ? _dragTargetH : _dragStartH)
    // Leaving drag mode (resizingHeight=false above) disables the Behaviors,
    // so resetting the visual size is instant; the config commit below then
    // resizes the window to the size the scaled card was already showing -
    // the GPU scale and the real geometry agree, so nothing jumps.
    panelWindow._dragVisualH = 0
    _dragTargetH = 0
    if (moved) {
      var pct = Math.round(root.clampPct(finalSize / panelWindow.availableH * 100.0) * 100) / 100
      config.heightPercent = pct
      config.saveSettings({ heightPercent: pct })
      Qt.callLater(function() { root.refreshActiveTerminal() })
    }
  }

  // side: -1 = left grip (drag left to widen), +1 = right grip.
  // A centered panel grows from both edges, so both grips are live and the
  // width changes at twice the pointer delta (each half-edge moves by half of
  // it, which keeps the grabbed edge glued to the cursor). When the panel is
  // aligned left or right, the edge on that side is pinned to the work-area
  // edge: that grip stops resizing and only the free edge drags, 1:1.
  function isWidthGripLive(side) {
    var a = root.effectiveAlignment
    if (a === "left") return side === 1
    if (a === "right") return side === -1
    return true
  }

  function beginWidthDrag(item, side, mouse) {
    if (!isWidthGripLive(side)) {
      // Pinned edge: no resize, but keep the margin strip behavior of a plain
      // click (drop tmux copy-mode), same as endWidthDrag's no-move case.
      root.cancelActiveTabCopyMode()
      return
    }
    var p = _dragPoint(item, mouse)
    if (!p) return
    _resizeMoved = false
    _dragStartW = panelWindow.panelW
    _dragStartH = panelWindow.panelH
    _dragTermW = terminalArea.width
    _dragTermH = terminalArea.height
    _dragTargetW = _dragStartW
    panelWindow._dragVisualW = _dragStartW
    panelWindow._dragVisualH = _dragStartH
    _resizeStartX = p.x
    resizingWidth = true
  }

  function updateWidthDrag(item, side, mouse) {
    if (!resizingWidth) return
    var p = _dragPoint(item, mouse)
    if (!p) return
    var availW = panelWindow.availableW
    if (availW <= 0) return
    // The surface never moves while the panel is open, so the mapped
    // pointer delta is already the true cursor movement.
    var cursorDelta = p.x - _resizeStartX
    // Pointer-delta multiplier, read per event rather than snapshotted at
    // press: a centered card grows from both edges (2x, the grabbed edge stays
    // glued to the cursor), a left-/right-aligned card has one edge pinned to
    // the work-area edge, so its free edge follows the pointer 1:1. Reading it
    // live keeps the grab math in step with the placement, which also follows
    // the setting when it changes mid-drag (external settings.json edit).
    var factor = (root.effectiveAlignment === "center") ? 2.0 : 1.0
    var w = _dragStartW + side * factor * cursorDelta
    w = Math.max(Math.round(0.2 * availW), Math.min(availW, w))
    if (!isFinite(w)) return
    _dragTargetW = w
    if (!resizeApplyTimer.running) resizeApplyTimer.start()
  }

  function endWidthDrag() {
    if (!resizingWidth) return
    resizingWidth = false
    var moved = _resizeMoved
    var finalSize = (_dragTargetW > 0 ? _dragTargetW : _dragStartW)
    panelWindow._dragVisualW = 0
    _dragTargetW = 0
    if (moved) {
      var pct = Math.round(root.clampPct(finalSize / panelWindow.availableW * 100.0) * 100) / 100
      config.widthPercent = pct
      config.saveSettings({ widthPercent: pct })
      Qt.callLater(function() { root.refreshActiveTerminal() })
    } else {
      // Click without drag on the side margin: behave like the margin strip
      // click in TerminalView (drop tmux copy-mode so keystrokes aren't
      // swallowed by a stuck copy-mode state).
      root.cancelActiveTabCopyMode()
    }
  }

  function selectTab(index) {
    if (index >= 0 && index < root.tabs.length) {
      root.currentTabIndex = index
      tabsFlick.ensureTabVisible(index)
    }
  }

  function nextTab() {
    if (root.tabs.length > 1) {
      root.selectTab((root.currentTabIndex + 1) % root.tabs.length)
    }
  }

  function previousTab() {
    if (root.tabs.length > 1) {
      root.selectTab((root.currentTabIndex - 1 + root.tabs.length) % root.tabs.length)
    }
  }

  function selectTabByNumber(tabNumber) {
    var idx = tabNumber - 1
    if (idx >= 0 && idx < root.tabs.length) {
      root.selectTab(idx)
    }
  }

  // Shell IPC target (manifest id; BarWidget keeps "omaguake.bar" separately)
  IpcHandler {
    target: "bramvanoploo.omaguake"
    function toggle(): void { root.toggle() }
    function show(): void { root.show() }
    function hide(): void { root.hide() }
    function open(): void { root.show() }
    function close(): void { root.hide() }
    function newTab(): void { root.createTab() }
    function closeTab(index: int): void { root.closeTab(index) }
    function selectTab(index: int): void { root.selectTab(index) }
    function increaseHeight(): void { root.increaseHeight() }
    function decreaseHeight(): void { root.decreaseHeight() }
    function retheme(): void { root.reloadTheme() }
    function syncBinds(): void { root.reloadClipboardBinds() }
    function installDone(): void { root.flashInstallDone() }
  }

  Process {
    id: themeSyncProc
    command: [root.pluginDir + "/scripts/sync-theme.py"]
    // onExited is the single retheme trigger: the palette reaches the ptys
    // via OSC bytes written by the script itself; the scheme name it prints
    // on stdout is only a completion marker and is not consumed.
    onExited: function(exitCode, exitStatus) {
      root.notifyTabsRetheme()
      if (root.themeReloadQueued) {
        root.themeReloadQueued = false
        Qt.callLater(function() { root.reloadTheme() })
      }
    }
  }

  Process {
    id: clipboardSyncProc
    command: [root.pluginDir + "/scripts/sync-clipboard-binds.py"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (raw.length > 0) {
          try {
            var parsed = JSON.parse(raw)
            if (parsed && (parsed.copy || parsed.paste)) {
              root.currentClipboardBinds = parsed
              root.notifyTabsClipboardBinds()
            }
          } catch(e) {}
        }
      }
    }
  }

  function reloadClipboardBinds() {
    if (!clipboardSyncProc.running) {
      clipboardSyncProc.command = [root.pluginDir + "/scripts/sync-clipboard-binds.py"]
      clipboardSyncProc.running = true
    }
  }

  function notifyTabsClipboardBinds() {
    for (var i = 0; i < root.tabs.length; i++) {
      var item = root.tabs[i].termItem
      if (item) {
        item.clipboardBinds = root.currentClipboardBinds
      }
    }
  }

  property bool themeReloadQueued: false

  Timer {
    id: themeDebounceTimer
    interval: 80
    repeat: false
    onTriggered: {
      if (themeSyncProc.running) {
        root.themeReloadQueued = true
        return
      }
      root.themeReloadQueued = false
      // Args must be separate array elements built in JS: list-literal
      // concatenation and string assignment both mangle Process.command.
      var cmd = [root.pluginDir + "/scripts/sync-theme.py"]
      if (!config.followTheme) cmd.push("--reset")
      themeSyncProc.command = cmd
      themeSyncProc.running = true
    }
  }

  function reloadTheme() {
    themeDebounceTimer.restart()
  }

  function notifyTabsRetheme() {
    for (var i = 0; i < root.tabs.length; i++) {
      var item = root.tabs[i].termItem
      if (item && typeof item.reloadColorScheme === "function") {
        item.reloadColorScheme()
      }
    }
  }

  Process {
    id: sessionRestoreProc
    command: [root.pluginDir + "/scripts/session-manager.py", "list"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        var restored = false
        if (raw.length > 0) {
          try {
            var list = JSON.parse(raw)
            if (list && list.length > 0) {
              for (var i = 0; i < list.length; i++) {
                var s = list[i]
                var tid = s.id !== undefined ? s.id : (i + 1)
                root.createTab(tid)
              }
              restored = true
            }
          } catch(e) {}
        }
        if (!restored && root.tabs.length === 0) {
          root.createTab()
        }
      }
    }
  }

  Component.onCompleted: {
    sessionRestoreProc.running = true
    root.reloadTheme()
    root.reloadClipboardBinds()
  }

  Component.onDestruction: {
    root._destroying = true
    watcherRestartTimer.stop()
    if (omarchyThemeWatcher.running) {
      omarchyThemeWatcher.running = false
    }
    if (themeSyncProc.running) {
      themeSyncProc.running = false
    }
    if (clipboardSyncProc.running) {
      clipboardSyncProc.running = false
    }
  }

  // Follow-theme toggle: the terminal widgets re-apply or restore their own
  // colors through their followTheme binding (TerminalView.onFollowThemeChanged),
  // so the only thing left to do here is re-push or reset the OSC palette.
  Connections {
    target: config
    function onFollowThemeChanged() {
      root.reloadTheme()
    }
  }

  Connections {
    target: Commons.Color
    function onBackgroundChanged() { root.reloadTheme() }
    function onForegroundChanged() { root.reloadTheme() }
  }

  Connections {
    target: config
    function onOverlayOpacityPercentChanged() {
      for (var i = 0; i < root.tabs.length; i++) {
        if (root.tabs[i].termItem) {
          root.tabs[i].termItem.cardOpacity = container.cardOpacity
        }
      }
    }
    function onKeybindingChanged() {
      for (var i = 0; i < root.tabs.length; i++) {
        if (root.tabs[i].termItem) {
          root.tabs[i].termItem.toggleKeybinding = config.keybinding || ""
        }
      }
    }
    function onLanguageChanged() {
      I18n.setLanguageOverride(config.language)
    }
  }

  property bool focusPrimed: false

  onOpenedChanged: {
    if (opened) {
      root.notifyTabsRetheme()
      // Shell-start pushes race the restored tabs' wrapper attaches; push
      // again on open so the palette always lands on live clients.
      root.reloadTheme()
      focusPrimed = false
      focusPrimeTimer.restart()
    } else {
      focusPrimeTimer.stop()
      focusPrimed = false
    }
  }

  Timer {
    id: focusPrimeTimer
    interval: 75
    repeat: false
    onTriggered: {
      if (root.opened) {
        root.focusPrimed = true
      }
    }
  }

  // Dedicated blur surface: maps only when settled, unmaps immediately on hide.
  // It is the only surface carrying blur (the Hyprland layer rule written by
  // scripts/conflict-checker.py matches namespace "omaguake", and the panel
  // surface's namespace deliberately does not match it - otherwise a resized
  // blur surface would drag blur geometry along with configure churn).
  PanelWindow {
    id: blurWindow
    visible: root.blurActive && root.opened
    anchors { top: true; left: true; right: true }
    margins {
      top: root.topBarOffset
      // Tracks the card's horizontal placement (panel alignment aware) so the
      // blur region sits exactly under the card, not under a centered rect.
      left: root.leftBarOffset + panelWindow._cardX
      right: root.rightBarOffset + Math.max(0, Math.round(panelWindow.availableW - panelWindow._cardW - panelWindow._cardX))
    }
    color: "transparent"
    surfaceFormat.opaque: false

    // Exact card extent (eased visual size during a drag): the blur region
    // is this surface's extent, so it tracks the card frame by frame.
    implicitHeight: Math.max(1, Math.round(panelWindow._cardH))
    implicitWidth: Math.max(1, Math.round(panelWindow._cardW))

    WlrLayershell.namespace: "omaguake"
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    mask: Region {
      x: 0
      y: 0
      width: 0
      height: 0
    }
  }

  PanelWindow {
    id: panelWindow
    visible: root.slideProgress > 0.001 || root.opened
    anchors { top: true; left: true; right: true }
    // Fixed surface geometry while visible: never resized, so the
    // compositor never re-configures (or stretches old buffers for) the
    // surface during open, drag or release. The card itself is plain QML
    // layout inside - resizing it costs nothing at the Wayland level.
    margins {
      top: root.topBarOffset
      left: root.leftBarOffset
      right: root.rightBarOffset
    }
    color: "transparent"
    surfaceFormat.opaque: false

    readonly property real screenW: screen ? screen.width : 1920
    readonly property real screenH: screen ? screen.height : 1080
    readonly property real availableW: Math.max(100, screenW - root.leftBarOffset - root.rightBarOffset)
    readonly property real availableH: Math.max(100, screenH - root.topBarOffset - root.bottomBarOffset)
    readonly property real panelH: Math.round(availableH * (root.clampPct(config.heightPercent) / 100.0))
    readonly property real panelW: Math.round(availableW * (root.clampPct(config.widthPercent !== undefined ? config.widthPercent : 100) / 100.0))

    // Hyprland-style edge drag: while dragging, only QML items move - the
    // card eases toward the pointer target through the Behaviors below
    // (like Hyprland easing a window frame), while the surface stays put.
    // _dragVisual* is the eased drag size; the card rect is _cardW/_cardH,
    // which mask and blur follow each frame.
    readonly property bool _dragMode: root.resizingWidth || root.resizingHeight
    property real _dragVisualW: 0
    property real _dragVisualH: 0
    Behavior on _dragVisualW {
      enabled: panelWindow._dragMode
      NumberAnimation { duration: 90; easing.type: Easing.OutQuad }
    }
    Behavior on _dragVisualH {
      enabled: panelWindow._dragMode
      NumberAnimation { duration: 90; easing.type: Easing.OutQuad }
    }
    readonly property real _cardW: _dragMode && _dragVisualW > 0 ? Math.round(_dragVisualW) : panelW
    readonly property real _cardH: _dragMode && _dragVisualH > 0 ? Math.round(_dragVisualH) : panelH
    // Card placement inside the (bar-aware) work area for the current panel
    // alignment; the mask, the card item and the blur surface all follow it.
    readonly property real _cardX: root.alignX(availableW, _cardW)

    implicitHeight: availableH
    implicitWidth: availableW

    // Input region covers only the card, never the transparent area around
    // it, so clicks beside the panel fall through to the desktop.
    mask: Region {
      x: panelWindow._cardX
      y: 0
      width: Math.max(0, Math.round(panelWindow._cardW))
      height: Math.max(0, Math.round(panelWindow._cardH * root.slideProgress))
    }

    // Deliberately NOT matching the "omaguake" substring of the plugin's
    // Hyprland blur layer rule (see blurWindow above): this surface is full
    // working-area sized, so blurring it would blur the whole screen.
    WlrLayershell.namespace: "guake-panel"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: (root.opened && !hideAnim.running)
      ? (root.focusPrimed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive)
      : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    ShortcutInhibitor {
      window: panelWindow
      enabled: root.opened
    }

    // Automatically hide on focus loss. Opening the settings overlay takes
    // the keyboard, so with auto-hide on the terminal panel hides behind it.
    HyprlandFocusGrab {
      active: root.opened && root.focusPrimed && config.autoHideOnFocusLoss && !hideAnim.running
      windows: [panelWindow]
      onCleared: {
        if (root.opened && config.autoHideOnFocusLoss && !hideAnim.running) {
          root.hide()
        }
      }
    }

    // Sliding container item = the card. It carries the eased drag size
    // while the surface stays fixed: the card, borders and tab bar
    // relayout at true pixel sizes (nothing is squashed), and the terminal
    // keeps its press-time cell grid - clipped, never deformed - reflowing
    // once on release. Relayout inside a fixed surface is cheap: no
    // configure, no buffer realloc.
    Item {
      id: container
      width: panelWindow._cardW
      height: panelWindow._cardH
      x: panelWindow._cardX
      y: Math.round((root.slideProgress - 1.0) * height)
      clip: true

      readonly property real cardOpacity: Math.max(0.20, Math.min(1.0, config.overlayOpacityPercent / 100.0))

      // Terminal Content Area (Background-only opacity shader keeps text 100% opaque)
      Item {
        id: terminalArea
        // During an edge drag the grid keeps its press-time size (placed in
        // the animating card by the panel alignment, clipped by the container
        // when the card is smaller) so text never deforms or reflows mid-drag.
        // Overflow is allowed: when shrinking, the grid is wider than the card
        // and hangs over the free side(s), exactly as a centered panel did
        // before alignment existed (and a right-aligned one hangs left).
        width: panelWindow._dragMode ? Math.round(root._dragTermW) : parent.width
        height: panelWindow._dragMode ? Math.round(root._dragTermH) : parent.height - tabBar.height
        x: panelWindow._dragMode ? root.alignX(parent.width, width, true) : 0
        y: config.tabsPosition === "top" ? tabBar.height : 0
        clip: true
        layer.enabled: container.cardOpacity < 0.999
        layer.effect: ShaderEffect {
          property color bgColor: Commons.Color.background
          property real bgOpacity: container.cardOpacity
          fragmentShader: Qt.resolvedUrl("bg_opacity.frag.qsb")
        }
      }

      // Tab Bar (Bottom by default, or Top when configured) - Not affected by opacity setting
      Rectangle {
        id: tabBar
        width: parent.width
        height: 38
        y: config.tabsPosition === "top" ? 0 : parent.height - height
        color: Qt.rgba(Commons.Color.background.r * 0.75, Commons.Color.background.g * 0.75, Commons.Color.background.b * 0.75, 1.0)
        border.width: 0
        topLeftRadius: config.tabsPosition === "top" ? Style.cornerRadius : 0
        topRightRadius: config.tabsPosition === "top" ? Style.cornerRadius : 0
        bottomLeftRadius: config.tabsPosition === "bottom" ? Style.cornerRadius : 0
        bottomRightRadius: config.tabsPosition === "bottom" ? Style.cornerRadius : 0

        // Divider between tab bar and terminal
        Rectangle {
          width: parent.width
          height: 1
          y: config.tabsPosition === "top" ? parent.height - 1 : 0
          color: root.secondaryText
        }

        // Scrollable Tabs Area (Left-aligned)
        Flickable {
          id: tabsFlick
          anchors.fill: parent
          anchors.right: rightPinnedControls.left
          anchors.margins: 2
          clip: true
          contentWidth: tabsRow.width
          contentHeight: height
          flickableDirection: Flickable.HorizontalFlick
          boundsBehavior: Flickable.StopAtBounds

          function ensureTabVisible(tabIndex) {
            if (tabIndex < 0) return
            var itemWidth = Style.space(160) + 4
            var targetX = 6 + (tabIndex * itemWidth)
            if (targetX < tabsFlick.contentX) {
              tabsFlick.contentX = Math.max(0, targetX)
            } else if (targetX + itemWidth > tabsFlick.contentX + tabsFlick.width) {
              tabsFlick.contentX = Math.min(Math.max(0, tabsRow.width - tabsFlick.width), targetX + itemWidth - tabsFlick.width)
            }
          }

          MouseArea {
            anchors.fill: parent
            onWheel: function(wheel) {
              if (wheel.angleDelta.y !== 0) {
                tabsFlick.contentX = Math.max(0, Math.min(tabsRow.width - tabsFlick.width, tabsFlick.contentX - wheel.angleDelta.y))
              }
            }
          }

          Row {
            id: tabsRow
            spacing: 4
            anchors.verticalCenter: parent.verticalCenter
            leftPadding: 6

            Repeater {
              model: root.tabs
              delegate: Rectangle {
                id: tabItem
                readonly property bool isActive: index === root.currentTabIndex
                width: Style.space(160)
                height: 30
                radius: Style.cornerRadius > 0 ? 4 : 0
                color: isActive ? Qt.rgba(Commons.Color.background.r, Commons.Color.background.g, Commons.Color.background.b, 0.85) : "transparent"
                border.color: isActive ? Commons.Color.accent : (tabHover.containsMouse ? root.secondaryText : "transparent")
                border.width: 1

                MouseArea {
                  id: tabHover
                  anchors.fill: parent
                  hoverEnabled: true
                  onClicked: {
                    root.currentTabIndex = index
                  }
                }

                Row {
                  id: tabContentRow
                  anchors.left: parent.left
                  anchors.leftMargin: 10
                  anchors.right: closeBtn.visible ? closeBtn.left : parent.right
                  anchors.rightMargin: 6
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 8

                  Text {
                    id: tabIcon
                    text: root.terminalIcon
                    textFormat: Text.PlainText
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    color: tabItem.isActive ? Commons.Color.accent : root.secondaryText
                    anchors.verticalCenter: parent.verticalCenter
                  }

                  Text {
                    id: tabLabel
                    text: modelData.title
                    textFormat: Text.PlainText
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    font.bold: tabItem.isActive
                    color: tabItem.isActive ? Commons.Color.foreground : root.secondaryText
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    width: Math.max(0, tabContentRow.width - tabIcon.width - tabContentRow.spacing)
                  }
                }

                // Close button on tab
                Rectangle {
                  id: closeBtn
                  visible: root.tabs.length > 1 && (tabItem.isActive || tabHover.containsMouse)
                  anchors.right: parent.right
                  anchors.rightMargin: 8
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(20)
                  height: Style.space(20)
                  radius: 10
                  color: closeHover.containsMouse ? Qt.rgba(1, 0, 0, 0.2) : "transparent"

                  PanelToolTip {
                    visible: closeHover.containsMouse
                    // config.language is touched only to register it as a
                    // binding dependency: re-evaluates when language changes.
                    text: { var _ = config.language; return I18n.t("close_tab") + " (CTRL + SHIFT + W)" }
                  }

                  Text {
                    anchors.centerIn: parent
                    text: "×"
                    font.pixelSize: 15
                    color: closeHover.containsMouse ? root.errorText : root.secondaryText
                  }

                  MouseArea {
                    id: closeHover
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: root.closeTab(index)
                  }
                }
              }
            }
          }
        }

        // Pinned Controls on the Right: "+", External terminal, Settings, Minimize
        Row {
          id: rightPinnedControls
          anchors.right: parent.right
          anchors.rightMargin: 8
          anchors.verticalCenter: parent.verticalCenter
          spacing: 6

          // Pin button: toggles "Auto-hide on focus loss".
          // Accent-colored (same as active tab border) = pinned = auto-hide disabled.
          Button {
            focusable: true
            readonly property bool pinned: !config.autoHideOnFocusLoss
            iconText: "\uf276" // pin (diagonal pushpin)
            iconSize: Style.font.caption
            foreground: pinned ? Commons.Color.accent : Commons.Color.foreground
            tooltipText: { var _ = config.language; return I18n.t("pin_tooltip") + (pinned ? " " + I18n.t("pin_pinned") : "") }
            onClicked: config.saveSettings({ autoHideOnFocusLoss: !config.autoHideOnFocusLoss })
          }

          // Settings button
          Button {
            focusable: true
            text: "⚙"
            tooltipText: { var _ = config.language; return I18n.t("open_settings") }
            fontSize: Style.font.caption
            onClicked: {
              // With auto-hide on, the terminal panel hides behind the
              // settings overlay when it grabs the keyboard; acceptable.
              Quickshell.execDetached(["omarchy-shell", "omaguake.bar", "openSettings"])
            }
          }

          // Slide Up / Minimize button
          Button {
            focusable: true
            text: "▲"
            tooltipText: { var _ = config.language; return I18n.t("hide_terminal", { chord: config.keybinding || "" }) }
            fontSize: Style.font.caption
            onClicked: root.hide()
          }

          // Pinned "+" button to open more tabs
          Button {
            focusable: true
            text: "+"
            tooltipText: { var _ = config.language; return I18n.t("open_new_tab") + " (CTRL + SHIFT + T)" }
            fontSize: Style.font.body
            onClicked: root.createTab()
          }
        }
      }

      // Outer Frame Border
      Rectangle {
        anchors.fill: parent
        color: "transparent"
        border.color: root.secondaryText
        border.width: 1
        radius: Style.cornerRadius
        enabled: false
      }

      // --- Drag-to-resize edge grips (see begin/update/endDrag functions) ---
      // Accent edge appears on hover as the grab affordance. When the panel is
      // aligned left or right, the edge pinned to the work-area boundary is
      // not a resize target, so its grip drops the accent and resize cursor
      // (it keeps the plain click behavior of the margin strip).
      MouseArea {
        id: widthGripLeft
        z: 20
        hoverEnabled: true
        x: 0
        y: config.tabsPosition === "top" ? tabBar.height : 0
        width: 20
        height: Math.max(0, parent.height - tabBar.height)
        cursorShape: root.isWidthGripLive(-1) ? Qt.SizeHorCursor : Qt.ArrowCursor
        onPressed: function(mouse) { root.beginWidthDrag(widthGripLeft, -1, mouse) }
        onPositionChanged: function(mouse) { root.updateWidthDrag(widthGripLeft, -1, mouse) }
        onReleased: root.endWidthDrag()
        onCanceled: root.endWidthDrag()

        Rectangle {
          anchors.left: parent.left
          anchors.top: parent.top
          anchors.bottom: parent.bottom
          width: 2
          color: Commons.Color.accent
          opacity: 0.75
          visible: root.isWidthGripLive(-1) && (widthGripLeft.containsMouse || widthGripLeft.pressed)
        }
      }

      MouseArea {
        id: widthGripRight
        z: 20
        hoverEnabled: true
        x: parent.width - 20
        y: config.tabsPosition === "top" ? tabBar.height : 0
        width: 20
        height: Math.max(0, parent.height - tabBar.height)
        cursorShape: root.isWidthGripLive(1) ? Qt.SizeHorCursor : Qt.ArrowCursor
        onPressed: function(mouse) { root.beginWidthDrag(widthGripRight, 1, mouse) }
        onPositionChanged: function(mouse) { root.updateWidthDrag(widthGripRight, 1, mouse) }
        onReleased: root.endWidthDrag()
        onCanceled: root.endWidthDrag()

        Rectangle {
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.bottom: parent.bottom
          width: 2
          color: Commons.Color.accent
          opacity: 0.75
          visible: root.isWidthGripLive(1) && (widthGripRight.containsMouse || widthGripRight.pressed)
        }
      }

      // Bottom edge: 6px over the tab bar's vertical padding when the bar is
      // at the bottom (default), over the terminal's last text line when the
      // bar is at the top.
      MouseArea {
        id: heightGripBottom
        z: 20
        hoverEnabled: true
        x: 0
        y: parent.height - 6
        width: parent.width
        height: 6
        cursorShape: Qt.SizeVerCursor
        onPressed: function(mouse) { root.beginHeightDrag(heightGripBottom, mouse) }
        onPositionChanged: function(mouse) { root.updateHeightDrag(heightGripBottom, mouse) }
        onReleased: root.endHeightDrag()
        onCanceled: root.endHeightDrag()

        Rectangle {
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          height: 2
          color: Commons.Color.accent
          opacity: 0.75
          visible: heightGripBottom.containsMouse || heightGripBottom.pressed
        }
      }

      // Peak-end toast: install-dependency.sh summons the overlay once
      // qmltermwidget is in and fires the installDone IPC above.
      Rectangle {
        visible: root.installDone
        width: installToastRow.implicitWidth + Style.space(24)
        height: installToastRow.implicitHeight + Style.space(12)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(12)
        radius: Style.cornerRadius
        color: Commons.Color.background
        border.color: Commons.Color.accent
        border.width: 1
        Row {
          id: installToastRow
          anchors.centerIn: parent
          spacing: Style.space(8)
          Text {
            text: "\u2713"
            color: Commons.Color.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }
          Text {
            text: { var _l = config.language; return I18n.t("install_done") }
            color: Commons.Color.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            anchors.verticalCenter: parent.verticalCenter
          }
        }
      }
    }
  }
}

