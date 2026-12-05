import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "i18n.js" as I18n

PanelWindow {
  id: root

  property var configManager: null

  // Configuration properties
  property string currentKeybinding: ""
  // real, not int: edge-drag stores fractional percents (see snapPercent) and
  // int would truncate the precision on save.
  property real panelHeightPercent: 50
  property real panelWidthPercent: 100
  property int overlayOpacityPercent: 90
  property int scrollSpeed: 3
  property string tabsPosition: "bottom"
  property string panelAlignment: "center"
  property string selectedLanguage: ""

  function scrollSpeedLabel(val) {
    var v = Math.round(Math.max(1, Math.min(5, val || 3)))
    return root.tr("speed_level_" + v)
  }

  function tr(key, params) {
    // selectedLanguage is referenced only to register it as a binding
    // dependency: re-evaluates translated text when the language changes.
    var _ = selectedLanguage
    return I18n.t(key, params)
  }

  onSelectedLanguageChanged: {
    I18n.setLanguageOverride(selectedLanguage)
  }

  property bool gesturesEnabled: false
  property int gestureFingers: 3
  property bool autoHideOnFocusLoss: true
  property bool followTheme: true

  // Text-role contrast: Color.muted measures 2.25:1 and Color.urgent 3.37:1
  // against Color.background on the current Omarchy theme - both fail WCAG
  // AA for text. Composite legible variants for text roles; borders keep the
  // raw tokens (non-text UI only needs 3:1).
  readonly property color secondaryText: Util.alpha(Commons.Color.foreground, 0.72)
  readonly property color errorText: Qt.lighter(Commons.Color.urgent, 1.6)

  // Escape emits this so the bar closes the panel (see BarWidget.qml).
  signal closeRequested()

  // Status & conflict properties from status process
  property bool suggestedKeyConflict: false
  property string suggestedKeyConflictMessage: ""
  property bool suggestedGestureConflict: false
  property string suggestedGestureConflictMessage: ""
  property var suggestedGestureRewriteTargets: []
  property var keySuggestions: []

  // Interactive Record Key Dialog state
  property bool recordingDialogOpen: false
  property string recordedChord: ""
  property bool recordedConflict: false
  property string recordedConflictMessage: ""
  property var recordedSuggestions: []
  property bool isCheckingRecordedKey: false

  // Key Conflict Dialog state
  property bool keyConflictDialogOpen: false

  // Gestures Conflict Dialog state
  property bool gestureConflictDialogOpen: false

  // Partial / Failed Apply Recovery Dialog state
  property bool hasPendingRestore: false
  property bool applyResultDialogOpen: false
  property bool applyResultPartial: false
  property bool applyResultCanRetry: true
  property bool applyResultCanRestore: false
  property bool applyResultCanDiscard: false
  property string applyResultTitle: ""
  property string applyResultMessage: ""

  // Language Dialog state
  property bool languageDialogOpen: false

  readonly property var languageList: [
    { code: "", label: "System Default (Auto)" },
    { code: "en", label: "English" },
    { code: "nl", label: "Nederlands / Vlaams (Dutch)" },
    { code: "es", label: "Español (Spanish)" },
    { code: "fr", label: "Français (French)" },
    { code: "de", label: "Deutsch (German)" },
    { code: "it", label: "Italiano (Italian)" },
    { code: "pt", label: "Português (Portuguese)" },
    { code: "no", label: "Norsk (Norwegian)" },
    { code: "sv", label: "Svenska (Swedish)" },
    { code: "fi", label: "Suomi (Finnish)" },
    { code: "ru", label: "Русский (Russian)" },
    { code: "hr", label: "Hrvatski (Croatian)" },
    { code: "zh", label: "中文 (Chinese)" },
    { code: "ja", label: "日本語 (Japanese)" },
    { code: "ar", label: "العربية (Arabic)" }
  ]

  function languageDisplayName(code) {
    if (!code) return tr("lang_system")
    for (var i = 0; i < languageList.length; i++) {
      if (languageList[i].code === code) return languageList[i].label
    }
    return code
  }

  // Custom Gestures Dialog state
  property bool customGesturesDialogOpen: false
  property int candidateGestureFingers: 3
  property bool customGestureConflict: false
  property string customGestureConflictMessage: ""
  property var customGestureRewriteTargets: []

  // Vertical tab bar (Panel / Input / General / About)
  property string settingsTab: "panel"
  // Literal plane-15 Nerd Font glyphs: QML's \u escape only accepts 4 hex digits.
  readonly property var settingsTabModel: [
    { key: "panel",   iconText: "󰖯", title: root.tr("tab_panel_title"),   desc: root.tr("tab_panel_desc") },
    { key: "input",   iconText: "󰌌", title: root.tr("tab_input_title"),   desc: root.tr("tab_input_desc") },
    { key: "general", iconText: "󰒓", title: root.tr("tab_general_title"), desc: root.tr("tab_general_desc") },
    { key: "about",   iconText: "󰋽", title: root.tr("tab_about_title"),   desc: root.tr("tab_about_desc") }
  ]

  // Centered overlay (the PlugBrug settings pattern): a full-screen
  // transparent surface with a scrim and a centered fixed-height card,
  // replacing the old bar-anchored PopupCard.
  property bool open: false
  visible: open
  anchors { top: true; bottom: true; left: true; right: true }
  color: "transparent"
  WlrLayershell.namespace: "guake-settings"
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
  exclusionMode: ExclusionMode.Ignore

  readonly property real cardContentWidth: Style.space(242) + 1 + 2 * Style.space(16) + Style.space(593)
  // The card sizes to its content: the tallest of the four tab bodies wins,
  // so switching tabs never resizes the card. Only a screen that cannot fit
  // that content caps the height (then the tab body scrolls, header pinned).
  // Offscreen test shims report zero geometry; fall back to the natural size.
  readonly property real tallestTabHeight: Math.max(
    panelTabCol.implicitHeight, inputTabCol.implicitHeight,
    generalTabCol.implicitHeight, aboutTabCol.implicitHeight)
  readonly property real settingsFooterHeight: footerCol.implicitHeight + Style.space(10)
  readonly property real settingsCardHeight: {
    const natural = 2 * Style.space(20) + headerCol.implicitHeight + Style.space(10) +
      tallestTabHeight + settingsFooterHeight
    const cap = root.height > 0 ? root.height - Style.space(48) : natural
    return Math.max(Style.space(240), Math.min(natural, cap))
  }

  onOpenChanged: {
    if (open) {
      loadCurrentSettings()
      refreshStatus()
      bodyArrive.restart()
    } else {
      recordingDialogOpen = false
      customGesturesDialogOpen = false
      keyConflictDialogOpen = false
      gestureConflictDialogOpen = false
      applyResultDialogOpen = false
      languageDialogOpen = false
    }
  }

  function selectTab(key) {
    root.settingsTab = String(key)
    scrollArea.contentY = 0
  }

  function moveTab(dir) {
    const keys = root.settingsTabModel.map(function (m) { return String(m.key) })
    const i = Math.max(0, keys.indexOf(String(root.settingsTab)))
    const next = Math.min(keys.length - 1, Math.max(0, i + dir))
    root.selectTab(keys[next])
    // Focus must follow the selection, or Enter/Space keeps re-selecting
    // the old delegate (review D-002).
    const del = tabRepeater.itemAt(next)
    if (del) del.forceActiveFocus()
  }

  function nudgeSlider(slider, dir) {
    // Arrow keys step through the slider's own moved() path, so snapping,
    // saving and liveValue behave exactly like a drag tick. RTL mirrors the
    // visual fill, so the physical arrow direction flips.
    const flip = slider.mirrored ? -1 : 1
    slider.moved(slider.value + dir * flip * slider.step)
  }

  function snapPercent(val, fallback) {
    // Same job as ConfigManager.clampPercent (parse, clamp 20..100, keep two
    // decimals for edge-drag precision); reuse it so the range contract and
    // the rounding can never drift between settings UI and persistence.
    if (!configManager) return fallback
    return configManager.clampPercent(val, 20, 100, fallback)
  }

  function loadCurrentSettings() {
    if (configManager) {
      panelHeightPercent = snapPercent(configManager.heightPercent, 50)
      panelWidthPercent = snapPercent(configManager.widthPercent, 100)
      overlayOpacityPercent = snapPercent(configManager.overlayOpacityPercent, 90)
      scrollSpeed = Math.max(1, Math.min(5, configManager.scrollSpeed || 3))
      tabsPosition = configManager.tabsPosition || "bottom"
      panelAlignment = configManager.panelAlignment || "center"
      selectedLanguage = configManager.language || ""
      I18n.setLanguageOverride(selectedLanguage)
      currentKeybinding = configManager.keybinding || ""
      gesturesEnabled = configManager.gesturesEnabled || false
      gestureFingers = configManager.gestureFingers || 3
      autoHideOnFocusLoss = configManager.autoHideOnFocusLoss !== false
      followTheme = configManager.followTheme !== false
    }
  }

  function openRecordingModal() {
    root.recordedChord = ""
    root.recordedConflict = false
    root.recordedConflictMessage = ""
    root.recordedSuggestions = []
    root.isCheckingRecordedKey = false
    root.recordingDialogOpen = true
    Qt.callLater(function() {
      recordKeyCatcher.forceActiveFocus()
    })
  }

  function refreshStatus() {
    if (!configManager) return
    statusProc.command = [configManager.conflictCheckerScript, "status"]
    statusProc.running = true
  }

  function checkRecordedKey(chord) {
    if (!configManager || !chord) return
    isCheckingRecordedKey = true
    // Drop the previous check's result so a slow re-check can't show it
    // while the new one is still running.
    recordedConflict = false
    recordedConflictMessage = ""
    recordedSuggestions = []
    keyCheckProc.command = [configManager.conflictCheckerScript, "check-key", chord]
    keyCheckProc.running = true
  }

  function checkCustomGesture(fingers) {
    if (!configManager) return
    customGestureConflict = false
    customGestureConflictMessage = ""
    customGestureRewriteTargets = []
    gestureCheckProc.command = [configManager.conflictCheckerScript, "check-gesture", String(fingers)]
    gestureCheckProc.running = true
  }

  // Snapshot for rolling back when the conflict-checker apply fails
  property string prevKeybinding: ""
  property bool prevGesturesEnabled: false
  property int prevGestureFingers: 3
  property bool pendingGestureApply: false
  property bool isApplying: false
  property var lastApplyParams: null

  function _baseName(p) {
    var s = String(p || "")
    var idx = s.lastIndexOf("/")
    return idx >= 0 ? s.slice(idx + 1) : s
  }

  function formatApplyFailure(res) {
    if (res.journal_mismatch === true) {
      return res.error || root.tr("apply_tool_failed")
    }
    var lines = []
    if (res.bindings_updated === true) {
      lines.push(root.tr("modal_apply_partial_bindings_ok"))
    }
    if (res.gestures_updated && res.gestures_updated.length > 0) {
      var names = []
      for (var i = 0; i < res.gestures_updated.length; i++) {
        names.push(_baseName(res.gestures_updated[i]))
      }
      lines.push(root.tr("modal_apply_partial_gestures_ok", { files: names.join(", ") }))
    }
    if (res.gestures_failed && res.gestures_failed.length > 0) {
      var failParts = []
      for (var j = 0; j < res.gestures_failed.length; j++) {
        var f = res.gestures_failed[j]
        failParts.push(_baseName(f.path) + " (" + (f.error || "error") + ")")
      }
      lines.push(root.tr("modal_apply_partial_gestures_fail", { details: failParts.join("; ") }))
    }
    if (res.reload_ok === false && res.reload_error) {
      lines.push(root.tr("modal_apply_partial_reload_fail", { error: res.reload_error }))
    }
    if (lines.length === 0) {
      return res.error || root.tr("apply_tool_failed")
    }
    return lines.join("\n")
  }

  function _runApplyCommand(params, isRetry) {
    if (!configManager) return
    if (params.disableGestures && !Array.isArray(params.approvedGestureTargets)) {
      return
    }
    root.isApplying = true
    var cmd = [
      configManager.conflictCheckerScript,
      "apply",
      params.chord,
      params.gesturesEnabled ? "1" : "0",
      String(params.gestureFingers),
      params.unbindKey ? "1" : "0",
      params.disableGestures ? "1" : "0",
      isRetry ? "1" : "0"
    ]
    if (params.disableGestures) {
      cmd.push(JSON.stringify(params.approvedGestureTargets))
    }
    applyProc.command = cmd
    applyProc.running = true
  }

  function applyKeybindingDirectly(chord, unbindKey) {
    if (!configManager || root.isApplying) return
    prevKeybinding = currentKeybinding
    prevGesturesEnabled = gesturesEnabled
    prevGestureFingers = gestureFingers
    pendingGestureApply = false
    var params = {
      chord: chord,
      gesturesEnabled: gesturesEnabled,
      gestureFingers: gestureFingers,
      unbindKey: !!unbindKey,
      disableGestures: false,
      approvedGestureTargets: null
    }
    lastApplyParams = params
    currentKeybinding = chord
    _runApplyCommand(params, false)
  }

  function applyGesturesDirectly(enabled, fingers, disableGestures, approvedTargets) {
    if (!configManager || root.isApplying) return
    if (disableGestures && !Array.isArray(approvedTargets)) return
    prevKeybinding = currentKeybinding
    prevGesturesEnabled = gesturesEnabled
    prevGestureFingers = gestureFingers
    pendingGestureApply = true
    var params = {
      chord: currentKeybinding,
      gesturesEnabled: !!enabled,
      gestureFingers: fingers,
      unbindKey: false,
      disableGestures: !!disableGestures,
      approvedGestureTargets: disableGestures ? approvedTargets : null
    }
    lastApplyParams = params
    gesturesEnabled = !!enabled
    gestureFingers = fingers
    _runApplyCommand(params, false)
  }

  function retryLastApply() {
    if (!configManager || root.isApplying || !root.lastApplyParams || !root.applyResultCanRetry) return
    root.applyResultDialogOpen = false
    root.currentKeybinding = root.lastApplyParams.chord
    root.gesturesEnabled = root.lastApplyParams.gesturesEnabled
    root.gestureFingers = root.lastApplyParams.gestureFingers
    _runApplyCommand(root.lastApplyParams, true)
  }

  function restorePendingConfig() {
    if (!configManager || root.isApplying) return
    root.isApplying = true
    restoreProc.command = [configManager.conflictCheckerScript, "restore"]
    restoreProc.running = true
  }

  function discardPendingRecovery() {
    if (!configManager || root.isApplying) return
    root.isApplying = true
    discardProc.command = [configManager.conflictCheckerScript, "discard-recovery"]
    discardProc.running = true
  }

  function saveToConfig() {
    if (configManager) {
      configManager.saveSettings({
        heightPercent: panelHeightPercent,
        widthPercent: panelWidthPercent,
        overlayOpacityPercent: overlayOpacityPercent,
        scrollSpeed: scrollSpeed,
        tabsPosition: tabsPosition,
        panelAlignment: panelAlignment,
        language: selectedLanguage,
        keybinding: currentKeybinding,
        gesturesEnabled: gesturesEnabled,
        gestureFingers: gestureFingers,
        autoHideOnFocusLoss: autoHideOnFocusLoss,
        followTheme: followTheme
      })
    }
  }

  // Shared General-tab toggle row: bold title + wrapped description on the
  // left, keyboard-activatable switch on the right. One layout so every
  // toggle row is identical; objectName stays findable for the a11y tests.
  component SettingToggle: Item {
    required property string titleKey
    required property string descKey
    required property string toggleName
    required property bool isOn
    signal activated()

    width: parent.width
    height: Math.max(textCol.implicitHeight, sw.implicitHeight)

    Column {
      id: textCol
      anchors.left: parent.left
      anchors.right: sw.left
      anchors.rightMargin: Style.spacing.sm
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      Text {
        text: root.tr(titleKey)
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
        color: Commons.Color.foreground
      }
      Text {
        text: root.tr(descKey)
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        color: root.secondaryText
        width: parent.width
        wrapMode: Text.WordWrap
      }
    }

    ToggleSwitch {
      id: sw
      objectName: toggleName
      checked: isOn
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      activeFocusOnTab: true
      // The component's cursor ring doubles as the keyboard
      // focus indicator; activation reuses its own toggled().
      hasCursor: sw.activeFocus
      Keys.onReturnPressed: sw.toggled()
      Keys.onEnterPressed: sw.toggled()
      Keys.onSpacePressed: sw.toggled()
      Accessible.role: Accessible.CheckBox
      Accessible.name: root.tr(titleKey)
      Accessible.checked: isOn
      Accessible.onToggleAction: sw.toggled()
      onToggled: activated()
    }
  }

  // Shared slider row: live-updating title (+optional description) above a
  // keyboard-able slider with preset buttons. snap()/commit()/pick() carry
  // the per-setting validation and persistence differences.
  component SliderRow: Column {
    required property string titleText
    property string descText: ""
    required property string a11yName
    required property string sliderName
    property real minV: 20
    property real maxV: 100
    property real stepV: 5
    required property real sliderValue
    required property var snap // function(rawValue) -> snapped
    required property var commit // function(snapped) - slider path (debounced save)
    required property var pick // function(value) - preset path (immediate save)
    property var presets: [] // [{ label, val }]
    property real presetWidth: 46

    width: parent.width
    spacing: Style.space(5)

    Column {
      width: parent.width
      spacing: Style.space(1)
      Text {
        text: titleText
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
        color: Commons.Color.foreground
      }
      Text {
        text: descText
        visible: descText !== ""
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        color: root.secondaryText
        width: parent.width
        wrapMode: Text.WordWrap
      }
    }

    Row {
      width: parent.width
      spacing: Style.spacing.sm

      Item {
        width: parent.width - presetRow.width - Style.spacing.sm
        height: sw.implicitHeight

        PanelSlider {
          id: sw
          objectName: sliderName
          anchors.fill: parent
          minimum: minV
          maximum: maxV
          step: stepV
          integer: true
          value: sliderValue
          activeFocusOnTab: true
          Keys.onRightPressed: root.nudgeSlider(sw, 1)
          Keys.onLeftPressed: root.nudgeSlider(sw, -1)
          Keys.onUpPressed: root.nudgeSlider(sw, 1)
          Keys.onDownPressed: root.nudgeSlider(sw, -1)
          Accessible.role: Accessible.Slider
          Accessible.name: a11yName
          Accessible.onIncreaseAction: root.nudgeSlider(sw, 1)
          Accessible.onDecreaseAction: root.nudgeSlider(sw, -1)
          onMoved: function(v) {
            var snapped = snap(v)
            if (sliderValue !== snapped) commit(snapped)
            sw.liveValue = snapped
          }

          BorderSurface {
            // Keyboard focus ring: PanelSlider has no internal
            // focus state, so draw it at the instantiation site.
            anchors.fill: parent
            visible: sw.activeFocus
            color: "transparent"
            borderSpec: Border.controlSpec("focus", Commons.Color.foreground, Commons.Color.accent)
          }
        }

        MouseArea {
          anchors.fill: parent
          acceptedButtons: Qt.NoButton
          onWheel: function(wheel) {
            scrollArea.contentY = Math.max(0, Math.min(scrollArea.contentHeight - scrollArea.height, scrollArea.contentY - wheel.angleDelta.y))
          }
        }
      }

      Row {
        id: presetRow
        spacing: Style.space(4)
        Repeater {
          model: presets
          delegate: Button {
            focusable: true
            width: Style.space(presetWidth)
            horizontalPadding: 0
            text: modelData.label
            fontSize: Style.font.body
            selected: sliderValue === modelData.val
            onClicked: {
              if (sliderValue !== modelData.val) pick(modelData.val)
            }
          }
        }
      }
    }
  }

  // Backdrop scrim; a click on it closes the panel (replaces the old
  // PopupCard HyprlandFocusGrab dismissal).
  Rectangle {
    anchors.fill: parent
    color: Qt.rgba(0, 0, 0, 0.65)
  }

  MouseArea {
    anchors.fill: parent
    onClicked: root.closeRequested()
  }

  BorderSurface {
    id: settingsCard
    anchors.centerIn: parent
    width: root.width > 0
      ? Math.min(cardContentWidth, root.width - Style.space(48))
      : cardContentWidth
    height: settingsCardHeight
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.flat(Commons.Color.accent, Style.normalBorderWidth)
    LayoutMirroring.enabled: { var _lang = root.selectedLanguage; return I18n.isRtl() }
    LayoutMirroring.childrenInherit: true

    // Swallow clicks inside the card: without this, presses on the header,
    // margins or tab gaps fall through the non-accepting surfaces to the
    // full-window scrim MouseArea and close the panel (same guard as
    // DependencyDialog.qml's "Block clicks inside card from closing").
    MouseArea {
      anchors.fill: parent
      onClicked: {}
    }

    // Padded content area - replaces the old PopupCard content holder.
    Item {
      id: cardContent
      anchors.fill: parent
      anchors.margins: Style.space(20)

      // Background Processes
      Item {
        visible: false
        width: 0
        height: 0

        // Slider drags fire onMoved per step: properties mirror live, but coalesce
        // the file write so a drag doesn't rewrite settings.json dozens of times.
        // (Lives in this Item: the window's default property only accepts Items.)
        Timer {
          id: sliderSaveTimer
          interval: 250
          repeat: false
          onTriggered: root.saveToConfig()
          // A shell exit/reload inside the debounce window must not drop the
          // last drag: flush it here (saveToConfig guards configManager itself).
          Component.onDestruction: if (running) root.saveToConfig()
        }

        // Escape closes the panel unless a modal owns the keyboard: the record
        // and language modals and the conflict dialogs have their own Escape
        // handlers; the gesture-customize modal has none, so Escape closes it
        // before it would close the panel.
        Shortcut {
          sequence: "Escape"
          enabled: root.open && !root.recordingDialogOpen && !root.keyConflictDialogOpen
            && !root.gestureConflictDialogOpen && !root.applyResultDialogOpen && !root.languageDialogOpen
          onActivated: {
            if (root.customGesturesDialogOpen)
              root.customGesturesDialogOpen = false
            else
              root.closeRequested()
          }
        }

        Process {
          id: statusProc
          stdout: StdioCollector {
            onStreamFinished: {
              try {
                var s = JSON.parse(text)
                root.suggestedKeyConflict = s.suggested_key_conflict === true
                root.suggestedKeyConflictMessage = s.suggested_key_conflict_message || ""
                root.suggestedGestureConflict = s.suggested_gesture_conflict === true
                root.suggestedGestureConflictMessage = s.suggested_gesture_conflict_message || ""
                root.suggestedGestureRewriteTargets = s.suggested_gesture_rewrite_targets || []
                root.keySuggestions = s.key_suggestions || []
                // applied_key can be "" when the bindings.lua parse finds no own
                // bind - keep the configured value instead of blanking the UI.
                if (s.applied_key) root.currentKeybinding = s.applied_key
                if (s.applied_gestures !== undefined) root.gesturesEnabled = s.applied_gestures
                if (s.applied_gesture_fingers !== undefined) root.gestureFingers = s.applied_gesture_fingers
                root.hasPendingRestore = s.pending_restore === true
                if (root.applyResultDialogOpen && root.hasPendingRestore) {
                  root.applyResultCanRestore = true
                }
              } catch(e) {}
            }
          }
        }

        Process {
          id: keyCheckProc
          stdout: StdioCollector {
            onStreamFinished: {
              root.isCheckingRecordedKey = false
              try {
                var res = JSON.parse(text)
                root.recordedConflict = res.conflict === true
                root.recordedConflictMessage = res.message || ""
                root.recordedSuggestions = res.suggestions || []
              } catch (e) {
                root.recordedConflict = false
                root.recordedConflictMessage = ""
                root.recordedSuggestions = []
              }
            }
          }
        }

        Process {
          id: gestureCheckProc
          stdout: StdioCollector {
            onStreamFinished: {
              try {
                var res = JSON.parse(text)
                root.customGestureConflict = res.conflict === true
                root.customGestureConflictMessage = res.message || ""
                root.customGestureRewriteTargets = res.rewrite_targets || []
              } catch (e) {
                root.customGestureConflict = false
                root.customGestureConflictMessage = ""
                root.customGestureRewriteTargets = []
              }
            }
          }
        }

        Process {
          id: applyProc
          objectName: "applyProc"
          stdout: StdioCollector {
            objectName: "applyProcStdout"
            onStreamFinished: {
              root.isApplying = false
              var res = {}
              try { res = JSON.parse(String(text || "")) } catch(e) {}
              if (res.success === true) {
                root.hasPendingRestore = false
                root.applyResultDialogOpen = false
                root.applyResultCanRestore = false
                root.applyResultCanDiscard = false
                root.applyResultCanRetry = true
                root.lastApplyParams = null
                root.saveToConfig()
                root.refreshStatus()
                return
              }
              if (res.partial === true) {
                if (res.journal_mismatch === true) {
                  // A file in the pending recovery journal changed outside
                  // OmaGuake: keep the original journal intact, roll back UI
                  // display, block blind retry, and require an explicit
                  // recovery decision (discard recovery or restore matching).
                  root.currentKeybinding = root.prevKeybinding
                  root.gesturesEnabled = root.prevGesturesEnabled
                  root.gestureFingers = root.prevGestureFingers
                  root.hasPendingRestore = true
                  root.applyResultPartial = true
                  root.applyResultCanRetry = false
                  root.applyResultCanRestore = res.can_restore === true
                  root.applyResultCanDiscard = res.can_discard_recovery !== false
                  root.applyResultTitle = root.tr("modal_apply_mismatch_title")
                  root.applyResultMessage = root.formatApplyFailure(res)
                  root.applyResultDialogOpen = true
                  root.refreshStatus()
                  return
                }
                // Disk state changed partially (e.g. bindings.lua updated,
                // gesture rewrite partial/failed, or hyprctl reload failed):
                // never persist success in settings.json; surface the partial
                // result and let the user retry or restore.
                root.applyResultPartial = true
                root.applyResultCanRetry = !!root.lastApplyParams
                root.applyResultCanRestore = res.can_restore === true
                root.applyResultCanDiscard = false
                root.applyResultTitle = root.tr("modal_apply_partial_title")
                root.applyResultMessage = root.formatApplyFailure(res)
                root.applyResultDialogOpen = true
                root.refreshStatus()
                return
              }
              // Nothing was modified on disk: roll back optimistic UI state.
              root.currentKeybinding = root.prevKeybinding
              root.gesturesEnabled = root.prevGesturesEnabled
              root.gestureFingers = root.prevGestureFingers
              var p = root.lastApplyParams
              if (res.conflict_type === "key" && p && p.chord === "CTRL + SPACE" && !p.unbindKey) {
                root.suggestedKeyConflict = true
                root.suggestedKeyConflictMessage = res.error || root.tr("apply_tool_failed")
                root.keyConflictDialogOpen = true
              } else if (res.conflict_type === "gesture" && p && p.gesturesEnabled && p.gestureFingers === 3) {
                root.suggestedGestureConflict = true
                root.suggestedGestureConflictMessage = res.error || root.tr("apply_tool_failed")
                root.suggestedGestureRewriteTargets = res.rewrite_targets || []
                root.gestureConflictDialogOpen = true
              } else if (res.conflict_type === "gesture" && p && p.gesturesEnabled) {
                root.candidateGestureFingers = p.gestureFingers
                root.customGestureConflict = true
                root.customGestureConflictMessage = res.error || root.tr("apply_tool_failed")
                root.customGestureRewriteTargets = res.rewrite_targets || []
                root.customGesturesDialogOpen = true
              } else {
                root.applyResultPartial = false
                root.applyResultCanRetry = !!root.lastApplyParams
                root.applyResultCanRestore = root.hasPendingRestore
                root.applyResultCanDiscard = false
                root.applyResultTitle = root.tr("modal_apply_error_title")
                root.applyResultMessage = res.error || root.tr("apply_tool_failed")
                root.applyResultDialogOpen = true
              }
              root.refreshStatus()
            }
          }
        }

        Process {
          id: restoreProc
          objectName: "restoreProc"
          stdout: StdioCollector {
            objectName: "restoreProcStdout"
            onStreamFinished: {
              root.isApplying = false
              var res = {}
              try { res = JSON.parse(String(text || "")) } catch(e) {}
              if (res.success === true) {
                root.currentKeybinding = root.prevKeybinding
                root.gesturesEnabled = root.prevGesturesEnabled
                root.gestureFingers = root.prevGestureFingers
                root.hasPendingRestore = false
                root.applyResultDialogOpen = false
                root.applyResultCanRestore = false
                root.applyResultCanDiscard = false
                root.applyResultCanRetry = true
                root.lastApplyParams = null
                root.refreshStatus()
              } else {
                root.applyResultTitle = res.journal_mismatch === true
                  ? root.tr("modal_apply_mismatch_title")
                  : root.tr("modal_apply_error_title")
                root.applyResultMessage = res.error || root.tr("apply_tool_failed")
                if (res.journal_mismatch === true) {
                  root.applyResultCanRetry = false
                  root.applyResultCanRestore = res.can_restore === true
                  root.applyResultCanDiscard = res.can_discard_recovery !== false
                }
                if (res.files_restored === true) {
                  root.currentKeybinding = root.prevKeybinding
                  root.gesturesEnabled = root.prevGesturesEnabled
                  root.gestureFingers = root.prevGestureFingers
                  root.hasPendingRestore = false
                  root.applyResultCanRestore = false
                  root.applyResultCanDiscard = false
                }
                root.applyResultDialogOpen = true
                root.refreshStatus()
              }
            }
          }
        }

        Process {
          id: discardProc
          objectName: "discardProc"
          stdout: StdioCollector {
            objectName: "discardProcStdout"
            onStreamFinished: {
              root.isApplying = false
              var res = {}
              try { res = JSON.parse(String(text || "")) } catch(e) {}
              if (res.success === true) {
                root.currentKeybinding = root.prevKeybinding
                root.gesturesEnabled = root.prevGesturesEnabled
                root.gestureFingers = root.prevGestureFingers
                root.hasPendingRestore = false
                root.applyResultDialogOpen = false
                root.applyResultCanRestore = false
                root.applyResultCanDiscard = false
                root.applyResultCanRetry = false
                root.lastApplyParams = null
                root.refreshStatus()
              } else {
                root.hasPendingRestore = res.pending_restore !== false
                root.applyResultTitle = root.tr("modal_apply_error_title")
                root.applyResultMessage = res.error || root.tr("apply_tool_failed")
                root.applyResultDialogOpen = true
                root.refreshStatus()
              }
            }
          }
        }

        Connections {
          target: root.configManager
          function onSettingsLoaded() {
            if (root.open) {
              root.loadCurrentSettings()
            }
          }
        }
      }

      // The header stays pinned while the settings sections below it scroll
      // (the card height is capped via settingsCardHeight above).
      Column {
        id: headerCol
        // RTL mirroring hangs off each top-level child (the window root
        // rejects attached props; the card mirrors its own subtree).
        LayoutMirroring.enabled: { var _lang = root.selectedLanguage; return I18n.isRtl() }
        LayoutMirroring.childrenInherit: true
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Style.space(10)

        // Header
        Row {
          id: headerRow
          width: parent.width
          spacing: Style.space(14)

          // Header icon: sized to span the title + subtitle block
          Text {
            id: headerIcon
            text: "\uf489"
            font.family: Style.font.family
            font.pixelSize: Math.max(Style.font.heading, Math.round(headerTextCol.implicitHeight))
            color: Commons.Color.accent
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: headerTextCol
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Row {
              spacing: Style.space(8)

              Text {
                text: root.tr("config_title")
                font.family: Style.font.family
                font.pixelSize: Style.font.title
                font.bold: true
                color: Commons.Color.foreground
                anchors.verticalCenter: parent.verticalCenter
              }

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                height: Style.space(18)
                width: versionText.implicitWidth + Style.space(12)
                radius: Style.cornerRadius > 0 ? 4 : 0
                color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.15)
                border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.4)
                border.width: 1

                Text {
                  id: versionText
                  anchors.centerIn: parent
                  text: configManager && configManager.version ? "v" + configManager.version : ""
                  font.family: Style.font.family
                  font.pixelSize: Style.font.body
                  font.bold: true
                  color: Commons.Color.accent
                }
              }
            }

            Text {
              text: root.tr("config_subtitle")
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              color: root.secondaryText
              // One line whenever it fits the header row (was parent.width = the
              // narrower title-row width, so even short subtitles split in two).
              width: Math.min(implicitWidth, headerRow.width - headerIcon.implicitWidth - Style.space(14))
              wrapMode: Text.WordWrap
            }
          }
        }

        Rectangle {
          width: parent.width
          height: 1
          color: Util.alpha(Commons.Color.foreground, 0.1)
        }
      }

      // Two-column body: Left = Vertical Tab Rail, Right = Category Content
      Row {
        id: bodyRow
        LayoutMirroring.enabled: { var _lang = root.selectedLanguage; return I18n.isRtl() }
        LayoutMirroring.childrenInherit: true
        // Explicit edges: header pinned above, footer pinned below, body between.
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footerCol.top
        anchors.bottomMargin: Style.space(10)
        anchors.top: headerCol.bottom
        anchors.topMargin: Style.space(10)
        spacing: Style.space(16)
        // Gentle arrival: fade in on open. Animator (render thread), because
        // opacity on this complex subtree through a Behavior/NumberAnimation
        // composites it every frame; the fade only matters on open - the
        // window unmaps immediately on close.
        opacity: root.open ? 1 : 0
        OpacityAnimator {
          id: bodyArrive
          target: bodyRow
          from: 0
          to: 1
          duration: Style.duration(150)
        }

        // Left vertical tab rail
        Column {
          id: settingsTabBar
          width: Style.space(242)
          spacing: Style.space(8)

          Repeater {
            id: tabRepeater
            model: root.settingsTabModel
            delegate: BorderSurface {
              id: tabBtn
              objectName: "tabBtn_" + modelData.key
              width: settingsTabBar.width
              height: Style.space(54)
              padding: 0
              radius: Style.cornerRadius
              activeFocusOnTab: true

              readonly property bool active: root.settingsTab === modelData.key
              readonly property bool hovered: tabBtnMouse.containsMouse
              readonly property bool focused: tabBtn.activeFocus

              // Keyboard parity with the mouse path; Up/Down walks the rail.
              Keys.onReturnPressed: root.selectTab(modelData.key)
              Keys.onEnterPressed: root.selectTab(modelData.key)
              Keys.onSpacePressed: root.selectTab(modelData.key)
              Keys.onUpPressed: root.moveTab(-1)
              Keys.onDownPressed: root.moveTab(1)

              // Custom control (surface + MouseArea): expose it to screen
              // readers like a checkable tab button.
              Accessible.role: Accessible.Button
              Accessible.name: String(modelData.title)
              Accessible.onPressAction: root.selectTab(modelData.key)

              color: active
                ? Style.selectedFillFor(Commons.Color.foreground, Commons.Color.accent)
                : hovered ? Style.hoverFillFor(Commons.Color.foreground, Commons.Color.accent)
                : focused ? Style.focusFillFor(Commons.Color.foreground, Commons.Color.accent)
                : "transparent"
              borderSpec: active
                ? Border.flat(Commons.Color.accent, 1)
                : Border.controlSpec(focused ? "focus" : hovered ? "hover-cursor" : "normal",
                  Commons.Color.foreground, Commons.Color.accent)

              // Left active accent strip
              Rectangle {
                anchors.left: parent.left
                anchors.leftMargin: Style.space(3)
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(4)
                height: Style.space(34)
                radius: Style.space(2)
                color: Commons.Color.accent
                visible: tabBtn.active
              }

              Row {
                anchors.fill: parent
                anchors.leftMargin: Style.space(14)
                anchors.rightMargin: Style.space(12)
                spacing: Style.space(12)

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  text: String(modelData.iconText)
                  color: tabBtn.active ? Commons.Color.accent : Commons.Color.foreground
                  font.family: Style.font.family
                  font.pixelSize: Style.font.title
                }

                Column {
                  anchors.verticalCenter: parent.verticalCenter
                  width: parent.width - Style.space(42)
                  spacing: Style.space(2)

                  Text {
                    width: parent.width
                    elide: Text.ElideRight
                    text: String(modelData.title)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    font.bold: tabBtn.active
                    color: Commons.Color.foreground
                  }

                  Text {
                    width: parent.width
                    elide: Text.ElideRight
                    text: String(modelData.desc)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    color: Qt.darker(Commons.Color.foreground, 1.55)
                  }
                }
              }

              MouseArea {
                id: tabBtnMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.selectTab(modelData.key)
              }
            }
          }
        }

        // Hairline separator between tab rail and content
        Rectangle {
          id: tabSeparator
          width: 1
          height: settingsContentCol.height
          color: Util.alpha(Commons.Color.foreground, 0.08)
        }

        // Right scrollable tab body column
        Column {
          id: settingsContentCol
          width: bodyRow.width - settingsTabBar.width - tabSeparator.width - 2 * bodyRow.spacing
          spacing: 0

          Flickable {
            id: scrollArea
            width: parent.width
            height: bodyRow.height
            // Bound to the active tab column's own implicitHeight rather than
            // childrenRect so hidden tabs cannot inject phantom scrollable height.
            contentHeight: Math.max(Style.space(1),
              root.settingsTab === "panel" ? panelTabCol.implicitHeight
                : root.settingsTab === "input" ? inputTabCol.implicitHeight
                  : root.settingsTab === "general" ? generalTabCol.implicitHeight
                    : aboutTabCol.implicitHeight)
            contentWidth: width
            // Flickable clips its content implicitly; no extra clip pass.
            boundsBehavior: Flickable.StopAtBounds
            interactive: !(heightSlider.dragging || widthSlider.dragging || opacitySlider.dragging || scrollSpeedSlider.dragging)
            ScrollBar.vertical: ScrollBar {
              policy: ScrollBar.AsNeeded
              width: 6
            }

            Column {
              id: contentCol
              width: scrollArea.width
              spacing: 0

              // =================================================================
              // TAB 1: Panel (size, alignment, tab bar position, resizing hints)
              // =================================================================
              Column {
                id: panelTabCol
                visible: root.settingsTab === "panel"
                width: parent.width
                spacing: Style.space(10)

                // Overlay Height Setting
                SliderRow {
                  titleText: root.tr("panel_height", { val: root.panelHeightPercent })
                  a11yName: root.tr("panel_height", { val: root.panelHeightPercent })
                  sliderName: "heightSlider"
                  sliderValue: root.panelHeightPercent
                  presets: [
                    { label: "30%", val: 30 },
                    { label: "50%", val: 50 },
                    { label: "75%", val: 75 },
                    { label: "100%", val: 100 }
                  ]
                  snap: function(v) { return root.snapPercent(v, 50) }
                  commit: function(s) {
                    root.panelHeightPercent = s
                    sliderSaveTimer.restart()
                  }
                  pick: function(v) {
                    root.panelHeightPercent = v
                    root.saveToConfig()
                  }
                }

                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }

                // Overlay Width Setting
                SliderRow {
                  titleText: root.tr("panel_width", { val: root.panelWidthPercent })
                  descText: root.tr("panel_width_desc")
                  a11yName: root.tr("panel_width", { val: root.panelWidthPercent })
                  sliderName: "widthSlider"
                  sliderValue: root.panelWidthPercent
                  presets: [
                    { label: "50%", val: 50 },
                    { label: "75%", val: 75 },
                    { label: "90%", val: 90 },
                    { label: "100%", val: 100 }
                  ]
                  snap: function(v) { return root.snapPercent(v, 100) }
                  commit: function(s) {
                    root.panelWidthPercent = s
                    sliderSaveTimer.restart()
                  }
                  pick: function(v) {
                    root.panelWidthPercent = v
                    root.saveToConfig()
                  }
                }

                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }

                // Terminal Opacity Setting
                SliderRow {
                  titleText: root.tr("terminal_opacity", { val: root.overlayOpacityPercent })
                  descText: root.tr("terminal_opacity_desc")
                  a11yName: root.tr("terminal_opacity", { val: root.overlayOpacityPercent })
                  sliderName: "opacitySlider"
                  sliderValue: root.overlayOpacityPercent
                  presets: [
                    { label: "50%", val: 50 },
                    { label: "75%", val: 75 },
                    { label: "90%", val: 90 },
                    { label: "100%", val: 100 }
                  ]
                  snap: function(v) { return root.snapPercent(v, 90) }
                  commit: function(s) {
                    root.overlayOpacityPercent = s
                    sliderSaveTimer.restart()
                  }
                  pick: function(v) {
                    root.overlayOpacityPercent = v
                    root.saveToConfig()
                  }
                }

                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }

                // Panel Alignment (horizontal placement, matters below 100% width)
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  Column {
                    width: parent.width
                    spacing: Style.space(1)
                    Text {
                      text: root.tr("panel_alignment")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: true
                      color: Commons.Color.foreground
                    }
                    Text {
                      text: root.tr("panel_alignment_desc")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      color: root.secondaryText
                      width: parent.width
                      wrapMode: Text.WordWrap
                    }
                  }

                  Row {
                    width: parent.width
                    spacing: Style.spacing.sm
                    Button {
                      focusable: true
                      width: Math.floor((parent.width - 2 * Style.spacing.sm) / 3)
                      text: root.tr("align_left")
                      selected: root.panelAlignment === "left"
                      onClicked: {
                        if (root.panelAlignment !== "left") {
                          root.panelAlignment = "left"
                          root.saveToConfig()
                        }
                      }
                    }
                    Button {
                      focusable: true
                      width: Math.floor((parent.width - 2 * Style.spacing.sm) / 3)
                      text: root.tr("align_center")
                      selected: root.panelAlignment === "center"
                      onClicked: {
                        if (root.panelAlignment !== "center") {
                          root.panelAlignment = "center"
                          root.saveToConfig()
                        }
                      }
                    }
                    Button {
                      focusable: true
                      width: Math.floor((parent.width - 2 * Style.spacing.sm) / 3)
                      text: root.tr("align_right")
                      selected: root.panelAlignment === "right"
                      onClicked: {
                        if (root.panelAlignment !== "right") {
                          root.panelAlignment = "right"
                          root.saveToConfig()
                        }
                      }
                    }
                  }
                }

                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }

                // Tab Bar Position
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  Column {
                    width: parent.width
                    spacing: Style.space(1)
                    Text {
                      text: root.tr("tabs_position")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: true
                      color: Commons.Color.foreground
                    }
                    Text {
                      text: root.tr("tabs_position_desc")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      color: root.secondaryText
                      width: parent.width
                      wrapMode: Text.WordWrap
                    }
                  }

                  Row {
                    width: parent.width
                    spacing: Style.spacing.sm
                    Button {
                      focusable: true
                      width: Math.floor((parent.width - Style.spacing.sm) / 2)
                      text: root.tr("tabs_bottom")
                      selected: root.tabsPosition === "bottom"
                      onClicked: {
                        if (root.tabsPosition !== "bottom") {
                          root.tabsPosition = "bottom"
                          root.saveToConfig()
                        }
                      }
                    }
                    Button {
                      focusable: true
                      width: Math.floor((parent.width - Style.spacing.sm) / 2)
                      text: root.tr("tabs_top")
                      selected: root.tabsPosition === "top"
                      onClicked: {
                        if (root.tabsPosition !== "top") {
                          root.tabsPosition = "top"
                          root.saveToConfig()
                        }
                      }
                    }
                  }
                }
              }

              // =================================================================
              // TAB 2: Input (keybinding, trackpad gestures, scroll speed)
              // =================================================================
              Column {
                id: inputTabCol
                visible: root.settingsTab === "input"
                width: parent.width
                spacing: Style.space(10)

                // Global Shortcut Keybinding (Not applied by default, offers suggested & custom recording)
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  Column {
                    width: parent.width
                    spacing: Style.space(1)
                    Text {
                      text: root.tr("keybinding_title")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: true
                      color: Commons.Color.foreground
                    }
                    Text {
                      text: root.tr("keybinding_desc")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      color: root.secondaryText
                      width: parent.width
                      wrapMode: Text.WordWrap
                    }
                  }

                  // Action buttons row
                  Row {
                    id: keybindBtnRow
                    width: parent.width
                    spacing: Style.spacing.sm

                    readonly property real trashW: !!root.currentKeybinding ? (Style.space(38) + Style.spacing.sm) : 0
                    readonly property real actionBtnW: Math.floor((width - trashW - Style.spacing.sm) / 2)

                    // Suggested Keybinding button
                    Button {
                      focusable: true
                      width: keybindBtnRow.actionBtnW
                      readonly property bool isSuggestedAssigned: root.currentKeybinding === "CTRL + SPACE"
                      text: isSuggestedAssigned ? root.tr("assigned_key", { chord: "CTRL + SPACE" }) : root.tr("apply_suggested_key")
                      enabled: !isSuggestedAssigned
                      selected: isSuggestedAssigned
                      opacity: enabled ? 1.0 : (isSuggestedAssigned ? 0.9 : 0.45)
                      tooltipText: isSuggestedAssigned
                        ? root.tr("key_assigned_tooltip", { chord: "CTRL + SPACE" })
                        : (root.suggestedKeyConflict
                           ? (root.suggestedKeyConflictMessage + " " + root.tr("click_to_resolve"))
                           : root.tr("key_suggested_tooltip"))
                      onClicked: {
                        if (root.suggestedKeyConflict) {
                          root.keyConflictDialogOpen = true
                        } else {
                          root.applyKeybindingDirectly("CTRL + SPACE", false)
                        }
                      }
                    }

                    // Record Custom Keybinding button
                    Button {
                      focusable: true
                      width: keybindBtnRow.actionBtnW
                      readonly property bool isCustomAssigned: !!root.currentKeybinding && root.currentKeybinding !== "CTRL + SPACE"
                      text: isCustomAssigned ? root.tr("assigned_key", { chord: root.currentKeybinding }) : root.tr("record_custom_key")
                      selected: isCustomAssigned
                      tooltipText: isCustomAssigned
                        ? root.tr("key_record_tooltip", { chord: root.currentKeybinding })
                        : root.tr("key_record_default_tooltip")
                      onClicked: root.openRecordingModal()
                    }

                    // Remove shortcut button
                    Button {
                      focusable: true
                      visible: !!root.currentKeybinding
                      width: Style.space(38)
                      iconText: "\uf1f8"
                      iconSize: Style.font.body
                      tooltipText: root.tr("remove_shortcut_tooltip")
                      onClicked: root.applyKeybindingDirectly("", false)
                    }
                  }
                }

                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }

                // Trackpad Gestures (Not applied by default, offers suggested & custom)
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  Column {
                    width: parent.width
                    spacing: Style.space(1)
                    Text {
                      text: root.tr("gestures_title")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: true
                      color: Commons.Color.foreground
                    }
                    Text {
                      text: root.tr("gestures_desc")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      color: root.secondaryText
                      width: parent.width
                      wrapMode: Text.WordWrap
                    }
                  }

                  // Action buttons row
                  Row {
                    id: gesturesBtnRow
                    width: parent.width
                    spacing: Style.spacing.sm

                    readonly property real trashW: root.gesturesEnabled ? (Style.space(38) + Style.spacing.sm) : 0
                    readonly property real actionBtnW: Math.floor((width - trashW - Style.spacing.sm) / 2)

                    // Suggested Gestures button
                    Button {
                      focusable: true
                      width: gesturesBtnRow.actionBtnW
                      readonly property bool isSuggestedGestAssigned: root.gesturesEnabled && root.gestureFingers === 3
                      text: isSuggestedGestAssigned ? root.tr("assigned_gestures", { fingers: "3" }) : root.tr("apply_suggested_gestures")
                      enabled: !isSuggestedGestAssigned
                      selected: isSuggestedGestAssigned
                      opacity: enabled ? 1.0 : (isSuggestedGestAssigned ? 0.9 : 0.45)
                      tooltipText: isSuggestedGestAssigned
                        ? root.tr("gestures_assigned_tooltip", { fingers: "3" })
                        : (root.suggestedGestureConflict
                           ? (root.suggestedGestureConflictMessage + " " + root.tr("click_to_resolve"))
                           : root.tr("gestures_suggested_tooltip"))
                      onClicked: {
                        if (root.suggestedGestureConflict) {
                          root.gestureConflictDialogOpen = true
                        } else {
                          root.applyGesturesDirectly(true, 3, false)
                        }
                      }
                    }

                    // Custom Gestures button
                    Button {
                      focusable: true
                      width: gesturesBtnRow.actionBtnW
                      readonly property bool isCustomGestAssigned: root.gesturesEnabled && root.gestureFingers !== 3
                      text: isCustomGestAssigned ? root.tr("assigned_gestures", { fingers: root.gestureFingers }) : root.tr("custom_gestures")
                      selected: isCustomGestAssigned
                      tooltipText: isCustomGestAssigned
                        ? root.tr("gestures_customize_tooltip", { fingers: root.gestureFingers })
                        : root.tr("gestures_default_tooltip")
                      onClicked: {
                        root.candidateGestureFingers = root.gestureFingers || 3
                        root.checkCustomGesture(root.candidateGestureFingers)
                        root.customGesturesDialogOpen = true
                      }
                    }

                    // Remove gestures button
                    Button {
                      focusable: true
                      visible: root.gesturesEnabled
                      width: Style.space(38)
                      iconText: "\uf1f8"
                      iconSize: Style.font.body
                      tooltipText: root.tr("remove_gestures_tooltip")
                      onClicked: root.applyGesturesDirectly(false, 3, false)
                    }
                  }
                }

                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }

                // Terminal Scroll Speed Setting
                SliderRow {
                  titleText: root.tr("scroll_speed", { val: root.scrollSpeed }) + " · " + root.scrollSpeedLabel(root.scrollSpeed)
                  descText: root.tr("scroll_speed_desc")
                  a11yName: root.tr("scroll_speed", { val: root.scrollSpeed })
                  sliderName: "scrollSpeedSlider"
                  minV: 1
                  maxV: 5
                  stepV: 1
                  sliderValue: root.scrollSpeed
                  presetWidth: 62
                  presets: [
                    { label: root.tr("speed_min"), val: 1 },
                    { label: root.tr("speed_normal"), val: 3 },
                    { label: root.tr("speed_max"), val: 5 }
                  ]
                  snap: function(v) { return Math.round(Math.max(1, Math.min(5, v))) }
                  commit: function(s) {
                    root.scrollSpeed = s
                    sliderSaveTimer.restart()
                  }
                  pick: function(v) {
                    root.scrollSpeed = v
                    root.saveToConfig()
                  }
                }
                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }

                // Panel Resizing (fixed shortcuts + drag hints; intentionally not
                // adjustable - the shortcuts are hardcoded in TerminalView.qml)
                Column {
                  width: parent.width
                  spacing: Style.space(1)

                  Text {
                    text: root.tr("resize_title")
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    font.bold: true
                    color: Commons.Color.foreground
                  }
                  Text {
                    text: root.tr("resize_desc_keys", { inc: "CTRL + SHIFT + +", dec: "CTRL + SHIFT + -" })
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    color: root.secondaryText
                    width: parent.width
                    wrapMode: Text.WordWrap
                  }
                  Text {
                    text: root.tr("resize_desc_drag")
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                    color: root.secondaryText
                    width: parent.width
                    wrapMode: Text.WordWrap
                  }
                }
              }

              // =================================================================
              // TAB 3: General (language, opacity, auto-hide, follow theme)
              // =================================================================
              Column {
                id: generalTabCol
                visible: root.settingsTab === "general"
                width: parent.width
                spacing: Style.space(10)

                // Interface Language Setting
                Column {
                  width: parent.width
                  spacing: Style.space(5)

                  Column {
                    width: parent.width
                    spacing: Style.space(1)
                    Text {
                      text: root.tr("language_title")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: true
                      color: Commons.Color.foreground
                    }
                    Text {
                      text: root.tr("language_desc")
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      color: root.secondaryText
                      width: parent.width
                      wrapMode: Text.WordWrap
                    }
                  }

                  Button {
                    focusable: true
                    width: parent.width
                    text: "🌐  " + root.languageDisplayName(root.selectedLanguage)
                    fontSize: Style.font.bodySmall
                    onClicked: {
                      root.languageDialogOpen = true
                    }
                  }
                }

                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }


                // Focus Behavior
                SettingToggle {
                  titleKey: "autohide_title"
                  descKey: "autohide_desc"
                  toggleName: "autoHideToggle"
                  isOn: root.autoHideOnFocusLoss
                  onActivated: {
                    root.autoHideOnFocusLoss = !root.autoHideOnFocusLoss
                    root.saveToConfig()
                  }
                }

                Rectangle {
                  width: parent.width
                  height: 1
                  color: Util.alpha(Commons.Color.foreground, 0.08)
                }

                // System theme follow-through
                SettingToggle {
                  titleKey: "follow_theme_title"
                  descKey: "follow_theme_desc"
                  toggleName: "followThemeToggle"
                  isOn: root.followTheme
                  onActivated: {
                    root.followTheme = !root.followTheme
                    root.saveToConfig()
                  }
                }
              }

              // =================================================================
              // TAB 4: About (plugin identity, dependencies, project links)
              // =================================================================
              AboutTab {
                id: aboutTabCol
                visible: root.settingsTab === "about"
                configManager: root.configManager
                language: root.selectedLanguage
                secondaryText: root.secondaryText
              }
            }
          }
        }
      }

      // Footer: full-width hairline above a right-aligned Close button, the
      // PlugBrug settings strip (closing is not an affirmative action: no accent).
      Column {
        id: footerCol
        LayoutMirroring.enabled: { var _lang = root.selectedLanguage; return I18n.isRtl() }
        LayoutMirroring.childrenInherit: true
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        spacing: Style.space(10)

        Rectangle {
          // The divider spans the whole card, past the content margins.
          width: parent.width + 2 * Style.space(20)
          x: -Style.space(20)
          height: 1
          color: Util.alpha(Commons.Color.foreground, 0.18)
        }

        Row {
          width: parent.width
          layoutDirection: Qt.RightToLeft
          Button {
            focusable: true
            text: root.tr("settings_close")
            Accessible.role: Accessible.Button
            Accessible.name: text
            onClicked: root.closeRequested()
          }
        }
      }

      // =========================================================================
      // MODAL 1: Record Custom Keybinding Dialog with Automatic Conflict Resolving
      // =========================================================================
      Rectangle {
        visible: root.recordingDialogOpen
        LayoutMirroring.enabled: { var _lang = root.selectedLanguage; return I18n.isRtl() }
        LayoutMirroring.childrenInherit: true
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.7)
        radius: Style.cornerRadius
        z: 100

        MouseArea {
          anchors.fill: parent
          onClicked: {} // swallow clicks
        }

        // Modal Card
        Rectangle {
          width: parent.width - Style.space(32)
          height: recordCol.implicitHeight + Style.space(32)
          anchors.centerIn: parent
          radius: Style.cornerRadius
          color: Commons.Color.background
          border.color: Commons.Color.accent
          border.width: 1

          // Key catcher item
          Item {
            id: recordKeyCatcher
            anchors.fill: parent
            focus: root.recordingDialogOpen

            Keys.priority: Keys.BeforeItem
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) {
                root.recordingDialogOpen = false
                event.accepted = true
                return
              }

              var mods = []
              if (event.modifiers & Qt.ControlModifier) mods.push("CTRL")
              if (event.modifiers & Qt.AltModifier) mods.push("ALT")
              if (event.modifiers & Qt.MetaModifier) mods.push("SUPER")
              if (event.modifiers & Qt.ShiftModifier) mods.push("SHIFT")

              var keyStr = ""
              var k = event.key
              if (k === Qt.Key_Space) keyStr = "SPACE"
              else if (k >= Qt.Key_F1 && k <= Qt.Key_F12) keyStr = "F" + (k - Qt.Key_F1 + 1)
              else if (k === Qt.Key_QuoteLeft || k === Qt.Key_AsciiTilde) keyStr = "GRAVE"
              else if (k === Qt.Key_Return || k === Qt.Key_Enter) keyStr = "RETURN"
              else if (k === Qt.Key_Tab) keyStr = "TAB"
              else if (k === Qt.Key_Backspace) keyStr = "BACKSPACE"
              else if (k === Qt.Key_Plus || (k === Qt.Key_Equal && (event.modifiers & Qt.ShiftModifier))) keyStr = "+"
              else if (k === Qt.Key_Equal) keyStr = "="
              else if (k === Qt.Key_Minus || k === Qt.Key_Underscore) keyStr = "-"
              else if (k === Qt.Key_Up) keyStr = "UP"
              else if (k === Qt.Key_Down) keyStr = "DOWN"
              else if (k === Qt.Key_Left) keyStr = "LEFT"
              else if (k === Qt.Key_Right) keyStr = "RIGHT"
              else if (k === Qt.Key_PageUp) keyStr = "PAGEUP"
              else if (k === Qt.Key_PageDown) keyStr = "PAGEDOWN"
              else if (k === Qt.Key_Home) keyStr = "HOME"
              else if (k === Qt.Key_End) keyStr = "END"
              else if (k >= Qt.Key_A && k <= Qt.Key_Z) keyStr = String.fromCharCode(k)
              else if (k >= Qt.Key_0 && k <= Qt.Key_9) keyStr = String.fromCharCode(k)
              else if (event.text && event.text.length === 1 && event.text.trim().length > 0) {
                keyStr = event.text.toUpperCase()
              }

              if (keyStr) {
                var chord = (mods.length > 0 ? mods.join(" + ") + " + " : "") + keyStr
                root.recordedChord = chord
                root.checkRecordedKey(chord)
                event.accepted = true
              }
            }
          }

          Column {
            id: recordCol
            anchors.fill: parent
            anchors.margins: Style.space(16)
            spacing: Style.space(14)

            // Modal Header
            Row {
              width: parent.width
              Text {
                text: root.tr("modal_record_title")
                font.family: Style.font.family
                font.pixelSize: Style.font.heading
                font.bold: true
                color: Commons.Color.foreground
              }
            }

            // Recording Display Box
            Rectangle {
              width: parent.width
              height: 60
              radius: Style.cornerRadius > 0 ? 6 : 0
              color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.08)
              border.color: Commons.Color.accent
              border.width: 1

              Row {
                anchors.centerIn: parent
                spacing: 8

                Text {
                  text: root.recordedChord ? "⌨" : "⏺"
                  font.family: Style.font.family
                  font.pixelSize: Style.font.title
                  color: Commons.Color.accent
                  anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                  text: root.recordedChord || root.tr("modal_record_instructions")
                  font.family: Style.font.family
                  font.pixelSize: root.recordedChord ? Style.font.heading : Style.font.body
                  font.bold: !!root.recordedChord
                  color: root.recordedChord ? Commons.Color.foreground : root.secondaryText
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
            }

            // Live Conflict / Status message
            Rectangle {
              visible: !!root.recordedChord
              width: parent.width
              height: recStatusText.implicitHeight + 16
              radius: Style.cornerRadius > 0 ? 4 : 0
              color: root.recordedConflict ? Qt.rgba(0.9, 0.2, 0.2, 0.15) : Qt.rgba(0.2, 0.8, 0.3, 0.15)
              border.color: root.recordedConflict ? Commons.Color.urgent : Commons.Color.accent
              border.width: 1

              Row {
                anchors.fill: parent
                anchors.margins: 8
                spacing: 8

                Text {
                  text: root.recordedConflict ? "⚠" : "✓"
                  font.family: Style.font.family
                  font.pixelSize: Style.font.body
                  color: root.recordedConflict ? root.errorText : Commons.Color.accent
                  anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                  id: recStatusText
                  width: parent.width - 24
                  text: root.isCheckingRecordedKey ? root.tr("modal_record_verifying") : (root.recordedConflict ? root.recordedConflictMessage : root.tr("modal_record_available", { chord: root.recordedChord }))
                  textFormat: Text.PlainText
                  font.family: Style.font.family
                  font.pixelSize: Style.font.body
                  wrapMode: Text.WordWrap
                  color: root.recordedConflict ? root.errorText : Commons.Color.foreground
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
            }

            // Automatic Conflict Resolving: Suggested Alternatives
            Column {
              visible: root.recordedConflict && root.recordedSuggestions.length > 0
              width: parent.width
              spacing: 6

              Text {
                text: root.tr("modal_record_alternatives")
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                font.bold: true
                color: Commons.Color.foreground
                width: parent.width
                wrapMode: Text.WordWrap
              }

              Row {
                spacing: 6
                Repeater {
                  model: root.recordedSuggestions
                  delegate: Button {
                    focusable: true
                    text: root.tr("modal_record_use_alt", { chord: modelData })
                    fontSize: Style.font.body
                    tooltipText: root.tr("tip_select_alt", { chord: modelData })
                    onClicked: {
                      root.recordedChord = modelData
                      root.checkRecordedKey(modelData)
                    }
                  }
                }
              }
            }

            // Override option if conflict
            Row {
              visible: root.recordedConflict
              width: parent.width
              spacing: 8

              Text {
                text: root.tr("modal_record_ownership")
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                color: root.secondaryText
                width: parent.width
                wrapMode: Text.WordWrap
                anchors.verticalCenter: parent.verticalCenter
              }

              Button {
                focusable: true
                text: root.tr("modal_record_override")
                fontSize: Style.font.body
                tooltipText: root.tr("tip_unbind_assign")
                onClicked: {
                  root.applyKeybindingDirectly(root.recordedChord, true)
                  root.recordingDialogOpen = false
                }
              }
            }

            // Modal Action Buttons
            Row {
              anchors.right: parent.right
              spacing: Style.spacing.sm

              Button {
                focusable: true
                width: Math.max(recApplyBtn.implicitWidth, Style.space(120))
                text: root.tr("cancel")
                onClicked: root.recordingDialogOpen = false
              }

              Button {
                focusable: true
                id: recApplyBtn
                width: Math.max(implicitWidth, Style.space(120))
                text: root.tr("modal_record_apply")
                selected: true
                enabled: !!root.recordedChord && !root.recordedConflict && !root.isCheckingRecordedKey
                opacity: enabled ? 1.0 : 0.4
                onClicked: {
                  root.applyKeybindingDirectly(root.recordedChord, false)
                  root.recordingDialogOpen = false
                }
              }
            }
          }
        }
      }

      // =========================================================================
      // MODAL 2: Custom Gestures Dialog
      // =========================================================================
      Rectangle {
        visible: root.customGesturesDialogOpen
        LayoutMirroring.enabled: { var _lang = root.selectedLanguage; return I18n.isRtl() }
        LayoutMirroring.childrenInherit: true
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.7)
        radius: Style.cornerRadius
        z: 100

        MouseArea {
          anchors.fill: parent
          onClicked: {} // swallow clicks
        }

        // Modal Card
        Rectangle {
          width: parent.width - Style.space(32)
          height: customGestCol.implicitHeight + Style.space(32)
          anchors.centerIn: parent
          radius: Style.cornerRadius
          color: Commons.Color.background
          border.color: Commons.Color.accent
          border.width: 1

          Column {
            id: customGestCol
            anchors.fill: parent
            anchors.margins: Style.space(16)
            spacing: Style.space(14)

            Text {
              text: root.tr("modal_gestures_title")
              font.family: Style.font.family
              font.pixelSize: Style.font.heading
              font.bold: true
              color: Commons.Color.foreground
            }

            Text {
              text: root.tr("modal_gestures_subtitle")
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              color: root.secondaryText
              width: parent.width
              wrapMode: Text.WordWrap
            }

            Row {
              width: parent.width
              spacing: Style.spacing.sm

              Button {
                focusable: true
                width: Math.floor((parent.width - Style.spacing.sm) / 2)
                text: root.tr("modal_gestures_3_fingers")
                selected: root.candidateGestureFingers === 3
                onClicked: {
                  root.candidateGestureFingers = 3
                  root.checkCustomGesture(3)
                }
              }

              Button {
                focusable: true
                width: Math.floor((parent.width - Style.spacing.sm) / 2)
                text: root.tr("modal_gestures_4_fingers")
                selected: root.candidateGestureFingers === 4
                onClicked: {
                  root.candidateGestureFingers = 4
                  root.checkCustomGesture(4)
                }
              }
            }

            // Conflict / Status box
            Rectangle {
              width: parent.width
              height: gestStatusMsgText.implicitHeight + 16
              radius: Style.cornerRadius > 0 ? 4 : 0
              color: root.customGestureConflict ? Qt.rgba(0.9, 0.2, 0.2, 0.15) : Qt.rgba(0.2, 0.8, 0.3, 0.15)
              border.color: root.customGestureConflict ? Commons.Color.urgent : Commons.Color.accent
              border.width: 1

              Row {
                anchors.fill: parent
                anchors.margins: 8
                spacing: 8

                Text {
                  text: root.customGestureConflict ? "⚠" : "✓"
                  font.family: Style.font.family
                  font.pixelSize: Style.font.body
                  color: root.customGestureConflict ? root.errorText : Commons.Color.accent
                  anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                  id: gestStatusMsgText
                  width: parent.width - 24
                  text: root.customGestureConflict ? root.customGestureConflictMessage : root.tr("modal_gestures_available", { fingers: root.candidateGestureFingers })
                  textFormat: Text.PlainText
                  font.family: Style.font.family
                  font.pixelSize: Style.font.body
                  wrapMode: Text.WordWrap
                  color: root.customGestureConflict ? root.errorText : Commons.Color.foreground
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
            }

            // Action Buttons
            Row {
              anchors.right: parent.right
              spacing: Style.spacing.sm

              Button {
                focusable: true
                width: Math.max(gestApplyBtn.implicitWidth, Style.space(120))
                text: root.tr("cancel")
                onClicked: root.customGesturesDialogOpen = false
              }

              Button {
                focusable: true
                visible: root.customGestureConflict
                text: root.tr("modal_gestures_replace")
                fontSize: Style.font.body
                tooltipText: root.tr("tip_disable_gesture_assign", { fingers: root.candidateGestureFingers })
                onClicked: {
                  root.applyGesturesDirectly(true, root.candidateGestureFingers, true, root.customGestureRewriteTargets)
                  root.customGesturesDialogOpen = false
                }
              }

              Button {
                focusable: true
                id: gestApplyBtn
                width: Math.max(implicitWidth, Style.space(120))
                visible: !root.customGestureConflict
                text: root.tr("modal_gestures_apply")
                selected: true
                enabled: !root.customGestureConflict
                opacity: enabled ? 1.0 : 0.4
                onClicked: {
                  root.applyGesturesDirectly(true, root.candidateGestureFingers, false)
                  root.customGesturesDialogOpen = false
                }
              }
            }
          }
        }
      }

      // =========================================================================
      // MODAL 3: Keybinding Conflict Resolution Dialog
      // =========================================================================
      ConflictDialog {
        open: root.keyConflictDialogOpen
        title: root.tr("modal_conflict_key_title")
        message: root.suggestedKeyConflictMessage || root.tr("modal_conflict_key_default_msg")
        proceedLabel: root.tr("modal_how_proceed")
        cancelLabel: root.tr("modal_cancel")
        onClosed: root.keyConflictDialogOpen = false

        // Option 1: Replace existing keybinding
        Button {
          focusable: true
          width: parent.width
          text: root.tr("modal_conflict_key_replace")
          selected: true
          tooltipText: root.tr("tip_conflict_replace_key")
          onClicked: {
            root.keyConflictDialogOpen = false
            root.applyKeybindingDirectly("CTRL + SPACE", true)
          }
        }

        // Option 2: Record a different keybinding
        Button {
          focusable: true
          width: parent.width
          text: root.tr("modal_conflict_key_choose_diff")
          tooltipText: root.tr("tip_conflict_record_alt")
          onClicked: {
            root.keyConflictDialogOpen = false
            root.openRecordingModal()
          }
        }

        // Quick conflict-free suggestions row
        Row {
          visible: root.keySuggestions && root.keySuggestions.length > 0
          spacing: 6
          Text {
            text: root.tr("modal_conflict_key_alternatives")
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            color: root.secondaryText
            anchors.verticalCenter: parent.verticalCenter
          }
          Repeater {
            model: root.keySuggestions
            delegate: Button {
              focusable: true
              text: root.tr("modal_conflict_key_assign", { chord: modelData })
              fontSize: Style.font.body
              tooltipText: root.tr("tip_use_candidate", { chord: modelData })
              onClicked: {
                root.keyConflictDialogOpen = false
                root.applyKeybindingDirectly(modelData, false)
              }
            }
          }
        }
      }

      // =========================================================================
      // MODAL 4: Gesture Conflict Resolution Dialog
      // =========================================================================
      ConflictDialog {
        open: root.gestureConflictDialogOpen
        title: root.tr("modal_conflict_gest_title")
        message: root.suggestedGestureConflictMessage || root.tr("modal_conflict_gest_default_msg")
        proceedLabel: root.tr("modal_how_proceed")
        cancelLabel: root.tr("modal_cancel")
        onClosed: root.gestureConflictDialogOpen = false

        // Option 1: Replace existing gesture
        Button {
          focusable: true
          width: parent.width
          text: root.tr("modal_conflict_gest_replace")
          selected: true
          tooltipText: root.tr("tip_conflict_replace_gestures")
          onClicked: {
            root.gestureConflictDialogOpen = false
            root.applyGesturesDirectly(true, 3, true, root.suggestedGestureRewriteTargets)
          }
        }

        // Option 2: Choose 4-finger gestures
        Button {
          focusable: true
          width: parent.width
          text: root.tr("modal_conflict_gest_4finger")
          tooltipText: root.tr("tip_conflict_custom_gestures")
          onClicked: {
            root.gestureConflictDialogOpen = false
            root.candidateGestureFingers = 4
            root.checkCustomGesture(4)
            root.customGesturesDialogOpen = true
          }
        }
      }

      // =========================================================================
      // MODAL 4B: Partial Apply / Reload Failure Recovery Dialog
      // =========================================================================
      ConflictDialog {
        objectName: "applyResultDialog"
        open: root.applyResultDialogOpen
        title: root.applyResultTitle || root.tr("modal_apply_partial_title")
        message: root.applyResultMessage
        proceedLabel: root.tr("modal_how_proceed")
        cancelLabel: root.tr("modal_apply_close")
        onClosed: {
          root.applyResultDialogOpen = false
          root.refreshStatus()
        }

        // Option 1: Retry apply / Hyprland reload (blocked when journal mismatched)
        Button {
          objectName: "applyRetryBtn"
          focusable: true
          visible: root.applyResultCanRetry && !!root.lastApplyParams
          enabled: !root.isApplying
          width: parent.width
          text: root.tr("modal_apply_retry")
          selected: true
          tooltipText: root.tr("tip_apply_retry")
          onClicked: root.retryLastApply()
        }

        // Option 2: Restore previous Hyprland configuration files
        Button {
          objectName: "applyRestoreBtn"
          focusable: true
          visible: root.applyResultCanRestore
          enabled: !root.isApplying
          width: parent.width
          text: root.tr("modal_apply_restore")
          tooltipText: root.tr("tip_apply_restore")
          onClicked: root.restorePendingConfig()
        }

        // Option 3: Explicit recovery decision to discard journal and keep disk files
        Button {
          objectName: "applyDiscardBtn"
          focusable: true
          visible: root.applyResultCanDiscard
          enabled: !root.isApplying
          width: parent.width
          text: root.tr("modal_apply_discard_recovery")
          tooltipText: root.tr("tip_apply_discard_recovery")
          onClicked: root.discardPendingRecovery()
        }
      }

      // =========================================================================
      // MODAL 5: Language Selection Dialog
      // =========================================================================
      Rectangle {
        visible: root.languageDialogOpen
        LayoutMirroring.enabled: { var _lang = root.selectedLanguage; return I18n.isRtl() }
        LayoutMirroring.childrenInherit: true
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.7)
        radius: Style.cornerRadius
        z: 110

        MouseArea {
          anchors.fill: parent
          onClicked: {} // Block clicks outside the dialog
        }

        Item {
          anchors.fill: parent
          focus: root.languageDialogOpen

          Keys.priority: Keys.BeforeItem
          Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape) {
              root.languageDialogOpen = false
              event.accepted = true
            }
          }
        }

        Rectangle {
          width: parent.width - Style.space(32)
          height: Math.min(parent.height - Style.space(40), langModalCol.implicitHeight + Style.space(32))
          anchors.centerIn: parent
          radius: Style.cornerRadius
          color: Commons.Color.background
          border.color: Commons.Color.accent
          border.width: 1

          Column {
            id: langModalCol
            anchors.fill: parent
            anchors.margins: Style.space(16)
            spacing: Style.space(12)

            Row {
              spacing: Style.spacing.sm
              Text {
                text: "🌐"
                font.family: Style.font.family
                font.pixelSize: Style.font.heading
                anchors.verticalCenter: parent.verticalCenter
              }
              Text {
                text: root.tr("language_title")
                font.family: Style.font.family
                font.pixelSize: Style.font.heading
                font.bold: true
                color: Commons.Color.foreground
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            Text {
              text: root.tr("language_desc")
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              color: root.secondaryText
              width: parent.width
              wrapMode: Text.WordWrap
            }

            ScrollView {
              width: parent.width
              height: Style.space(260)
              clip: true

              ListView {
                id: langListView
                anchors.fill: parent
                spacing: Style.space(4)
                model: root.languageList

                delegate: Button {
                  focusable: true
                  width: langListView.width
                  selected: root.selectedLanguage === modelData.code
                  text: (root.selectedLanguage === modelData.code ? "✓  " : "    ") + (modelData.code === "" ? root.tr("lang_system") : modelData.label)
                  fontSize: Style.font.bodySmall
                  leftAlign: true
                  onClicked: {
                    root.selectedLanguage = modelData.code
                    root.languageDialogOpen = false
                    root.saveToConfig()
                  }
                }
              }
            }

            // Footer / Cancel
            Row {
              anchors.right: parent.right
              spacing: Style.spacing.sm

              Button {
                focusable: true
                text: root.tr("cancel")
                onClicked: root.languageDialogOpen = false
              }
            }
          }
        }
      }
    }
  }
}
