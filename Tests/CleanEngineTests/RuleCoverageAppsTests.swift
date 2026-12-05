import Foundation
import Testing
@testable import CleanEngine

/// Coverage for the rules that answer “a common app may be installed, wherever it keeps its files”:
/// browsers beyond Safari and Chrome, office, chat and design apps, and developer tools. The rules
/// cannot come from what this machine happens to have installed, so each case here is written from
/// what the app itself documents and is then proven on a synthetic home folder.
///
/// Three things matter and each has its own test: the cache the rule promises is found; the same
/// app's cookies, storage, settings and messages are never offered — not by this rule and not by any
/// other built-in rule; and the rule steps aside while the app is running.
@Suite struct RuleCoverageAppsTests {
    /// One rule, the identifiers its guard must carry, what it may clean and what it must never reach.
    struct AppRule: Sendable, CustomTestStringConvertible {
        let id: String
        /// Bundle identifiers the rule must pause for.
        let bundleIDs: [String]
        /// Executable names the rule pauses for instead, used only where no public bundle identifier
        /// exists (Floorp): the rule still has to stand aside while its app runs.
        let processNames: [String]
        /// Files through which the app writes into the rule's paths.
        let caches: [String]
        /// Files of the same app that hold the person's own data: cookies, storage, settings, messages.
        let userData: [String]

        var testDescription: String { id }

        init(id: String, bundleIDs: [String] = [], processNames: [String] = [], caches: [String],
             userData: [String]) {
            self.id = id
            self.bundleIDs = bundleIDs
            self.processNames = processNames
            self.caches = caches
            self.userData = userData
        }
    }

    static let newRules: [AppRule] = [
        AppRule(id: "browser.firefox",
                bundleIDs: ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"],
                caches: ["Library/Caches/Firefox/Profiles/q7w8e9.default-release/cache2/entries/8E7D6C"],
                userData: ["Library/Application Support/Firefox/Profiles/q7w8e9.default-release/cookies.sqlite",
                           "Library/Application Support/Firefox/Profiles/q7w8e9.default-release/prefs.js",
                           "Library/Application Support/Firefox/Profiles/q7w8e9.default-release/key4.db"]),
        AppRule(id: "browser.firefox-developer-edition", bundleIDs: ["org.mozilla.firefoxdeveloperedition"],
                caches: ["Library/Caches/Firefox/Profiles/a1b2c3.dev-edition-default/cache2/entries/0F2A1C"],
                userData: ["Library/Application Support/Firefox/Profiles/a1b2c3.dev-edition-default/cookies.sqlite",
                           "Library/Application Support/Firefox/Profiles/a1b2c3.dev-edition-default/prefs.js",
                           "Library/Application Support/Firefox/Profiles/a1b2c3.dev-edition-default/key4.db"]),
        AppRule(id: "browser.firefox-nightly", bundleIDs: ["org.mozilla.nightly"],
                caches: ["Library/Caches/Firefox/Profiles/d4e5f6.default-nightly/cache2/entries/1A2B3C"],
                userData: ["Library/Application Support/Firefox/Profiles/d4e5f6.default-nightly/cookies.sqlite",
                           "Library/Application Support/Firefox/Profiles/d4e5f6.default-nightly/sessionstore-backups/recovery.jsonlz4"]),
        AppRule(id: "browser.vivaldi", bundleIDs: ["com.vivaldi.Vivaldi"],
                caches: ["Library/Application Support/Vivaldi/Default/Code Cache/js/index",
                         "Library/Application Support/Vivaldi/Default/GPUCache/data_0",
                         "Library/Application Support/Vivaldi/Crashpad/completed/report.dmp",
                         "Library/Caches/Vivaldi/Cache/Cache_Data/data_0"],
                userData: ["Library/Application Support/Vivaldi/Default/Cookies",
                           "Library/Application Support/Vivaldi/Default/Local Storage/leveldb/000005.log",
                           "Library/Application Support/Vivaldi/Default/IndexedDB/https_example.com_0/LOG",
                           "Library/Application Support/Vivaldi/Default/Preferences"]),
        AppRule(id: "browser.opera", bundleIDs: ["com.operasoftware.Opera"],
                caches: ["Library/Application Support/com.operasoftware.Opera/Default/Code Cache/js/index",
                         "Library/Application Support/com.operasoftware.Opera/Default/GPUCache/data_0",
                         "Library/Application Support/com.operasoftware.Opera/Crashpad/completed/report.dmp",
                         "Library/Caches/com.operasoftware.Opera/Cache/Cache_Data/data_1"],
                userData: ["Library/Application Support/com.operasoftware.Opera/Default/Cookies",
                           "Library/Application Support/com.operasoftware.Opera/Default/Local Storage/leveldb/000003.log",
                           "Library/Application Support/com.operasoftware.Opera/Default/IndexedDB/https_example.com_0/LOG",
                           "Library/Application Support/com.operasoftware.Opera/Default/Preferences"]),
        AppRule(id: "browser.opera-gx", bundleIDs: ["com.operasoftware.OperaGX"],
                caches: ["Library/Application Support/com.operasoftware.OperaGX/Default/Code Cache/js/index",
                         "Library/Application Support/com.operasoftware.OperaGX/Default/GPUCache/data_0",
                         "Library/Application Support/com.operasoftware.OperaGX/Crashpad/completed/report.dmp",
                         "Library/Caches/com.operasoftware.OperaGX/Cache/Cache_Data/data_2"],
                userData: ["Library/Application Support/com.operasoftware.OperaGX/Default/Cookies",
                           "Library/Application Support/com.operasoftware.OperaGX/Default/Local Storage/leveldb/000007.log",
                           "Library/Application Support/com.operasoftware.OperaGX/Default/Preferences"]),
        AppRule(id: "browser.chromium", bundleIDs: ["org.chromium.Chromium"],
                caches: ["Library/Application Support/Chromium/Default/Code Cache/js/index",
                         "Library/Application Support/Chromium/Default/GPUCache/data_0",
                         "Library/Application Support/Chromium/Crashpad/completed/report.dmp",
                         "Library/Caches/Chromium/Cache/Cache_Data/data_3"],
                userData: ["Library/Application Support/Chromium/Default/Cookies",
                           "Library/Application Support/Chromium/Default/Local Storage/leveldb/000009.log",
                           "Library/Application Support/Chromium/Default/IndexedDB/https_example.com_0/LOG",
                           "Library/Application Support/Chromium/Default/Preferences"]),
        AppRule(id: "browser.orion", bundleIDs: ["com.kagi.kagimacOS", "com.kagi.kagimacOS.RC"],
                caches: ["Library/Caches/com.kagi.kagimacOS/Cache/Cache_Data/data_4",
                         "Library/Caches/com.kagi.kagimacOS.RC/Cache/Cache_Data/data_5"],
                userData: ["Library/Application Support/Orion/profiles/Default.plist",
                           "Library/WebKit/com.kagi.kagimacOS/WebsiteData/LocalStorage/https_example.com_0",
                           "Library/WebKit/com.kagi.kagimacOS/WebsiteData/IndexedDB/https_example.com_0/index.sqlite3"]),
        AppRule(id: "browser.librewolf", bundleIDs: ["io.gitlab.librewolf-community.librewolf"],
                caches: ["Library/Caches/LibreWolf/Profiles/g7h8i9.default/cache2/entries/2B3C4D"],
                userData: ["Library/Application Support/LibreWolf/Profiles/g7h8i9.default/cookies.sqlite",
                           "Library/Application Support/LibreWolf/Profiles/g7h8i9.default/prefs.js",
                           "Library/Application Support/LibreWolf/Profiles/g7h8i9.default/key4.db"]),
        AppRule(id: "browser.waterfox", bundleIDs: ["net.waterfox.waterfox"],
                caches: ["Library/Caches/Waterfox/Profiles/j1k2l3.default/cache2/entries/3C4D5E"],
                userData: ["Library/Application Support/Waterfox/Profiles/j1k2l3.default/cookies.sqlite",
                           "Library/Application Support/Waterfox/Profiles/j1k2l3.default/prefs.js"]),
        AppRule(id: "browser.floorp", processNames: ["floorp"],
                caches: ["Library/Caches/Floorp/Profiles/m4n5o6.default/cache2/entries/4D5E6F"],
                userData: ["Library/Application Support/Floorp/Profiles/m4n5o6.default/cookies.sqlite",
                           "Library/Application Support/Floorp/Profiles/m4n5o6.default/prefs.js"]),
        AppRule(id: "browser.tor", bundleIDs: ["org.torproject.torbrowser"],
                caches: ["Library/Application Support/TorBrowser-Data/Browser/profile.default/cache2/entries/5E6F70"],
                userData: ["Library/Application Support/TorBrowser-Data/Browser/profile.default/cookies.sqlite",
                           "Library/Application Support/TorBrowser-Data/Browser/profile.default/prefs.js",
                           "Library/Application Support/TorBrowser-Data/Browser/profile.default/key4.db",
                           "Library/Application Support/TorBrowser-Data/Tor/pt_state/state"]),
        AppRule(id: "browser.duckduckgo", bundleIDs: ["com.duckduckgo.macos.browser"],
                caches: ["Library/Caches/com.duckduckgo.macos.browser/Cache/Cache_Data/data_6",
                         "Library/Containers/com.duckduckgo.macos.browser/Data/Library/Caches/com.duckduckgo.macos.browser/data_7"],
                userData: ["Library/Application Support/com.duckduckgo.macos.browser/Profile/Cookies",
                           "Library/Containers/com.duckduckgo.macos.browser/Data/Library/WebKit/WebsiteData/LocalStorage/https_example.com_0",
                           "Library/Containers/com.duckduckgo.macos.browser/Data/Library/Preferences/com.duckduckgo.macos.browser.plist"]),
        AppRule(id: "browser.yandex", bundleIDs: ["ru.yandex.desktop.yandex-browser"],
                caches: ["Library/Application Support/Yandex/YandexBrowser/Default/Code Cache/js/index",
                         "Library/Application Support/Yandex/YandexBrowser/Default/GPUCache/data_0",
                         "Library/Caches/Yandex/Cache/Cache_Data/data_8"],
                userData: ["Library/Application Support/Yandex/YandexBrowser/Default/Cookies",
                           "Library/Application Support/Yandex/YandexBrowser/Default/Local Storage/leveldb/000011.log",
                           "Library/Application Support/Yandex/YandexBrowser/Default/Preferences"]),
        AppRule(id: "office.excel-caches", bundleIDs: ["com.microsoft.Excel"],
                caches: ["Library/Containers/com.microsoft.Excel/Data/Library/Caches/com.microsoft.Excel/cache.db",
                         "Library/Containers/com.microsoft.Excel/Data/tmp/scratch.bin",
                         "Library/Containers/com.microsoft.Excel/Data/Library/Logs/Diagnostics/log.txt",
                         "Library/Caches/com.microsoft.Excel/com.microsoft.Excel/cache.db"],
                userData: ["Library/Containers/com.microsoft.Excel/Data/Documents/Workbook.xlsx",
                           "Library/Containers/com.microsoft.Excel/Data/Library/Application Support/com.microsoft.Excel/UserProfile/ProfileData/profile.plist",
                           "Library/Containers/com.microsoft.Excel/Data/Library/Preferences/com.microsoft.Excel.plist",
                           "Library/Group Containers/UBF8T346G9.Office/UserContent/Templates/Normal.dotx"]),
        AppRule(id: "office.powerpoint-caches", bundleIDs: ["com.microsoft.Powerpoint"],
                caches: ["Library/Containers/com.microsoft.Powerpoint/Data/Library/Caches/com.microsoft.Powerpoint/cache.db",
                         "Library/Containers/com.microsoft.Powerpoint/Data/tmp/scratch.bin",
                         "Library/Containers/com.microsoft.Powerpoint/Data/Library/Logs/Diagnostics/log.txt",
                         "Library/Caches/com.microsoft.Powerpoint/com.microsoft.Powerpoint/cache.db"],
                userData: ["Library/Containers/com.microsoft.Powerpoint/Data/Documents/Deck.pptx",
                           "Library/Containers/com.microsoft.Powerpoint/Data/Library/Application Support/com.microsoft.Powerpoint/UserProfile/ProfileData/profile.plist",
                           "Library/Group Containers/UBF8T346G9.Office/UserContent/Templates/Default Theme.thmx"]),
        AppRule(id: "office.outlook-caches", bundleIDs: ["com.microsoft.Outlook"],
                caches: ["Library/Containers/com.microsoft.Outlook/Data/Library/Caches/com.microsoft.Outlook/cache.db",
                         "Library/Containers/com.microsoft.Outlook/Data/tmp/scratch.bin",
                         "Library/Containers/com.microsoft.Outlook/Data/Library/Logs/Diagnostics/log.txt",
                         "Library/Caches/com.microsoft.Outlook/com.microsoft.Outlook/cache.db"],
                userData: ["Library/Group Containers/UBF8T346G9.Office/Outlook/Outlook 15 Profiles/Main Profile/Data/Message Attachments/x.olk15Message",
                           "Library/Containers/com.microsoft.Outlook/Data/Library/Application Support/com.microsoft.Outlook/Accounts.plist",
                           "Library/Containers/com.microsoft.Outlook/Data/Library/Preferences/com.microsoft.Outlook.plist"]),
        AppRule(id: "office.onenote-caches", bundleIDs: ["com.microsoft.onenote.mac"],
                caches: ["Library/Containers/com.microsoft.onenote.mac/Data/Library/Caches/com.microsoft.onenote.mac/cache.db",
                         "Library/Containers/com.microsoft.onenote.mac/Data/tmp/scratch.bin",
                         "Library/Containers/com.microsoft.onenote.mac/Data/Library/Logs/Diagnostics/log.txt"],
                userData: ["Library/Containers/com.microsoft.onenote.mac/Data/Documents/Notebook.one",
                           "Library/Group Containers/UBF8T346G9.Office/OneNote/Notebooks/Notes.one",
                           "Library/Containers/com.microsoft.onenote.mac/Data/Library/Preferences/com.microsoft.onenote.mac.plist"]),
        AppRule(id: "app.slack-caches", bundleIDs: ["com.tinyspeck.slackmacgap"],
                caches: ["Library/Application Support/Slack/Cache/Cache_Data/data_0",
                         "Library/Application Support/Slack/Code Cache/js/index",
                         "Library/Application Support/Slack/GPUCache/data_0",
                         "Library/Application Support/Slack/Crashpad/completed/report.dmp",
                         "Library/Application Support/Slack/logs/main.log",
                         "Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Caches/com.tinyspeck.slackmacgap/data_1",
                         "Library/Caches/com.tinyspeck.slackmacgap/Cache/Cache_Data/data_2"],
                userData: ["Library/Application Support/Slack/storage/slack-workspaces",
                           "Library/Application Support/Slack/Local Storage/leveldb/000005.log",
                           "Library/Application Support/Slack/IndexedDB/https_app.slack.com_0/LOG",
                           "Library/Application Support/Slack/Preferences"]),
        AppRule(id: "app.discord-caches", bundleIDs: ["com.hnc.Discord"],
                caches: ["Library/Application Support/discord/Cache/Cache_Data/data_0",
                         "Library/Application Support/discord/Code Cache/js/index",
                         "Library/Application Support/discord/GPUCache/data_0",
                         "Library/Application Support/discord/DawnGraphiteCache/data_1",
                         "Library/Application Support/discord/DawnWebGPUCache/data_2",
                         "Library/Application Support/discord/Crashpad/completed/report.dmp",
                         "Library/Application Support/discord/logs/main.log",
                         "Library/Caches/com.hnc.Discord/Cache/Cache_Data/data_3"],
                userData: ["Library/Application Support/discord/Local Storage/leveldb/000003.log",
                           "Library/Application Support/discord/IndexedDB/https_discord.com_0/LOG",
                           "Library/Application Support/discord/Preferences"]),
        AppRule(id: "app.teams-caches", bundleIDs: ["com.microsoft.teams2"],
                caches: ["Library/Containers/com.microsoft.teams2/Data/Library/Caches/com.microsoft.teams2/data_0",
                         "Library/Containers/com.microsoft.teams2/Data/tmp/scratch.bin",
                         "Library/Containers/com.microsoft.teams2/Data/Library/Logs/Diagnostics/log.txt",
                         "Library/Caches/com.microsoft.teams2/Cache/Cache_Data/data_1"],
                userData: ["Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/conversations.db",
                           "Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/Preferences",
                           "Library/Containers/com.microsoft.teams2/Data/Library/Preferences/com.microsoft.teams2.plist"]),
        AppRule(id: "app.teams-classic-caches", bundleIDs: ["com.microsoft.teams"],
                caches: ["Library/Application Support/Microsoft/Teams/Cache/Cache_Data/data_0",
                         "Library/Application Support/Microsoft/Teams/Code Cache/js/index",
                         "Library/Application Support/Microsoft/Teams/GPUCache/data_0",
                         "Library/Application Support/Microsoft/Teams/logs/main.log",
                         "Library/Application Support/Microsoft/Teams/tmp/scratch.bin",
                         "Library/Caches/com.microsoft.teams/Cache/Cache_Data/data_1"],
                userData: ["Library/Application Support/Microsoft/Teams/Local Storage/leveldb/000005.log",
                           "Library/Application Support/Microsoft/Teams/IndexedDB/https_teams.microsoft.com_0/LOG",
                           "Library/Application Support/Microsoft/Teams/settings.json"]),
        AppRule(id: "app.zoom-caches", bundleIDs: ["us.zoom.xos"],
                caches: ["Library/Caches/us.zoom.xos/Cache/Cache_Data/data_0",
                         "Library/Logs/zoom.us/client.log"],
                userData: ["Library/Application Support/zoom.us/data/zoomus.conf",
                           "Library/Application Support/zoom.us/data/VirtualBkgnd_Default/background.jpg",
                           "Documents/Zoom/meeting recording.mp4"]),
        AppRule(id: "app.spotify-caches", bundleIDs: ["com.spotify.client"],
                caches: ["Library/Caches/com.spotify.client/Cache/Cache_Data/data_0"],
                userData: ["Library/Application Support/Spotify/Persisted/offline.bnk",
                           "Library/Application Support/Spotify/prefs"]),
        AppRule(id: "app.notion-caches", bundleIDs: ["notion.id"],
                caches: ["Library/Application Support/Notion/Cache/Cache_Data/data_0",
                         "Library/Application Support/Notion/Code Cache/js/index",
                         "Library/Application Support/Notion/GPUCache/data_0",
                         "Library/Application Support/Notion/Crashpad/completed/report.dmp",
                         "Library/Application Support/Notion/logs/main.log",
                         "Library/Caches/notion.id/Cache/Cache_Data/data_1"],
                userData: ["Library/Application Support/Notion/Local Storage/leveldb/000009.log",
                           "Library/Application Support/Notion/IndexedDB/https_www.notion.so_0/LOG",
                           "Library/Application Support/Notion/Preferences"]),
        AppRule(id: "app.figma-caches", bundleIDs: ["com.figma.Desktop"],
                caches: ["Library/Application Support/Figma/Cache/Cache_Data/data_0",
                         "Library/Application Support/Figma/Code Cache/js/index",
                         "Library/Application Support/Figma/GPUCache/data_0",
                         "Library/Application Support/Figma/Crashpad/completed/report.dmp",
                         "Library/Application Support/Figma/logs/main.log",
                         "Library/Caches/com.figma.Desktop/Cache/Cache_Data/data_1"],
                userData: ["Library/Application Support/Figma/Local Storage/leveldb/000011.log",
                           "Library/Application Support/Figma/IndexedDB/https_www.figma.com_0/LOG",
                           "Library/Application Support/Figma/Preferences"]),
        AppRule(id: "app.obsidian-caches", bundleIDs: ["md.obsidian"],
                caches: ["Library/Application Support/obsidian/Cache/Cache_Data/data_0",
                         "Library/Application Support/obsidian/Code Cache/js/index",
                         "Library/Application Support/obsidian/GPUCache/data_0",
                         "Library/Application Support/obsidian/Crashpad/completed/report.dmp",
                         "Library/Caches/md.obsidian/Cache/Cache_Data/data_1"],
                userData: ["Library/Application Support/obsidian/obsidian.json",
                           "Library/Application Support/obsidian/Local Storage/leveldb/000013.log",
                           "Documents/Vault/Daily note.md"]),
        AppRule(id: "app.telegram-caches", bundleIDs: ["ru.keepcoder.Telegram"],
                caches: ["Library/Caches/ru.keepcoder.Telegram/Cache/Cache_Data/data_0"],
                userData: ["Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/account-123/postbox/db/db.sqlite",
                           "Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/account-123/postbox/media/photo.jpg",
                           "Library/Application Support/ru.keepcoder.Telegram/accounts-shared-data"]),
        AppRule(id: "app.whatsapp-caches", bundleIDs: ["net.whatsapp.WhatsApp"],
                caches: ["Library/Caches/net.whatsapp.WhatsApp/Cache/Cache_Data/data_0",
                         "Library/Containers/net.whatsapp.WhatsApp/Data/Library/Caches/net.whatsapp.WhatsApp/data_1",
                         "Library/Containers/net.whatsapp.WhatsApp/Data/tmp/scratch.bin",
                         "Library/Containers/net.whatsapp.WhatsApp/Data/Library/Logs/Diagnostics/log.txt"],
                userData: ["Library/Group Containers/group.net.whatsapp.WhatsApp.shared/Message/Media/x.jpg",
                           "Library/Containers/net.whatsapp.WhatsApp/Data/Documents/ChatStorage.sqlite"]),
        AppRule(id: "app.signal-caches", bundleIDs: ["org.whispersystems.signal-desktop"],
                caches: ["Library/Application Support/Signal/Cache/Cache_Data/data_0",
                         "Library/Application Support/Signal/Code Cache/js/index",
                         "Library/Application Support/Signal/GPUCache/data_0",
                         "Library/Application Support/Signal/Crashpad/completed/report.dmp",
                         "Library/Application Support/Signal/logs/main.log"],
                userData: ["Library/Application Support/Signal/sql/db.sqlite",
                           "Library/Application Support/Signal/attachments.noindex/photo.jpg",
                           "Library/Application Support/Signal/config.json",
                           "Library/Application Support/Signal/IndexedDB/https_signal.org_0/LOG"]),
        AppRule(id: "app.postman-caches", bundleIDs: ["com.postmanlabs.mac"],
                caches: ["Library/Application Support/Postman/Cache/Cache_Data/data_0",
                         "Library/Application Support/Postman/Code Cache/js/index",
                         "Library/Application Support/Postman/GPUCache/data_0",
                         "Library/Application Support/Postman/Crashpad/completed/report.dmp",
                         "Library/Application Support/Postman/logs/main.log",
                         "Library/Caches/Postman/Cache/Cache_Data/data_1"],
                userData: ["Library/Application Support/Postman/Local Storage/leveldb/000015.log",
                           "Library/Application Support/Postman/Preferences",
                           "Documents/MyCollection.postman_collection.json"]),
        AppRule(id: "dev.cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"],
                caches: ["Library/Application Support/Cursor/Cache/Cache_Data/data_0",
                         "Library/Application Support/Cursor/Code Cache/js/index",
                         "Library/Application Support/Cursor/GPUCache/data_0",
                         "Library/Application Support/Cursor/DawnGraphiteCache/data_1",
                         "Library/Application Support/Cursor/DawnWebGPUCache/data_2",
                         "Library/Application Support/Cursor/CachedData/x/y",
                         "Library/Application Support/Cursor/CachedExtensionVSIXs/pkg.vsix",
                         "Library/Application Support/Cursor/Crashpad/completed/report.dmp",
                         "Library/Application Support/Cursor/logs/main.log"],
                userData: ["Library/Application Support/Cursor/User/settings.json",
                           "Library/Application Support/Cursor/User/keybindings.json",
                           "Library/Application Support/Cursor/Local Storage/leveldb/000003.log",
                           "Library/Application Support/Cursor/workspaceStorage/x/state.vscdb",
                           "Documents/Project/main.swift"]),
        AppRule(id: "dev.windsurf", bundleIDs: ["com.exafunction.windsurf"],
                caches: ["Library/Application Support/Windsurf/Cache/Cache_Data/data_0",
                         "Library/Application Support/Windsurf/Code Cache/js/index",
                         "Library/Application Support/Windsurf/GPUCache/data_0",
                         "Library/Application Support/Windsurf/DawnGraphiteCache/data_1",
                         "Library/Application Support/Windsurf/DawnWebGPUCache/data_2",
                         "Library/Application Support/Windsurf/CachedData/x/y",
                         "Library/Application Support/Windsurf/CachedExtensionVSIXs/pkg.vsix",
                         "Library/Application Support/Windsurf/Crashpad/completed/report.dmp",
                         "Library/Application Support/Windsurf/logs/main.log",
                         "Library/Caches/com.exafunction.windsurf/Cache/Cache_Data/data_3"],
                userData: ["Library/Application Support/Windsurf/User/settings.json",
                           "Library/Application Support/Windsurf/Local Storage/leveldb/000007.log",
                           "Library/Application Support/Windsurf/workspaceStorage/x/state.vscdb",
                           "Documents/Project/main.swift"]),
        AppRule(id: "dev.docker-caches", bundleIDs: ["com.docker.docker", "com.docker.backend"],
                caches: ["Library/Containers/com.docker.docker/Data/cache/data_0",
                         "Library/Containers/com.docker.docker/Data/log/host/com.docker.backend.log",
                         "Library/Containers/com.docker.docker/Data/tmp/scratch.bin",
                         "Library/Caches/com.docker.docker/Cache/Cache_Data/data_1"],
                userData: ["Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw",
                           "Library/Containers/com.docker.docker/Data/database/com.docker.driver.amd64-linux/settings.json",
                           "Library/Group Containers/group.com.docker/settings-store.json",
                           "Library/Containers/com.docker.docker/Data/vms/0/config/hypervisor.json"]),
        AppRule(id: "dev.jetbrains-caches",
                bundleIDs: ["com.jetbrains.intellij", "com.jetbrains.intellij-EAP",
                            "com.jetbrains.intellij.ce", "com.jetbrains.intellij.ce-EAP",
                            "com.jetbrains.WebStorm", "com.jetbrains.WebStorm-EAP",
                            "com.jetbrains.pycharm", "com.jetbrains.pycharm-EAP",
                            "com.jetbrains.pycharm.ce", "com.jetbrains.pycharm.ce-EAP",
                            "com.jetbrains.CLion", "com.jetbrains.CLion-EAP",
                            "com.jetbrains.goland", "com.jetbrains.goland-EAP",
                            "com.jetbrains.rider", "com.jetbrains.rider-EAP",
                            "com.jetbrains.PhpStorm", "com.jetbrains.PhpStorm-EAP",
                            "com.jetbrains.rubymine", "com.jetbrains.rubymine-EAP",
                            "com.jetbrains.AppCode", "com.jetbrains.AppCode-EAP",
                            "com.jetbrains.datagrip", "com.jetbrains.datagrip-EAP",
                            "com.jetbrains.rustrover", "com.jetbrains.rustrover-EAP",
                            "com.jetbrains.toolbox"],
                caches: ["Library/Caches/JetBrains/IntelliJIdea2024.1/caches/content.dat",
                         "Library/Caches/JetBrains/IntelliJIdea2024.1/index/stubs.dat",
                         "Library/Logs/JetBrains/IntelliJIdea2024.1/idea.log"],
                userData: ["Library/Application Support/JetBrains/IntelliJIdea2024.1/options/keymap.xml",
                           "Library/Application Support/JetBrains/IntelliJIdea2024.1/projects/Project/.idea/workspace.xml",
                           "Documents/Project/main.swift"]),
    ]

    /// Old enough for the largest age condition among the built-in rules (7 days).
    static let staleDays: Double = 10

    /// Folder names that hold the person's data; a rule may never name one of them.
    static let forbiddenComponents = ["Cookies", "Local Storage", "IndexedDB", "Service Worker",
                                      "Session Storage", "Preferences", "Group Containers", "Keychains"]

    /// Folder names a rule's paths may end at, or the roots whose whole content is a cache.
    static let cacheFolders = ["cache", "cache2", "Cache", "Caches", "Code Cache", "GPUCache",
                               "DawnGraphiteCache", "DawnWebGPUCache", "Crashpad", "completed",
                               "log", "logs", "Logs", "tmp", "CachedData", "CachedExtensionVSIXs"]

    // MARK: Helpers

    private func builtInRules() throws -> [CleanRule] {
        try RuleSet.load(includeUserRules: false)
    }

    private func rule(_ id: String) throws -> CleanRule {
        try #require(try builtInRules().first { $0.id == id }, "\(id) is missing from the built-in rules")
    }

    /// The rule as shipped, with `~` pointed at the synthetic home. `keepGuards` leaves the running
    /// guard in place for the tests that check it; everything else scans without one so the result
    /// does not depend on what runs on this machine.
    private func syntheticRule(_ id: String, home: TempDir, keepGuards: Bool = false) throws -> CleanRule {
        var copy = try rule(id)
        copy.paths = copy.paths.map { $0.replacingOccurrences(of: "~", with: home.path) }
        copy.exclude = copy.exclude.map { $0.replacingOccurrences(of: "~", with: home.path) }
        if !keepGuards {
            copy.skipIfRunning = []
            copy.skipIfProcessRunning = []
        }
        return copy
    }

    /// Every built-in rule pointed at the synthetic home, without guards: the second line of defence
    /// (PathSafety) plus the rule paths as shipped, over one layout.
    private func allRules(in home: TempDir) throws -> [CleanRule] {
        try builtInRules().map { rule in
            var copy = rule
            copy.paths = rule.paths.map { $0.replacingOccurrences(of: "~", with: home.path) }
            copy.exclude = rule.exclude.map { $0.replacingOccurrences(of: "~", with: home.path) }
            copy.skipIfRunning = []
            copy.skipIfProcessRunning = []
            return copy
        }
    }

    private func safety(_ t: TempDir) -> PathSafety {
        PathSafety(protectedPaths: [], whitelist: [], allowedRoots: [t.path], minimumDepth: 2)
    }

    /// Back-dates a path and every folder above it, so a rule that offers a folder sees the age too.
    private func backdate(_ rel: String, in t: TempDir, days: Double) throws {
        var components = rel.split(separator: "/").map(String.init)
        while components.count > 1 {
            components.removeLast()
            try? t.setAge(components.joined(separator: "/"), days: days)
        }
    }

    private func home(_ files: [String], ageDays: Double = staleDays) throws -> TempDir {
        let t = try TempDir()
        for file in files {
            try t.file(file, bytes: 8_192, ageDays: ageDays)
            try backdate(file, in: t, days: ageDays)
        }
        return t
    }

    private func reaches(_ candidate: String, _ path: String) -> Bool {
        candidate == path || path.hasPrefix(candidate + "/") || candidate.hasPrefix(path + "/")
    }

    // MARK: The cache is found

    @Test(arguments: newRules)
    func cacheIsFoundInAFakeHome(_ item: AppRule) throws {
        let t = try home(item.caches)
        let result = try #require(CleanScanner(rules: [try syntheticRule(item.id, home: t)], safety: safety(t))
            .scan().results.first)
        #expect(result.skippedReason == nil, "\(item.id): \(result.skippedReason ?? "")")
        #expect(result.refused.isEmpty, "PathSafety refused \(result.refused)")
        for file in item.caches {
            let path = t.path + "/" + file
            #expect(result.candidates.contains { reaches($0.path, path) },
                    "\(item.id) did not offer \(file); offered \(result.candidates.map(\.path))")
        }
    }

    // MARK: The person's data is not

    @Test(arguments: newRules)
    func personalDataOfTheSameAppIsNeverOffered(_ item: AppRule) throws {
        // The other rules as well: an app's own rule may be pointed somewhere harmless while a broad
        // sweep still walks into the profile next door.
        let t = try home(item.userData, ageDays: 400)
        let candidates = CleanScanner(rules: try allRules(in: t), safety: safety(t)).scan()
            .results.flatMap(\.candidates)
        for rel in item.userData {
            let path = t.path + "/" + rel
            #expect(!candidates.contains { reaches($0.path, path) },
                    "\(item.id): a rule offered \(rel); offered \(candidates.map(\.path))")
        }
    }

    // MARK: The guard

    @Test(arguments: newRules)
    func rulePausesWhileItsAppRuns(_ item: AppRule) throws {
        let t = try home(item.caches)
        let guarded = try syntheticRule(item.id, home: t, keepGuards: true)
        #expect(!item.bundleIDs.isEmpty || !item.processNames.isEmpty, "\(item.id) has no guard at all")
        // Every identifier the rule declares has to stop it, so a typo in a long list cannot pass.
        var guards: [(String, FakeRunningApplications)] = item.bundleIDs.map {
            ($0, FakeRunningApplications(bundleIDs: [$0]))
        }
        if !item.processNames.isEmpty {
            guards.append((item.processNames.joined(separator: ", "),
                           FakeRunningApplications(processNames: Set(item.processNames))))
        }
        for (name, table) in guards {
            let busy = CleanScanner(rules: [guarded], safety: safety(t), running: table.source).scan().results[0]
            #expect(busy.candidates.isEmpty && busy.skippedReason != nil,
                    "\(item.id) kept working while \(name) runs")
        }

        // Without the app running the same rule finds the same files, so the emptiness above is the
        // guard's doing and not a broken path.
        let idle = CleanScanner(rules: [guarded], safety: safety(t),
                                running: FakeRunningApplications().source).scan().results[0]
        #expect(idle.candidates.isEmpty == false, "\(item.id) found nothing even with nothing running")
    }

    @Test(arguments: newRules)
    func declaredGuardMatchesTheShippedRule(_ item: AppRule) throws {
        let shipped = try rule(item.id)
        #expect(shipped.skipIfRunning == item.bundleIDs, "\(item.id): \(shipped.skipIfRunning)")
        #expect(shipped.skipIfProcessRunning == item.processNames, "\(item.id): \(shipped.skipIfProcessRunning)")
        #expect(!shipped.skipIfRunning.isEmpty || !shipped.skipIfProcessRunning.isEmpty,
                "\(item.id) would clean under a running app")
    }

    // MARK: Paths stay on caches

    @Test func everyNewRulePointsOnlyAtCaches() throws {
        for item in Self.newRules {
            let shipped = try rule(item.id)
            #expect(["browsers", "caches", "developer"].contains(shipped.category), "\(item.id): \(shipped.category)")
            for path in shipped.paths {
                #expect(path.hasPrefix("~/"), "\(item.id): \(path) must stay in the home folder")
                let components = path.split(separator: "/").map(String.init)
                for component in components {
                    #expect(!Self.forbiddenComponents.contains(component),
                            "\(item.id): \(path) names \(component)")
                }
                // The last named folder has to be a cache folder; the wildcard after it only says
                // “everything inside”. A path that ends at an app folder would offer the app itself.
                let marker = try #require(components.last { $0 != "*" }, "\(item.id): \(path) names no folder")
                #expect(path.hasPrefix("~/Library/Caches/") || path.hasPrefix("~/Library/Logs/")
                        || Self.cacheFolders.contains(marker), "\(item.id): \(path) is not a cache folder")
            }
            // Cleaning policy agrees: nothing here is personal data or another app's container.
            let cleaning = PathSafety.forCleaning(whitelist: [])
            for path in shipped.paths {
                let sample = expandTilde(path).replacingOccurrences(of: "*", with: "x")
                #expect(cleaning.check(sample) == .allowed, "\(item.id): \(path) is refused by the cleaning policy")
            }
            #expect(shipped.selectedByDefault == (shipped.risk == .low), "\(item.id): only low-risk rules start selected")
            #expect(shipped.action == CleanAction.default(for: shipped.risk), "\(item.id): action must follow its risk")
        }
    }

    // MARK: Review findings

    @Test func chromiumCrashpadReportsSitAtTheTopLevel() throws {
        // Chromium writes finished crash reports beside the profile folders, not inside one, so a
        // path with an extra wildcard before Crashpad never matches anything on disk.
        for (id, folder) in [("browser.vivaldi", "Vivaldi"),
                             ("browser.opera", "com.operasoftware.Opera"),
                             ("browser.opera-gx", "com.operasoftware.OperaGX"),
                             ("browser.chromium", "Chromium")] {
            let wanted = "~/Library/Application Support/\(folder)/Crashpad/completed/*"
            let crashpad = try rule(id).paths.filter { $0.contains("Crashpad") }
            #expect(crashpad == [wanted], "\(id): \(crashpad)")

            let rel = "Library/Application Support/\(folder)/Crashpad/completed/report.dmp"
            let t = try home([rel])
            let result = try #require(CleanScanner(rules: [try syntheticRule(id, home: t)], safety: safety(t))
                .scan().results.first)
            #expect(result.candidates.contains { reaches($0.path, t.path + "/" + rel) },
                    "\(id) offered \(result.candidates.map(\.path))")
        }
    }

    @Test func spotifyOfflineDownloadsStayAndTheRuleStartsUnselected() throws {
        // Downloaded playlists live in Data and Storage inside the cache folder Spotify owns, so the
        // rule leaves both alone and starts unselected: removing them makes the person download
        // their playlists again, which their connection may not allow.
        let shipped = try rule("app.spotify-caches")
        #expect(shipped.risk == .medium)
        #expect(shipped.selectedByDefault == false)

        let folder = "Library/Caches/com.spotify.client"
        let t = try home([folder + "/Cache/Cache_Data/data_0",
                          folder + "/Data/offline.bnk",
                          folder + "/Storage/offline.bnk"])
        // Every rule, not just Spotify's: the broad app-cache rule owns the folder around these, so
        // the exclusion has to hold against the whole set.
        let candidates = CleanScanner(rules: try allRules(in: t), safety: safety(t)).scan()
            .results.flatMap(\.candidates)
        let offered = candidates.map { $0.path.replacingOccurrences(of: t.path + "/", with: "") }
        #expect(offered == [folder + "/Cache"], "offered \(offered)")
    }

    @Test func spotifyOfflineDownloadsStayWhenOnlyDataAndStorageExist() throws {
        // Even if Spotify's Cache folder has already been removed and only Data/Storage remain,
        // the broad user.caches rule must still leave com.spotify.client untouched.
        let folder = "Library/Caches/com.spotify.client"
        let t = try home([folder + "/Data/offline.bnk",
                          folder + "/Storage/offline.bnk"])
        let candidates = CleanScanner(rules: try allRules(in: t), safety: safety(t)).scan()
            .results.flatMap(\.candidates)
        let offered = candidates.map { $0.path.replacingOccurrences(of: t.path + "/", with: "") }
        #expect(offered.isEmpty, "offered \(offered)")
    }

    // MARK: Translations

    @Test func newRulesAreTranslatedInAllSixLanguages() throws {
        let repoRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()   // Tests/CleanEngineTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let data = try Data(contentsOf: repoRoot.appending(path: "Sources/CleanEngine/Rules.xcstrings"))
        let table = try JSONDecoder().decode(AppRuleStrings.self, from: data)
        for item in Self.newRules {
            for suffix in ["title", "description"] {
                let key = "rule.\(item.id).\(suffix)"
                let entry = try #require(table.strings[key], "\(key) is missing from Rules.xcstrings")
                for lang in ["en", "zh-Hant", "zh-Hans", "ja", "ko", "es"] {
                    let unit = try #require(entry.localizations[lang]?.stringUnit, "\(key): \(lang) missing")
                    #expect(unit.state == "translated" && !unit.value.isEmpty, "\(key): \(lang)")
                }
            }
        }
    }
}

/// The subset of the .xcstrings shape the translation test needs.
private struct AppRuleStrings: Decodable {
    var strings: [String: Entry]
    struct Entry: Decodable {
        var localizations: [String: Localization]
        struct Localization: Decodable {
            var stringUnit: StringUnit?
            struct StringUnit: Decodable {
                var state: String
                var value: String
            }
        }
    }
}
