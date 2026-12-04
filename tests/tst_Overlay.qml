import QtQuick
import Quickshell
import QtTest

import ".."

Item {
    id: root
    width: 800
    height: 600

    Component {
        id: overlayComponent
        OverlayTestable {}
    }

    TestCase {
        name: "OverlayTests"
        when: windowShown

        function test_componentExists() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
        }

        function test_defaultStateWithoutShell() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            compare(ov.opened, false)
            compare(ov.currentTabIndex, 0)
            compare(ov.effectiveAlignment, "center")
            compare(ov.barPosition, "top")
            compare(ov.bottomBarOffset, 0)
            compare(ov.leftBarOffset, 0)
            compare(ov.rightBarOffset, 0)
            compare(ov.topBarOffset, ov.liveBarSize)
        }

        function test_alignXCenter() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            compare(ov.alignX(100, 40, false), 30)
            compare(ov.alignX(101, 40, false), 31)
        }

        function test_alignXCenterClampsNegative() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            compare(ov.alignX(100, 140, false), 0)
            compare(ov.alignX(100, 140, true), -20)
        }

        function test_clampPct() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            compare(ov.clampPct(150), 100)
            compare(ov.clampPct(5), 20)
            compare(ov.clampPct(62.5), 62.5)
        }

        function test_updateTabTitleById() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            ov.tabs = [{ tabId: 1, cwd: "", lastCommand: "", title: "" }]
            ov.updateTabTitleById(1, "docs")
            compare(ov.tabs[0].cwd, "docs")
            compare(ov.tabs[0].title, "1: docs")
        }

        function test_updateTabTitleByIdStripsPrefixes() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            ov.tabs = [{ tabId: 1, cwd: "", lastCommand: "", title: "" }]
            ov.updateTabTitleById(1, "vim: NOTES")
            compare(ov.tabs[0].cwd, "NOTES")
            ov.updateTabTitleById(1, Quickshell.env("HOME") || "~")
            compare(ov.tabs[0].cwd, "~")
        }

        function test_updateTabTitleByIdUnknownTabIgnored() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            ov.tabs = [{ tabId: 1, cwd: "docs", lastCommand: "", title: "1: docs" }]
            ov.updateTabTitleById(99, "other")
            compare(ov.tabs[0].cwd, "docs")
            compare(ov.tabs[0].title, "1: docs")
        }

        function test_updateLastCommandById() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            ov.tabs = [{ tabId: 1, cwd: "docs", lastCommand: "", title: "1: docs" }]
            ov.updateLastCommandById(1, "htop")
            compare(ov.tabs[0].lastCommand, "htop")
            compare(ov.tabs[0].title, "1: docs htop")
        }

        function test_refreshTabTitles() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            ov.tabs = [
                { tabId: 1, cwd: "one", lastCommand: "", title: "stale" },
                { tabId: 2, cwd: "two", lastCommand: "vim", title: "stale" }
            ]
            ov.refreshTabTitles()
            compare(ov.tabs[0].title, "1: one")
            compare(ov.tabs[1].title, "2: two vim")
        }

        function test_nextAndPreviousTabWrap() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            ov.tabs = [
                { tabId: 1, cwd: "", lastCommand: "", title: "", termItem: null },
                { tabId: 2, cwd: "", lastCommand: "", title: "", termItem: null }
            ]
            ov.currentTabIndex = 0
            ov.nextTab()
            tryCompare(ov, "currentTabIndex", 1)
            ov.previousTab()
            tryCompare(ov, "currentTabIndex", 0)
            ov.previousTab()
            tryCompare(ov, "currentTabIndex", 1)
        }

        function test_selectTabByNumber() {
            let ov = createTemporaryObject(overlayComponent, root)
            verify(!!ov, "Component exists")
            ov.tabs = [
                { tabId: 1, cwd: "", lastCommand: "", title: "", termItem: null },
                { tabId: 2, cwd: "", lastCommand: "", title: "", termItem: null }
            ]
            ov.currentTabIndex = 0
            ov.selectTabByNumber(2)
            tryCompare(ov, "currentTabIndex", 1)
            ov.selectTabByNumber(9)
            compare(ov.currentTabIndex, 1)
        }

        function test_followThemeReachesOpenTabs() {
            // Code-review regression: createObject propertyArguments copy
            // values, they never bind. Each tab must re-bind followTheme to
            // the config manager right after creation, or toggling "Follow
            // System Theme" would never reach already-open tabs (their color
            // scheme and margin strips would keep the creation-time value).
            let ov = createTemporaryObject(overlayComponent, root)
            ov.createTab()
            let term = ov.tabs.length > 0 ? ov.tabs[0].termItem : null
            verify(!!term, "createTab must build a terminal under the shims")
            let cfg = findChild(ov, "ovConfig")
            verify(!!cfg, "Overlay exposes its ConfigManager as ovConfig")
            compare(term.followTheme, cfg.followTheme)
            cfg.followTheme = false
            tryCompare(term, "followTheme", false)
            cfg.followTheme = true
            tryCompare(term, "followTheme", true)
        }
    }
}
