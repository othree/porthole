import Foundation
import GridSnap
import Security

/// Where the stream addresses are kept: a file only this user can read.
///
/// They used to be in the Keychain. The Keychain ties its permission to the app's code
/// signature, and this app is signed ad hoc, so every new build counted as a different app
/// and macOS asked for the login password again. An address can hold a camera's access
/// token, which is why the file is private to the user rather than part of the ordinary settings.
enum AddressFile {
    private static let url = AppFolder.url.appendingPathComponent("streams.json")

    /// Nil when the file does not exist yet.
    static func read() -> [String: String]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func write(_ addresses: [String: String]) {
        guard let data = try? JSONEncoder().encode(addresses) else { return }
        PrivateFile.write(data, to: url)
    }
}

/// A file in the app folder that only this user can read.
enum PrivateFile {
    /// Makes a folder, and the files in it, readable by this user only: for ones earlier versions wrote openly.
    static func tighten(_ folder: URL) {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path) else { return }
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent(name).path)
        }
    }

    static func write(_ data: Data, to url: URL) {
        let files = FileManager.default
        let folder = url.deletingLastPathComponent()
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Created private from the start, then replaced in one step.
        let temporary = folder.appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent)-\(UUID().uuidString)")
        guard files.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if (try? files.replaceItemAt(url, withItemAt: temporary)) == nil {
            try? files.removeItem(at: temporary)
        }
    }
}

/// Only used to bring over addresses saved by earlier versions.
enum Keychain {
    /// A build run outside the app bundle gets its own items, so tests never touch the real ones.
    private static let service = Bundle.main.bundleIdentifier ?? "local.porthole.dev"

    static func read(_ account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Removes every item the app stored, whatever its account.
    static func removeAll() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
    }

    /// Stores the value; an empty value removes the item.
    static func write(_ value: String, for account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        guard !value.isEmpty else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
