// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosDomain

/// Decides which photos of the index are in the view the user chose, "My Photos" or "All Photos" (SPEC §23): as SQL
/// for the queries (`condition(table:)`) and for a single photo (`contains(path:mountType:)`). Both are the same rule.
///
/// "All Photos" is the whole index: a shared folder is only indexed when the user wants it in the Library. "My Photos" is
///
/// - without a personal folder: what is on the user's own storage and not in a folder shared with them;
/// - with personal folders: what is in them, except folders shared with the user further down, which are only the user's
///   when they were chosen themselves. The top folder stands for everything on the user's own storage.
///
/// Paths are compared byte by byte, as the server does: "/Ann" is neither "/Anna" nor "/ann".
public struct LibraryScopeFilter: Codable, Hashable, Sendable {
    public var scope: LibraryScope
    /// The folders of "My Photos"; empty: everything on the user's own storage.
    public var personalFolders: [String]
    /// The folders shared with the user that are in the index.
    public var partnerFolders: [String]

    /// Everything in the index.
    public static let all = LibraryScopeFilter(scope: .all)

    public init(scope: LibraryScope, personalFolders: [String] = [], partnerFolders: [String] = []) {
        self.scope = scope
        self.personalFolders = Self.normalized(personalFolders)
        self.partnerFolders = Self.normalized(partnerFolders).filter { $0 != "/" }
    }

    /// The condition on the rows of `media` (or its alias `table`), nil when every row is in the view.
    public func condition(table: String = "media") -> (sql: String, arguments: StatementArguments)? {
        var arguments: StatementArguments = []
        let sql = condition(table: table) { folder in
            arguments += [folder]
            return "?"
        }
        return sql.map { ($0, arguments) }
    }

    /// The same condition with the folders written into it, for queries that put it between conditions of their own.
    func literalCondition(table: String = "media") -> String? {
        condition(table: table) { folder in "'" + folder.replacingOccurrences(of: "'", with: "''") + "'" }
    }

    /// - Parameter bind: gives the SQL that stands for a text; called in the order the texts are in the condition.
    private func condition(table: String, bind: (String) -> String) -> String? {
        guard scope == .mine else { return nil }
        let parts = rules.map { rule -> String in
            var terms: [String] = []
            if let folder = rule.folder {
                terms.append(Self.below(folder, table: table, bind: bind))
            } else {
                terms.append("\(table).mountType = ''")
            }
            for folder in rule.except { terms.append("NOT " + Self.below(folder, table: table, bind: bind)) }
            return terms.count == 1 ? terms[0] : "(" + terms.joined(separator: " AND ") + ")"
        }
        return parts.count == 1 ? parts[0] : "(" + parts.joined(separator: " OR ") + ")"
    }

    /// Whether a photo is in the view. A photo that is only on this device (`mountType` "device") is the user's own.
    public func contains(path: String, mountType: String) -> Bool {
        guard scope == .mine, mountType != Self.deviceMountType else { return true }
        return rules.contains { rule in
            guard rule.folder.map({ Self.isBelow(path, $0) }) ?? mountType.isEmpty else { return false }
            return !rule.except.contains { Self.isBelow(path, $0) }
        }
    }

    /// `mountType` of the photos that are only on this device (`DeviceTimeline.mountType`).
    static let deviceMountType = "device"

    // MARK: The rule

    /// The photos below `folder` (nil: on the user's own storage), without the ones below `except`. A photo is the user's
    /// when one of the rules has it.
    private struct Rule {
        var folder: String?
        var except: [String]
    }

    private var rules: [Rule] {
        guard !personalFolders.isEmpty else { return [Rule(folder: nil, except: partnerFolders)] }
        return personalFolders.map { folder in
            guard folder != "/" else { return Rule(folder: nil, except: partnerFolders) }
            return Rule(folder: folder, except: partnerFolders.filter { Self.isBelow($0, folder) })
        }
    }

    // MARK: Paths

    /// Without a slash at the end, each once, in a fixed order (two filters with the same folders are equal).
    static func normalized(_ folders: [String]) -> [String] {
        var seen = Set<String>()
        return folders.compactMap { folder -> String? in
            guard folder.hasPrefix("/") else { return nil }
            var folder = folder
            while folder.count > 1 && folder.hasSuffix("/") { folder.removeLast() }
            return seen.insert(folder).inserted ? folder : nil
        }
        .sorted()
    }

    /// `path` is inside `folder` (not the folder itself), compared as UTF-8.
    static func isBelow(_ path: String, _ folder: String) -> Bool {
        path.utf8.starts(with: (folder + "/").utf8)
    }

    /// The same as SQL: a range of the path, which unlike `LIKE` tells upper from lower case, needs no escaping of
    /// `%` and `_`, and can use an index. "0" is the character after "/".
    static func below(_ folder: String, table: String, bind: (String) -> String) -> String {
        let first = bind(folder + "/")
        return "(\(table).path >= \(first) AND \(table).path < \(bind(folder + "0")))"
    }
}
