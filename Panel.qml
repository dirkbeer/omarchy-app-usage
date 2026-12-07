import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Bar button + keyboard-driven popup panel for io.github.dirkbeer.app-usage.
// Shows unused installed desktop apps sorted oldest-first with inline
// two-step removal via omarchy-remove-launcher-entry.
Panel {
  id: root
  moduleName: "io.github.dirkbeer.app-usage"
  ipcTarget: "io.github.dirkbeer.app-usage"

  // Preview override for `omarchy agent look plugin --set previewUnusedCount=4`.
  property int previewUnusedCount: -1

  readonly property int unusedDays: Math.max(1, Math.min(365, Math.floor(Number(setting("unusedDays", 30)) || 30)))
  readonly property bool notifyWeekly: setting("notifyWeekly", true) !== false
  readonly property bool showUnusedBadge: setting("showUnusedBadge", true) !== false
  readonly property bool userOnly: setting("userOnly", false) === true
  readonly property string sortBy: String(setting("sortBy", "lastUsed")) === "name" ? "name" : "lastUsed"
  readonly property string sortDir: String(setting("sortDir", "asc")) === "desc" ? "desc" : "asc"

  readonly property var usageService: bar && bar.shell && typeof bar.shell.serviceFor === "function"
    ? bar.shell.serviceFor("io.github.dirkbeer.app-usage")
    : null

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.45)
  readonly property color urgentColor: bar ? bar.urgent : Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)

  property string activeFilter: "unused"
  property string searchQuery: ""
  property int selectedIndex: 0
  property bool cursorActive: false
  property string armedRemoveId: ""
  property double nowMs: Date.now()

  readonly property int serviceRevision: usageService ? usageService.revision : 0

  readonly property var viewModel: {
    var _rev = serviceRevision
    var _now = nowMs
    if (!usageService) {
      var mockCount = previewUnusedCount >= 0 ? previewUnusedCount : 0
      return {
        rows: [],
        counts: { unused: mockCount, never: mockCount, all: mockCount, ignored: 0 },
        daysTracking: 0
      }
    }
    return usageService.buildViewModel(activeFilter, searchQuery, unusedDays, _now, userOnly, sortBy, sortDir)
  }

  readonly property var rows: viewModel.rows || []
  readonly property var counts: viewModel.counts || { unused: 0, never: 0, all: 0, ignored: 0 }
  readonly property int effectiveUnusedCount: previewUnusedCount >= 0 ? previewUnusedCount : (counts.unused || 0)

  readonly property string trackingSinceText: {
    var started = usageService && usageService.usageState ? usageService.usageState.startedAt : nowMs
    if (!started) started = nowMs
    return new Date(started).toLocaleString(formatLocale, strings.t("dateFormat"))
  }

  readonly property var filterOptions: {
    var opts = [
      { value: "unused", label: strings.t("tab.unused").arg(Commons.I18n.formatNumber(counts.unused || 0)) },
      { value: "never", label: strings.t("tab.never").arg(Commons.I18n.formatNumber(counts.never || 0)) },
      { value: "all", label: strings.t("tab.all").arg(Commons.I18n.formatNumber(counts.all || 0)) }
    ]
    if ((counts.ignored || 0) > 0 || activeFilter === "ignored") {
      opts.push({ value: "ignored", label: strings.t("tab.ignored").arg(Commons.I18n.formatNumber(counts.ignored || 0)) })
    }
    return opts
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function syncSettingsToService() {
    if (usageService && typeof usageService.applySettings === "function")
      usageService.applySettings(unusedDays, notifyWeekly, userOnly)
  }

  function persistSetting(patch) {
    var entry = { id: root.moduleName }
    for (var key in root.settings) if (key !== "id") entry[key] = root.settings[key]
    for (var p in patch) entry[p] = patch[p]
    root.settings = entry
    root.armedRemoveId = ""
    root.selectedIndex = 0
    if (listFlick) listFlick.contentY = 0
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function toggleUserOnly() {
    persistSetting({ userOnly: !root.userOnly })
  }

  function toggleSortBy() {
    persistSetting({ sortBy: root.sortBy === "name" ? "lastUsed" : "name" })
  }

  function toggleSortDir() {
    persistSetting({ sortDir: root.sortDir === "desc" ? "asc" : "desc" })
  }

  onUsageServiceChanged: syncSettingsToService()
  onUnusedDaysChanged: syncSettingsToService()
  onNotifyWeeklyChanged: syncSettingsToService()
  onUserOnlyChanged: syncSettingsToService()

  onOpenedChanged: {
    if (opened) {
      nowMs = Date.now()
      armedRemoveId = ""
      searchQuery = ""
      selectedIndex = 0
      cursorActive = false
      if (usageService) {
        syncSettingsToService()
        var initial = usageService.buildViewModel("unused", "", unusedDays, nowMs, userOnly, sortBy, sortDir)
        if ((initial.counts.unused || 0) > 0) activeFilter = "unused"
        else if ((initial.counts.never || 0) > 0) activeFilter = "never"
        else activeFilter = "all"
      }
      if (searchInput) searchInput.text = ""
    } else {
      armedRemoveId = ""
    }
  }

  onRowsChanged: {
    if (rows.length === 0) selectedIndex = 0
    else if (selectedIndex >= rows.length) selectedIndex = rows.length - 1
  }

  function rowSubtext(row) {
    if (!row) return ""
    var parts = []
    if (row.neverUsed) {
      parts.push(strings.t("status.neverUsed"))
      if (row.installedAt > 0) {
        var instDate = new Date(row.installedAt).toLocaleString(formatLocale, strings.t("dateFormat"))
        parts.push(strings.t("status.installedOn").arg(instDate))
      }
    } else if (row.daysSinceUsed === 0) {
      parts.push(strings.t("status.usedToday"))
    } else if (row.daysSinceUsed === 1) {
      parts.push(strings.t("status.usedYesterday"))
    } else {
      parts.push(strings.tn("status.usedDaysAgo", row.daysSinceUsed).arg(Commons.I18n.formatNumber(row.daysSinceUsed)))
    }
    if (row.launches > 0) {
      parts.push(strings.t("status.launches").arg(Commons.I18n.formatNumber(row.launches)))
    }
    var sz = Model.formatSize(row.sizeBytes, Commons.I18n.formatNumber)
    if (sz) parts.push(sz)
    return parts.join(" · ")
  }

  function emptyMessage() {
    if (searchQuery.trim().length > 0) return strings.t("empty.search").arg(Model.cleanDisplayText(searchQuery, 40))
    if (activeFilter === "unused") return strings.t("empty.unused").arg(Commons.I18n.formatNumber(unusedDays))
    if (activeFilter === "never") return strings.t("empty.never")
    if (activeFilter === "ignored") return strings.t("empty.ignored")
    return strings.t("empty.all")
  }

  function moveCursor(dy) {
    if (rows.length === 0) return
    cursorActive = true
    armedRemoveId = ""
    selectedIndex = Math.max(0, Math.min(rows.length - 1, selectedIndex + dy))
    ensureSelectedVisible()
  }

  function ensureSelectedVisible() {
    if (!listFlick || rows.length === 0) return
    var rowStep = Style.space(52) + Style.space(4)
    var topY = selectedIndex * rowStep
    var botY = topY + rowStep
    if (topY < listFlick.contentY) listFlick.contentY = topY
    else if (botY > listFlick.contentY + listFlick.height) listFlick.contentY = Math.max(0, botY - listFlick.height)
  }

  function activateSelected() {
    if (rows.length === 0 || selectedIndex < 0 || selectedIndex >= rows.length) return
    var row = rows[selectedIndex]
    if (armedRemoveId === row.id) {
      confirmRemove(row)
      return
    }
    if (usageService) usageService.launchApp(row.id)
    root.close()
  }

  function armRemoveSelected() {
    if (rows.length === 0 || selectedIndex < 0 || selectedIndex >= rows.length) return
    var row = rows[selectedIndex]
    armedRemoveId = (armedRemoveId === row.id) ? "" : row.id
  }

  function confirmRemove(row) {
    if (!row || !Model.isSafeDesktopId(row.id) || removeProcess.running) return
    armedRemoveId = ""
    removeProcess.command = ["omarchy-remove-launcher-entry", row.id, Model.cleanDisplayText(row.name, 120)]
    removeProcess.running = true
  }

  Process {
    id: removeProcess
    running: false
    stdout: SplitParser {
      onRead: function(line) {
        if (String(line || "").trim() === "terminal") root.close()
      }
    }
    onExited: {
      if (root.usageService) {
        root.usageService.syncInstalled()
        root.usageService.refreshMeta()
      }
    }
  }

  Timer {
    interval: 60000
    running: root.opened
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  PointerMoveGate {
    id: pointerGate
  }

  BarIconButton {
    id: button
    bar: root.bar
    text: "󰣆"
    labelText: root.showUnusedBadge && root.effectiveUnusedCount > 0
      ? Commons.I18n.formatNumber(root.effectiveUnusedCount)
      : ""
    tooltipText: root.effectiveUnusedCount > 0
      ? Model.sanitizePlainText(strings.tn("tooltip.unused", root.effectiveUnusedCount).arg(Commons.I18n.formatNumber(root.effectiveUnusedCount)))
      : Model.sanitizePlainText(strings.t("tooltip.idle"))
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        if (root.usageService) root.usageService.refreshMeta()
      } else {
        root.toggle()
      }
    }
  }

  readonly property real rowHeight: Style.space(52)
  readonly property real rowGap: Style.space(4)
  readonly property real computedListHeight: rows.length > 0
    ? Math.min(Style.space(310), rows.length * rowHeight + Math.max(0, rows.length - 1) * rowGap)
    : Style.space(76)

  KeyboardPanel {
    id: panel
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.opened
    popoutSwitching: root.popoutSwitching
    popoutSwitchClosing: root.popoutSwitchClosing
    contentWidth: Style.space(400)
    contentHeight: panelColumn.implicitHeight
    focusTarget: keyCatcher

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: searchInput.activeFocus
      onMoveRequested: function(dx, dy) {
        if (dy !== 0) root.moveCursor(dy)
      }
      onActivateRequested: root.activateSelected()
      onDeleteRequested: root.armRemoveSelected()
      onCloseRequested: {
        if (root.armedRemoveId !== "") root.armedRemoveId = ""
        else root.close()
      }
      onTextKey: function(text) {
        if (text === "/") {
          searchInput.forceActiveFocus()
        } else if (text === "r") {
          if (root.usageService) root.usageService.refreshMeta()
        } else if (text === "u") {
          root.toggleUserOnly()
        } else if (text === "s") {
          root.toggleSortBy()
        } else if (text === "o") {
          root.toggleSortDir()
        }
      }

      Column {
        id: panelColumn
        width: parent.width
        spacing: Style.space(10)

        PanelHero {
          width: parent.width
          foreground: root.foreground
          fontFamily: root.fontFamily
          title: strings.t("title")
          meta: strings.t("hero.meta")
            .arg(root.trackingSinceText)
            .arg(Commons.I18n.formatNumber(root.unusedDays))
          detail: root.effectiveUnusedCount > 0
            ? strings.tn("hero.unusedPill", root.effectiveUnusedCount).arg(Commons.I18n.formatNumber(root.effectiveUnusedCount))
            : strings.t("hero.allActive")
          iconComponent: Component {
            Text {
              textFormat: Text.PlainText
              text: "󰣆"
              color: root.effectiveUnusedCount > 0 ? root.urgentColor : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
          }
          trailingControl: Component {
            PanelActionButton {
              iconText: "󰑐"
              tooltipText: Model.sanitizePlainText(strings.t("action.refresh"))
              foreground: root.foreground
              fontFamily: root.fontFamily
              bordered: true
              onClicked: if (root.usageService) root.usageService.refreshMeta()
            }
          }
        }

        ButtonGroup {
          id: filterTabs
          options: root.filterOptions
          value: root.activeFilter
          foreground: root.foreground
          accent: Commons.Color.accent
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          focusable: false
          onChanged: function(val) {
            root.activeFilter = val
            root.armedRemoveId = ""
            root.selectedIndex = 0
            listFlick.contentY = 0
          }
        }

        Item {
          width: parent.width
          height: Style.space(28)

          Button {
            id: scopeToggle
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            height: Style.space(28)
            text: root.userOnly ? strings.t("scope.userOnly") : strings.t("scope.all")
            tooltipText: Model.sanitizePlainText(root.userOnly ? strings.t("scope.tooltipUserOnly") : strings.t("scope.tooltipAll"))
            selected: root.userOnly
            bordered: true
            foreground: root.foreground
            accent: Commons.Color.accent
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            onClicked: root.toggleUserOnly()
          }

          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            Button {
              id: sortFieldBtn
              height: Style.space(28)
              text: root.sortBy === "name" ? strings.t("sort.name") : strings.t("sort.lastUsed")
              tooltipText: Model.sanitizePlainText(root.sortBy === "name" ? strings.t("sort.tooltipToLastUsed") : strings.t("sort.tooltipToName"))
              bordered: true
              foreground: root.foreground
              accent: Commons.Color.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.toggleSortBy()
            }

            Button {
              id: sortDirBtn
              height: Style.space(28)
              text: root.sortDir === "desc" ? "↓" : "↑"
              tooltipText: Model.sanitizePlainText(root.sortDir === "desc" ? strings.t("sort.tooltipDesc") : strings.t("sort.tooltipAsc"))
              bordered: true
              foreground: root.foreground
              accent: Commons.Color.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.toggleSortDir()
            }
          }
        }

        BorderSurface {
          width: parent.width
          height: Style.space(32)
          radius: Style.cornerRadius
          color: "transparent"
          borderSpec: searchInput.activeFocus
            ? Border.controlSpec("focus", root.foreground, Commons.Color.accent)
            : Border.controlSpec("normal", root.foreground, Commons.Color.accent)

          Item {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(6)

            Text {
              visible: searchInput.text.length === 0
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t("search.placeholder")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }

            FilterInput {
              id: searchInput
              anchors.left: parent.left
              anchors.right: clearBtn.visible ? clearBtn.left : parent.right
              anchors.rightMargin: Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              focus: false
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              onTextChanged: {
                root.searchQuery = text
                root.selectedIndex = 0
                listFlick.contentY = 0
              }
              Keys.onEscapePressed: {
                if (text.length > 0) text = ""
                keyCatcher.forceActiveFocus()
              }
              Keys.onReturnPressed: keyCatcher.forceActiveFocus()
              Keys.onDownPressed: {
                keyCatcher.forceActiveFocus()
                root.moveCursor(0)
              }
            }

            PanelActionButton {
              id: clearBtn
              visible: searchInput.text.length > 0
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              iconText: "󰅖"
              tooltipText: Model.sanitizePlainText(strings.t("search.clear"))
              foreground: root.dim
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              size: Style.space(22)
              onClicked: {
                searchInput.text = ""
                keyCatcher.forceActiveFocus()
              }
            }
          }
        }

        Item {
          width: parent.width
          height: root.computedListHeight
          clip: true

          Text {
            visible: root.rows.length === 0
            anchors.centerIn: parent
            width: parent.width - Style.space(16)
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: root.emptyMessage()
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }

          Flickable {
            id: listFlick
            visible: root.rows.length > 0
            anchors.fill: parent
            contentWidth: width
            contentHeight: rowsColumn.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            WheelScroll {
              flickable: listFlick
              stepHeight: root.rowHeight + root.rowGap
              gate: pointerGate
            }

            Column {
              id: rowsColumn
              width: listFlick.width
              spacing: root.rowGap

              Repeater {
                model: root.rows

                delegate: CursorSurface {
                  id: rowCard
                  required property var modelData
                  required property int index

                  readonly property bool isArmed: root.armedRemoveId === modelData.id

                  width: rowsColumn.width
                  height: root.rowHeight
                  hasCursor: root.cursorActive && root.selectedIndex === index
                  foreground: root.foreground
                  accent: Commons.Color.accent

                  MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onPositionChanged: function(mouse) {
                      if (pointerGate.accept(mouse.x, mouse.y)) {
                        root.cursorActive = true
                        root.selectedIndex = rowCard.index
                      }
                    }
                    onClicked: {
                      root.selectedIndex = rowCard.index
                      if (!rowCard.isArmed) {
                        if (root.usageService) root.usageService.launchApp(rowCard.modelData.id)
                        root.close()
                      }
                    }
                  }

                  Row {
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(8)
                    anchors.rightMargin: Style.space(8)
                    spacing: Style.space(10)

                    Item {
                      width: Style.space(28)
                      height: Style.space(28)
                      anchors.verticalCenter: parent.verticalCenter

                      Image {
                        id: appIcon
                        anchors.fill: parent
                        source: root.usageService ? root.usageService.resolveIcon(rowCard.modelData.icon) : ""
                        sourceSize: Qt.size(56, 56)
                        fillMode: Image.PreserveAspectFit
                        smooth: true
                        visible: status === Image.Ready
                      }

                      Text {
                        visible: appIcon.status !== Image.Ready
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: "󰣆"
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.title
                      }
                    }

                    Column {
                      anchors.verticalCenter: parent.verticalCenter
                      width: parent.width - Style.space(28) - actionRow.width - Style.space(20)
                      spacing: Style.space(2)

                      Text {
                        width: parent.width
                        textFormat: Text.PlainText
                        text: rowCard.modelData.name
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        font.bold: true
                        elide: Text.ElideRight
                      }

                      Text {
                        width: parent.width
                        textFormat: Text.PlainText
                        text: root.rowSubtext(rowCard.modelData)
                        color: rowCard.modelData.isUnused ? root.urgentColor : root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                      }
                    }

                    Row {
                      id: actionRow
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(4)

                      Button {
                        visible: rowCard.isArmed
                        text: strings.t("action.confirmRemove")
                        bordered: true
                        foreground: root.urgentColor
                        accent: root.urgentColor
                        fontFamily: root.fontFamily
                        fontSize: Style.font.caption
                        onClicked: root.confirmRemove(rowCard.modelData)
                      }

                      Button {
                        visible: rowCard.isArmed
                        text: strings.t("action.cancel")
                        bordered: true
                        foreground: root.foreground
                        accent: Commons.Color.accent
                        fontFamily: root.fontFamily
                        fontSize: Style.font.caption
                        onClicked: root.armedRemoveId = ""
                      }

                      PanelActionButton {
                        visible: !rowCard.isArmed
                        iconText: rowCard.modelData.ignored ? "󰑐" : "󰄬"
                        tooltipText: Model.sanitizePlainText(
                          (rowCard.modelData.ignored ? strings.t("action.restore") : strings.t("action.keep"))
                            .arg(rowCard.modelData.name)
                        )
                        foreground: root.dim
                        hoverColor: root.foreground
                        fontFamily: root.fontFamily
                        onClicked: if (root.usageService) root.usageService.toggleIgnore(rowCard.modelData.id)
                      }

                      PanelActionButton {
                        visible: !rowCard.isArmed
                        iconText: "󰆴"
                        tooltipText: Model.sanitizePlainText(strings.t("action.remove").arg(rowCard.modelData.name))
                        foreground: root.dim
                        hoverColor: root.urgentColor
                        fontFamily: root.fontFamily
                        onClicked: {
                          root.selectedIndex = rowCard.index
                          root.armedRemoveId = rowCard.modelData.id
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }

        PanelSeparator {
          width: parent.width
          foreground: root.foreground
        }

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: strings.t("footer.hint")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          horizontalAlignment: Text.AlignHCenter
          elide: Text.ElideRight
        }
      }
    }
  }
}
