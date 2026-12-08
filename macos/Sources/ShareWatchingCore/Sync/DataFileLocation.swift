// SPDX-License-Identifier: Apache-2.0
// Where this device keeps its data file: a file in a synced folder, or on a WebDAV server.
// Remembered next to data.json (sync-location.json), not synced. No passwords in here.
import Foundation

public enum DataFileLocation: Sendable, Equatable {
    case folder(URL)
    case webdav(WebDAVAccount)

    public var label: String {
        switch self {
        case .folder(let u): FolderTransport(url: u).label
        case .webdav(let a): a.label
        }
    }

    /// The transport to reach it; `secrets` holds WebDAV passwords.
    public func transport(secrets: any SecretStore) -> any DataFileTransport {
        switch self {
        case .folder(let u): FolderTransport(url: u)
        case .webdav(let a): WebDAVTransport(account: a, secrets: secrets)
        }
    }

    static let fileName = "sync-location.json"
    /// Before WebDAV: just the file's path.
    static let legacyFileName = "sync-location.txt"

    /// What is remembered in `folder`, the old plain-path file included; nil when not syncing.
    public static func load(from folder: URL) -> DataFileLocation? {
        if let d = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
           let s = try? JSONDecoder().decode(Stored.self, from: d) {
            return s.location
        }
        if let path = try? String(contentsOf: folder.appendingPathComponent(legacyFileName), encoding: .utf8) {
            let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty { return .folder(URL(fileURLWithPath: p)) }
        }
        return nil
    }

    /// Remembers `location` in `folder` (nil: forgets it).
    public static func save(_ location: DataFileLocation?, in folder: URL) throws {
        let url = folder.appendingPathComponent(fileName)
        if let location {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(Stored(location)).write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(legacyFileName))
    }

    /// {"kind":"folder","path":"…"} or {"kind":"webdav","webdav":{…}}
    struct Stored: Codable {
        var kind: String
        var path: String?
        var webdav: WebDAVAccount?

        init(_ l: DataFileLocation) {
            switch l {
            case .folder(let u): kind = "folder"; path = u.path
            case .webdav(let a): kind = "webdav"; webdav = a
            }
        }

        var location: DataFileLocation? {
            switch kind {
            case "folder": path.map { .folder(URL(fileURLWithPath: $0)) }
            case "webdav": webdav.map { .webdav($0) }
            default: nil
            }
        }
    }
}
