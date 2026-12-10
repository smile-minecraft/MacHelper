import Foundation
import Testing
@testable import Tweaks

/// Property tests for the request the Finder extension hands the app.
///
/// The extension is a sandboxed process, and its URL can be opened by anything on the Mac, so
/// validation is the security boundary: no accepted request may name a system location, and a
/// rejected request must change nothing.
@Suite struct TweaksHelperStateMachineFinderRequestTests {
    private static let permissive = FinderMenuRequestRules.Environment(
        exists: { _ in true }, isDirectory: { _ in true }, isWritableDirectory: { _ in true })

    /// Places that must never be written to through a Finder menu request, in every spelling macOS
    /// resolves them to: the Firmware/Data volume split (/var → /private/var) and the request's own
    /// path aliases.
    private static let systemLocations = [
        "/System/Library/CoreServices",
        "/System/Applications/Calculator.app",
        "/usr/local/bin/tool",
        "/bin/sh",
        "/sbin/mount",
        "/dev/null",
        "/etc/hosts",
        "/private/etc/hosts",
        "/cores/core.1",
        "/Library/Apple/System/Library/CoreServices",
        "/private/var/db/dslocal",
        "/var/db/dslocal",
        "/var/db/TCC/TCC.db",
        "/private/var/db/ConfigurationProfiles",
        "/net/myserver/share",
        "/home/someone/file",
    ]

    /// The pure rule: a path a person can own. Every system location above is claimed by macOS
    /// through a prefix that must survive the path's own aliasing.
    @Test func noSystemLocationIsAUserLocation() {
        for path in Self.systemLocations {
            let standardized = (path as NSString).standardizingPath
            #expect(!FinderMenuRequestRules.isUserLocation(standardized), "accepted \(path) as a user location")
        }
    }

    /// The same rule through the validation the app actually runs, with the disk injected as
    /// "everything exists and is writable" so only the path rules decide.
    @Test func validationRefusesSystemLocationsInEverySpelling() {
        for path in Self.systemLocations {
            for action in [FinderMenuAction.newFile, .copyPath, .openTerminal, .cut] {
                let request = FinderMenuRequest(action: action, paths: [path], template: nil, id: "probe")
                #expect(FinderMenuRequestRules.validate(request, Self.permissive) == nil,
                        "\(action.rawValue) accepted \(path)")
            }
        }
    }

    /// A generated alias of a protected location: `/private` prefixes, doubled slashes and trailing
    /// slashes all name the same folder to the file system, so none of them may slip past the rule.
    @Test func generatedAliasesOfProtectedLocationsAreRefused() {
        let protectedBases = ["/private/var/db/dslocal", "/private/etc/hosts", "/System/Library",
                              "/usr/local/bin", "/bin/sh", "/Library/Apple/System", "/net/share"]
        TweaksStateMachineFuzz.check({ generator in
            var paths: [String] = []
            for _ in 0..<12 {
                let base = protectedBases[generator.int(below: protectedBases.count)]
                switch generator.int(below: 5) {
                case 0: paths.append(base)
                case 1: paths.append(base.replacingOccurrences(of: "/private/", with: "/"))
                case 2: paths.append(base + "/")
                case 3: paths.append(base.replacingOccurrences(of: "/", with: "//"))
                default: paths.append(base + "/nested/file.txt")
                }
            }
            return paths
        }, { paths in
            for path in paths {
                let request = FinderMenuRequest(action: .newFile, paths: [path], template: nil, id: "probe")
                if FinderMenuRequestRules.validate(request, Self.permissive) != nil {
                    return "newFile request accepted protected path \(path)"
                }
                let standardized = (path as NSString).standardizingPath
                if FinderMenuRequestRules.isUserLocation(standardized) {
                    return "isUserLocation accepted protected path \(path) (standardized \(standardized))"
                }
            }
            return nil
        })
    }

    /// macOS compares folder names case-insensitively, so another spelling of a protected folder
    /// names the same place: `/VAR/db/dslocal` is `/private/var/db/dslocal`.
    @Test func otherSpellingsOfProtectedFoldersAreRefused() {
        let spellings = ["/VAR/db/dslocal", "/Var/DB/TCC/TCC.db", "/Private/Var/db/dslocal",
                         "/SYSTEM/Library/CoreServices", "/usr/LOCAL/bin/tool", "/ETC/hosts",
                         "/private/VAR/db/ConfigurationProfiles"]
        for path in spellings {
            #expect(!FinderMenuRequestRules.isUserLocation(path), "accepted \(path) as a user location")
            for action in [FinderMenuAction.newFile, .copyPath, .openTerminal, .cut] {
                let request = FinderMenuRequest(action: action, paths: [path], template: nil, id: "probe")
                #expect(FinderMenuRequestRules.validate(request, Self.permissive) == nil,
                        "\(action.rawValue) accepted \(path)")
            }
        }
    }

    /// The request that reaches the app names the folder the checks approved, not the spelling that
    /// was sent: when a path resolves to another folder, every later step must use that one.
    @Test func validationReturnsTheResolvedPath() {
        let environment = FinderMenuRequestRules.Environment(
            exists: { _ in true }, isDirectory: { _ in false }, isWritableDirectory: { _ in true },
            canonical: { $0 == "/Users/me/Projects/link" ? "/Users/me/Real Projects" : $0 })
        let request = FinderMenuRequest(action: .copyPath, paths: ["/Users/me/Projects/link"],
                                        template: nil, id: "probe")
        #expect(FinderMenuRequestRules.validate(request, environment)?.paths == ["/Users/me/Real Projects"])
    }

    /// A symlink inside a person's folder that resolves into a system folder is refused: the folder
    /// it really names is the one the prefix table has to see.
    @Test func symlinksThatResolveIntoSystemFoldersAreRefused() {
        let environment = FinderMenuRequestRules.Environment(
            exists: { _ in true }, isDirectory: { _ in true }, isWritableDirectory: { _ in true },
            canonical: { $0 == "/Users/me/escape" ? "/private/var/db/dslocal" : $0 })
        for action in [FinderMenuAction.newFile, .copyPath, .openTerminal, .cut] {
            let request = FinderMenuRequest(action: action, paths: ["/Users/me/escape"], template: nil, id: "probe")
            #expect(FinderMenuRequestRules.validate(request, environment) == nil,
                    "\(action.rawValue) accepted a symlink into /private/var/db")
        }
    }

    /// A request naming a folder a person owns must still be accepted: the rules may not become a
    /// blanket refusal.
    @Test func ordinaryUserFoldersAreStillWritable() {
        for path in ["/Users/me/Desktop", "/Users/me/Library/Caches/tmp", "/tmp/scratch", "/Volumes/Data/notes"] {
            let request = FinderMenuRequest(action: .newFile, paths: [path], template: nil, id: "probe")
            #expect(FinderMenuRequestRules.validate(request, Self.permissive) != nil, "refused \(path)")
        }
    }

    /// Traversal, control characters and relative paths never reach a folder a person owns: either
    /// validation refuses the request, or what it returns names a location it is safe to act on.
    @Test func unsafePathsAreRefused() {
        let environment = Self.permissive
        for path in ["", "/", "relative/path", "/Users/me/../etc/hosts", "/Users/me/./a",
                     "/Users/me/a\u{0}b", "/Users/me/a\nb", "~/Desktop", "/Users/me/~file"] {
            let request = FinderMenuRequest(action: .copyPath, paths: [path], template: nil, id: "probe")
            guard let valid = FinderMenuRequestRules.validate(request, environment) else { continue }
            for path in valid.paths {
                #expect(FinderMenuRequestRules.isSafePath(path), "accepted unsafe \(path.debugDescription)")
                #expect(FinderMenuRequestRules.isUserLocation(path), "accepted system location \(path)")
            }
        }
        // A request with no paths, or more than the cap, is refused before any path is read.
        #expect(FinderMenuRequestRules.validate(
            FinderMenuRequest(action: .copyPath, paths: [], template: nil, id: "x"), environment) == nil)
        let many = (0..<(FinderMenuRequestRules.maxPaths + 1)).map { "/Users/me/f\($0)" }
        #expect(FinderMenuRequestRules.validate(
            FinderMenuRequest(action: .copyPath, paths: many, template: nil, id: "x"), environment) == nil)
    }

    /// Whatever the extension sends, an accepted request only ever names locations a person owns.
    /// This is the whole safety property of the boundary, not a list of known-bad spellings.
    @Test func nothingAcceptedEverNamesASystemLocation() {
        let alphabet = ["/Users/me/Desktop", "/private", "/var", "/var/db", "/System", "/usr", "/bin",
                        "/etc", "/private/etc", "/Library/Apple", "/net", "/home", "/cores", "/dev",
                        "..", ".", "~", "", " ", "a.txt", "TCC.db", "dslocal"]
        let environment = Self.permissive
        TweaksStateMachineFuzz.check({ generator in
            (0..<10).map { _ in
                var path = ""
                for _ in 0..<(1 + generator.int(below: 5)) {
                    path += "/" + alphabet[generator.int(below: alphabet.count)]
                }
                if generator.chance(20) { path += "/" }
                return FinderMenuRequest(action: .copyPath, paths: [path], template: nil, id: "x")
            }
        }, { requests in
            for request in requests {
                guard let valid = FinderMenuRequestRules.validate(request, environment) else { continue }
                for path in valid.paths {
                    if !FinderMenuRequestRules.isUserLocation(path) {
                        return "accepted \(path) from \(request.paths)"
                    }
                    if !FinderMenuRequestRules.isSafePath(path) {
                        return "accepted unsafe \(path) from \(request.paths)"
                    }
                }
            }
            return nil
        })
    }

    /// Where a new file goes: the folder itself when one folder was sent, otherwise the folder
    /// holding the first item. The rule never returns the volume root, which is what validation then
    /// refuses.
    @Test func theNewFileFolderIsAlwaysAFolderThePersonOwns() {
        let folders: Set<String> = ["/Users/me/Desktop", "/Users/me/Documents"]
        func isFolder(_ path: String) -> Bool { folders.contains(path) }
        #expect(FinderMenuRequestRules.newFileFolder(for: ["/Users/me/Desktop"], isDirectory: isFolder) == "/Users/me/Desktop")
        #expect(FinderMenuRequestRules.newFileFolder(for: ["/Users/me/Desktop/a.txt"], isDirectory: isFolder) == "/Users/me/Desktop")
        // Two folders: the first item names the window the click happened in.
        #expect(FinderMenuRequestRules.newFileFolder(for: ["/Users/me/Desktop/a.txt", "/Users/me/Documents/b.txt"],
                                                    isDirectory: isFolder) == "/Users/me/Desktop")
        // A root-level item names the volume root, which a request may never write to.
        let rootFile = FinderMenuRequest(action: .newFile, paths: ["/a.txt"], template: nil, id: "x")
        let environment = FinderMenuRequestRules.Environment(
            exists: { _ in true }, isDirectory: { _ in false }, isWritableDirectory: { _ in true })
        #expect(FinderMenuRequestRules.newFileFolder(for: ["/a.txt"], isDirectory: environment.isDirectory) == "/")
        #expect(FinderMenuRequestRules.validate(rootFile, environment) == nil)
    }

    /// The URL the extension sends must carry every field back unchanged: a request that loses its id
    /// would be run twice, and one that loses a path would act on the wrong selection.
    @Test func requestsSurviveTheURLRoundTrip() {
        TweaksStateMachineFuzz.check({ generator in
            let paths = (0..<(1 + generator.int(below: 4))).map { "/Users/me/File \(generator.int(below: 50)) \($0).txt" }
            let actions = FinderMenuAction.allCases
            let templates: [FinderFileTemplate?] = [nil, .text, .markdown, .rtf, .custom]
            return (0..<8).map { _ in
                FinderMenuRequest(action: actions[generator.int(below: actions.count)],
                                  paths: paths,
                                  template: templates[generator.int(below: templates.count)],
                                  id: "id-\(generator.int(below: 1000))")
            }
        }, { requests in
            for request in requests {
                guard let url = FinderMenuURL.make(request) else { return "could not build a URL for \(request)" }
                guard let parsed = FinderMenuURL.parse(url) else { return "could not parse \(url)" }
                if parsed != request { return "round trip changed \(request) into \(parsed)" }
            }
            return nil
        })
    }

    /// The new-folder request is its own action and travels the same URL the other actions do.
    @Test func newFolderRequestsSurviveTheURLRoundTrip() throws {
        #expect(FinderMenuAction.newFolder.rawValue == "new-folder")
        let request = FinderMenuRequest(action: .newFolder, paths: ["/Users/me/Desktop"], template: nil, id: "nf-1")
        let url = try #require(FinderMenuURL.make(request))
        #expect(url.absoluteString.contains("/new-folder"))
        #expect(FinderMenuURL.parse(url) == request)
    }

    /// The extension sends the folder the window shows, and the new folder is created inside it,
    /// never one level up; a request naming files lands next to them.
    @Test func newFolderLandsInTheFolderTheWindowShows() throws {
        let environment = FinderMenuRequestRules.Environment(
            exists: { _ in true }, isDirectory: { !$0.hasSuffix(".txt") }, isWritableDirectory: { _ in true })
        let window = FinderMenuRequest(action: .newFolder, paths: ["/Users/me/Desktop/Projects"], template: nil, id: "nf-2")
        #expect(try #require(FinderMenuRequestRules.validate(window, environment)).paths == ["/Users/me/Desktop/Projects"])
        let files = FinderMenuRequest(action: .newFolder, paths: ["/Users/me/Desktop/a.txt", "/Users/me/Desktop/b.txt"],
                                      template: nil, id: "nf-3")
        #expect(try #require(FinderMenuRequestRules.validate(files, environment)).paths == ["/Users/me/Desktop"])
    }

    /// Validation refuses a new-folder request whose paths are missing, relative, traversal, system
    /// locations, or whose folder holding the item cannot be written to.
    @Test func newFolderRequestsWithBadPathsAreRefused() {
        let permissive = FinderMenuRequestRules.Environment(
            exists: { _ in true }, isDirectory: { _ in true }, isWritableDirectory: { _ in true })
        // Validation standardizes first, so a traversal that lands back in a user's own folder is
        // accepted like every other action; these resolve somewhere no menu request may act.
        for paths in [[], ["relative/path"], ["/Users/me/../../../etc/passwd"], ["/Users/me/../../../System/Library"], ["/System/Library"]] {
            let request = FinderMenuRequest(action: .newFolder, paths: paths, template: nil, id: "probe")
            #expect(FinderMenuRequestRules.validate(request, permissive) == nil, "accepted \(paths)")
        }
        let readOnly = FinderMenuRequestRules.Environment(
            exists: { _ in true }, isDirectory: { _ in true }, isWritableDirectory: { _ in false })
        let folder = FinderMenuRequest(action: .newFolder, paths: ["/Users/me/Desktop/a.txt"], template: nil, id: "probe")
        #expect(FinderMenuRequestRules.validate(folder, readOnly) == nil)
    }

    /// Anything that is not the extension's own URL is ignored rather than guessed at.
    @Test func otherURLsAreNotRequests() {
        for text in ["https://example.com/finder/copy-path?path=/Users/me",
                     "machelper://elsewhere/copy-path?path=/Users/me",
                     "machelper://finder/unknown-action?path=/Users/me",
                     "file:///Users/me"] {
            let url = URL(string: text)
            #expect(url.flatMap(FinderMenuURL.parse) == nil, "parsed \(text)")
        }
    }
}
