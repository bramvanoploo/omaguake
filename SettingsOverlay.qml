import QtQuick
import QtQuick.Controls
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "i18n.js" as I18n

PopupCard {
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

  padding: Style.space(20)
  contentWidth: fittedContentWidth(Style.space(593))
  // The options below the header scroll, so the card no longer grows with
  // the number of settings: cap the height at 65% of the space the bar leaves.
  readonly property real maxCardHeight: availableCardHeight > 0 ? Math.round(availableCardHeight * 0.648) : 0
  contentHeight: fittedContentHeight(headerCol.implicitHeight + Style.space(10) + contentCol.implicitHeight, maxCardHeight)

  onOpenChanged: {
    if (open) {
      loadCurrentSettings()
      refreshStatus()
    } else {
      recordingDialogOpen = false
      customGesturesDialogOpen = false
      keyConflictDialogOpen = false
      gestureConflictDialogOpen = false
      languageDialogOpen = false
    }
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
    gestureCheckProc.command = [configManager.conflictCheckerScript, "check-gesture", String(fingers)]
    gestureCheckProc.running = true
  }

  // Snapshot for rolling back when the conflict-checker apply fails
  property string prevKeybinding: ""
  property bool prevGesturesEnabled: false
  property int prevGestureFingers: 3
  property bool pendingGestureApply: false

  function applyKeybindingDirectly(chord, unbind) {
    if (!configManager) return
    prevKeybinding = currentKeybinding
    pendingGestureApply = false
    currentKeybinding = chord
    applyProc.command = [
      configManager.conflictCheckerScript,
      "apply",
      chord,
      gesturesEnabled ? "1" : "0",
      String(gestureFingers),
      unbind ? "1" : "0"
    ]
    applyProc.running = true
  }

  function applyGesturesDirectly(enabled, fingers, unbind) {
    if (!configManager) return
    prevGesturesEnabled = gesturesEnabled
    prevGestureFingers = gestureFingers
    pendingGestureApply = true
    gesturesEnabled = enabled
    gestureFingers = fingers
    applyProc.command = [
      configManager.conflictCheckerScript,
      "apply",
      currentKeybinding,
      enabled ? "1" : "0",
      String(fingers),
      unbind ? "1" : "0"
    ]
    applyProc.running = true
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
        autoHideOnFocusLoss: autoHideOnFocusLoss
      })
    }
  }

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
        && !root.gestureConflictDialogOpen && !root.languageDialogOpen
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
            root.keySuggestions = s.key_suggestions || []
            // applied_key can be "" when the bindings.lua parse finds no own
            // bind - keep the configured value instead of blanking the UI.
            if (s.applied_key) root.currentKeybinding = s.applied_key
            if (s.applied_gestures !== undefined) root.gesturesEnabled = s.applied_gestures
            if (s.applied_gesture_fingers !== undefined) root.gestureFingers = s.applied_gesture_fingers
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
          } catch (e) {
            root.customGestureConflict = false
            root.customGestureConflictMessage = ""
          }
        }
      }
    }

    Process {
      id: applyProc
      stdout: StdioCollector {
        onStreamFinished: {
          var res = {}
          try { res = JSON.parse(String(text || "")) } catch(e) {}
          if (res.success === true) {
            root.saveToConfig()
          } else {
            // Hyprland was left untouched: don't persist a chord/gesture set
            // that was never applied - roll back and show the reason in the
            // matching conflict dialog. Also covers a failed parse (script
            // crashed): treat that as "not applied" rather than success.
            if (root.pendingGestureApply) {
              root.gesturesEnabled = root.prevGesturesEnabled
              root.gestureFingers = root.prevGestureFingers
              root.suggestedGestureConflict = true
              root.suggestedGestureConflictMessage = res.error || "The keybinding tool did not report success."
              root.gestureConflictDialogOpen = true
            } else {
              root.currentKeybinding = root.prevKeybinding
              root.suggestedKeyConflict = true
              root.suggestedKeyConflictMessage = res.error || "The keybinding tool did not report success."
              root.keyConflictDialogOpen = true
            }
          }
          root.refreshStatus()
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
  // (the card height is capped via contentHeight above).
  Column {
    id: headerCol
    // RTL mirroring (the PopupCard root rejects attached props, so it hangs
    // off each top-level child instead).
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
              text: "v" + (configManager && configManager.version ? configManager.version : "1.1.1")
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

  Flickable {
    id: scrollArea
    LayoutMirroring.enabled: { var _lang = root.selectedLanguage; return I18n.isRtl() }
    LayoutMirroring.childrenInherit: true
    // Explicit edges: header pinned above, rest fills. (anchors.fill + a top
    // override rendered wrong here - keep the plain form.)
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.top: headerCol.bottom
    anchors.topMargin: Style.space(10)
    // Gentle arrival: the settings panel used to appear at full opacity.
    opacity: root.open ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: Style.duration(150) } }
    contentHeight: contentCol.implicitHeight
    contentWidth: width
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    interactive: !(heightSlider.dragging || widthSlider.dragging || opacitySlider.dragging || scrollSpeedSlider.dragging)
    ScrollBar.vertical: ScrollBar {
      policy: ScrollBar.AsNeeded
      width: 6
    }

    Column {
      id: contentCol
      width: scrollArea.width
      spacing: Style.space(10)

    // 1. Interface Language Setting (All the way at the top)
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

    // 2. Overlay Height Setting
    Column {
      width: parent.width
      spacing: Style.space(5)

      Row {
        width: parent.width
        Text {
          text: root.tr("panel_height", { val: root.panelHeightPercent })
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: Commons.Color.foreground
        }
      }

      Row {
        width: parent.width
        spacing: Style.spacing.sm

        Item {
          width: parent.width - heightPresetRow.width - Style.spacing.sm
          height: heightSlider.implicitHeight

          PanelSlider {
            id: heightSlider
            anchors.fill: parent
            minimum: 20
            maximum: 100
            step: 5
            integer: true
            value: root.panelHeightPercent
            onMoved: function(v) {
              var snapped = root.snapPercent(v, 50)
              if (root.panelHeightPercent !== snapped) {
                root.panelHeightPercent = snapped
                sliderSaveTimer.restart()
              }
              heightSlider.liveValue = snapped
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
          id: heightPresetRow
          spacing: Style.space(4)
          Repeater {
            model: [30, 50, 75, 100]
            delegate: Button {
              focusable: true
              width: Style.space(46)
              horizontalPadding: 0
              text: modelData + "%"
              fontSize: Style.font.body
              selected: root.panelHeightPercent === modelData
              onClicked: {
                if (root.panelHeightPercent !== modelData) {
                  root.panelHeightPercent = modelData
                  root.saveToConfig()
                }
              }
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

    // 3. Overlay Width Setting
    Column {
      width: parent.width
      spacing: Style.space(5)

      Column {
        width: parent.width
        spacing: Style.space(1)
        Text {
          text: root.tr("panel_width", { val: root.panelWidthPercent })
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: Commons.Color.foreground
        }
        Text {
          text: root.tr("panel_width_desc")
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
          width: parent.width - widthPresetRow.width - Style.spacing.sm
          height: widthSlider.implicitHeight

          PanelSlider {
            id: widthSlider
            anchors.fill: parent
            minimum: 20
            maximum: 100
            step: 5
            integer: true
            value: root.panelWidthPercent
            onMoved: function(v) {
              var snapped = root.snapPercent(v, 100)
              if (root.panelWidthPercent !== snapped) {
                root.panelWidthPercent = snapped
                sliderSaveTimer.restart()
              }
              widthSlider.liveValue = snapped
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
          id: widthPresetRow
          spacing: Style.space(4)
          Repeater {
            model: [50, 75, 90, 100]
            delegate: Button {
              focusable: true
              width: Style.space(46)
              horizontalPadding: 0
              text: modelData + "%"
              fontSize: Style.font.body
              selected: root.panelWidthPercent === modelData
              onClicked: {
                if (root.panelWidthPercent !== modelData) {
                  root.panelWidthPercent = modelData
                  root.saveToConfig()
                }
              }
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

    // 4. Terminal Opacity Setting
    Column {
      width: parent.width
      spacing: Style.space(5)

      Column {
        width: parent.width
        spacing: Style.space(1)
        Text {
          text: root.tr("terminal_opacity", { val: root.overlayOpacityPercent })
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: Commons.Color.foreground
        }
        Text {
          text: root.tr("terminal_opacity_desc")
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
          width: parent.width - opacityPresetRow.width - Style.spacing.sm
          height: opacitySlider.implicitHeight

          PanelSlider {
            id: opacitySlider
            anchors.fill: parent
            minimum: 20
            maximum: 100
            step: 5
            integer: true
            value: root.overlayOpacityPercent
            onMoved: function(v) {
              var snapped = root.snapPercent(v, 90)
              if (root.overlayOpacityPercent !== snapped) {
                root.overlayOpacityPercent = snapped
                sliderSaveTimer.restart()
              }
              opacitySlider.liveValue = snapped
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
          id: opacityPresetRow
          spacing: Style.space(4)
          Repeater {
            model: [50, 75, 90, 100]
            delegate: Button {
              focusable: true
              width: Style.space(46)
              horizontalPadding: 0
              text: modelData + "%"
              fontSize: Style.font.body
              selected: root.overlayOpacityPercent === modelData
              onClicked: {
                if (root.overlayOpacityPercent !== modelData) {
                  root.overlayOpacityPercent = modelData
                  root.saveToConfig()
                }
              }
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

    // 5. Terminal Scroll Speed Setting
    Column {
      width: parent.width
      spacing: Style.space(5)

      Column {
        width: parent.width
        spacing: Style.space(1)
        Text {
          text: root.tr("scroll_speed", { val: root.scrollSpeed }) + " · " + root.scrollSpeedLabel(root.scrollSpeed)
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: Commons.Color.foreground
        }
        Text {
          text: root.tr("scroll_speed_desc")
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
          width: parent.width - scrollSpeedPresetRow.width - Style.spacing.sm
          height: scrollSpeedSlider.implicitHeight

          PanelSlider {
            id: scrollSpeedSlider
            anchors.fill: parent
            minimum: 1
            maximum: 5
            step: 1
            integer: true
            value: root.scrollSpeed
            onMoved: function(v) {
              var s = Math.round(Math.max(1, Math.min(5, v)))
              if (root.scrollSpeed !== s) {
                root.scrollSpeed = s
                sliderSaveTimer.restart()
              }
              scrollSpeedSlider.liveValue = s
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
          id: scrollSpeedPresetRow
          spacing: Style.space(4)
          Repeater {
            model: [
              { key: "speed_min", val: 1 },
              { key: "speed_normal", val: 3 },
              { key: "speed_max", val: 5 }
            ]
            delegate: Button {
              focusable: true
              width: Style.space(62)
              horizontalPadding: 0
              text: root.tr(modelData.key)
              fontSize: Style.font.body
              selected: root.scrollSpeed === modelData.val
              onClicked: {
                if (root.scrollSpeed !== modelData.val) {
                  root.scrollSpeed = modelData.val
                  root.saveToConfig()
                }
              }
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

    // 6. Tab Bar Position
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

    Rectangle {
      width: parent.width
      height: 1
      color: Util.alpha(Commons.Color.foreground, 0.08)
    }

    // 7. Panel Alignment (horizontal placement, matters below 100% width)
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

    // 8. Global Shortcut Keybinding (Not applied by default, offers suggested & custom recording)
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

    // 9. Trackpad Gestures (Not applied by default, offers suggested & custom)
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
              root.applyGesturesDirectly(true, 3)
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
          onClicked: root.applyGesturesDirectly(false, 3)
        }
      }
    }

    Rectangle {
      width: parent.width
      height: 1
      color: Util.alpha(Commons.Color.foreground, 0.08)
    }

    // 10. Focus Behavior
    Item {
      width: parent.width
      height: Math.max(autoHideCol.implicitHeight, autoHideToggle.implicitHeight)

      Column {
        id: autoHideCol
        anchors.left: parent.left
        anchors.right: autoHideToggle.left
        anchors.rightMargin: Style.spacing.sm
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(1)

        Text {
          text: root.tr("autohide_title")
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
          color: Commons.Color.foreground
        }
        Text {
          text: root.tr("autohide_desc")
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          color: root.secondaryText
          width: parent.width
          wrapMode: Text.WordWrap
        }
      }

      ToggleSwitch {
        id: autoHideToggle
        checked: root.autoHideOnFocusLoss
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        onToggled: {
          root.autoHideOnFocusLoss = !root.autoHideOnFocusLoss
          root.saveToConfig()
        }
      }
    }

    Rectangle {
      width: parent.width
      height: 1
      color: Util.alpha(Commons.Color.foreground, 0.08)
    }

    // 11. Panel Resizing (fixed shortcuts + drag hints; intentionally not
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
              root.applyGesturesDirectly(true, root.candidateGestureFingers, true)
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
        root.applyGesturesDirectly(true, 3, true)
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
