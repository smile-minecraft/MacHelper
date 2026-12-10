import Foundation

/// What a new file starts with. The values are the ones stored in tweaks.json.
public enum FinderFileTemplate: String, CaseIterable, Codable, Sendable {
    case text, markdown, rtf, custom

    public var fileExtension: String {
        switch self {
        case .text: "txt"
        case .markdown: "md"
        case .rtf: "rtf"
        case .custom: ""
        }
    }

    /// The document a new file starts as. Text-like templates start empty on purpose: an empty file
    /// opens in whatever editor the person uses, without a placeholder they have to delete.
    public var contents: Data {
        switch self {
        case .rtf:
            // A minimal, valid RTF document so TextEdit opens it as rich text instead of asking.
            Data(#"{\rtf1\ansi\ansicpg1252\cocoartf2761\cocoatextscaling0{\fonttbl\f0\fswiss\fcharset0 Helvetica;}\f0\fs24 \par}"#
                .utf8)
        case .text, .markdown, .custom:
            Data()
        }
    }
}

/// Rules for the file the Finder tweak creates. Naming is pure so conflicts can be tested without
/// touching a disk.
public enum FinderNewFileRules {
    public static let defaultBaseName = "Untitled"
    /// The base name the first folder gets. "untitled folder" is all lowercase on purpose: it is
    /// what the option starts with, so it reads as a name the person chose rather than a default
    /// the app imposed, and the numbered form ("untitled folder 2") stays distinct from a file's.
    public static let defaultFolderBaseName = "untitled folder"
    /// Long enough for the digits of any realistic folder; stops a pathological folder from
    /// turning one keystroke into thousands of `lstat` calls.
    public static let uniqueAttempts = 1_000

    /// A name that is safe to create: no path separators (Finder shows them as "/" and ":"), no
    /// control characters, no leading dot (which would hide the file), and never empty.
    public static func sanitizedBaseName(_ raw: String) -> String {
        var name = raw.components(separatedBy: .controlCharacters).joined()
        name = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        // Trim before and after the cap: cutting at 120 can end the name in a space, and a trailing
        // space is a different name to the file system than to the person who typed it.
        name = trimmed(name)
        while name.hasPrefix(".") { name.removeFirst() }
        name = trimmed(name)
        guard !name.isEmpty else { return defaultBaseName }
        return trimmed(String(name.prefix(120)))
    }

    /// Control characters pass through `.whitespacesAndNewlines` only partly (a NUL is neither), so
    /// every character the file system and Finder treat as blank is trimmed here.
    private static func trimmed(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .controlCharacters)
    }

    /// "Untitled.txt", then "Untitled 2.txt", "Untitled 3.txt" … when the name is taken. The
    /// comparison is case-insensitive because the default volume is, and two names that only differ
    /// in case would collide the moment the file is created.
    public static func uniqueFileName(base: String, pathExtension: String, existing: Set<String>) -> String {
        let base = sanitizedBaseName(base)
        let taken = Set(existing.map { $0.lowercased() })
        let suffix = pathExtension.isEmpty ? "" : "." + pathExtension
        func candidate(_ number: Int) -> String {
            number == 1 ? base + suffix : "\(base) \(number)" + suffix
        }
        for number in 1...uniqueAttempts where !taken.contains(candidate(number).lowercased()) {
            return candidate(number)
        }
        return candidate(uniqueAttempts + 1)
    }

    /// The name of a new folder next to whatever is already there: "untitled folder", then
    /// "untitled folder 2" … No extension, because a folder has none, and the comparison stays
    /// case-insensitive for the same reason the file name's does.
    public static func uniqueFolderName(base: String, existing: Set<String>) -> String {
        uniqueFileName(base: base, pathExtension: "", existing: existing)
    }

    /// The extension the tweak creates: the template's own, or the one the person typed for a
    /// custom template. A leading dot and any path separator in the option are dropped.
    public static func fileExtension(template: FinderFileTemplate, customExtension: String) -> String {
        guard template == .custom else { return template.fileExtension }
        var cleaned = customExtension
            .components(separatedBy: .controlCharacters).joined()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: ":", with: "")
        // ".swift" is how people write an extension, "../evil" is how a typo tries to escape the
        // folder: both end up as a plain suffix after the dot. Trimming and stripping repeat until
        // neither changes the string, because trimming can uncover a leading dot (" .swift") and
        // stripping a dot can uncover a leading space (" . swift"). The result is what is actually
        // appended to the name: a suffix that still starts with a space would produce
        // "Untitled. swift", which macOS reads as a hidden extension with a leading space.
        var previous: String
        repeat {
            previous = cleaned
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        } while cleaned != previous
        return cleaned
    }
}
