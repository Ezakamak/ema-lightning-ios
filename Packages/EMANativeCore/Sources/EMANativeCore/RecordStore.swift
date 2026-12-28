// SPDX-License-Identifier: Apache-2.0
import Foundation
#if canImport(Security)
import Security
#endif

/// A place for the few small records of the speech extension: the crash guard and the report. Never a text.
///
/// The App Group is not enough. iOS lets a speech extension read it, but on an iPhone it seems to refuse to write there (reported to Apple as
/// "File Write Access in App Group Container Denied Despite Proper Entitlements", forum thread 781915; the simulator allows it). The
/// extension therefore looks for the first place that really takes a record.
public struct RecordStore: Sendable {
    public let name: String
    public let read: @Sendable (_ record: String) -> Data?
    let write: @Sendable (_ data: Data, _ record: String) -> Bool
    public init(name: String, read: @escaping @Sendable (String) -> Data?, write: @escaping @Sendable (Data, String) -> Bool) {
        self.name = name; self.read = read; self.write = write
    }

    public static func folder(_ folder: URL, name: String) -> Self {
        Self(name: name, read: { try? Data(contentsOf: folder.appendingPathComponent($0)) },
             write: { data, record in (try? SharedFile.write(data, to: folder.appendingPathComponent(record))) != nil })
    }

    #if canImport(Security)
    /// The keychain that the members of an App Group share. It belongs to a system service and not to the files of the sandbox.
    public static func keychain(group: String) -> Self {
        @Sendable func item(_ record: String) -> [CFString: Any] {
            [kSecClass: kSecClassGenericPassword, kSecAttrAccessGroup: group, kSecAttrService: "net.ekatech.ema-lightning-ios.records", kSecAttrAccount: record]
        }
        return Self(name: "keychain", read: { record in
            var query = item(record), found: CFTypeRef?
            query[kSecReturnData] = true
            return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
        }, write: { data, record in
            // Readable before the first unlock would need the class "always", which no longer exists: until then EMA speaks anyway.
            let new: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            let status = SecItemUpdate(item(record) as CFDictionary, new as CFDictionary)
            guard status == errSecItemNotFound else { return status == errSecSuccess }
            return SecItemAdd(item(record).merging(new) { $1 } as CFDictionary, nil) == errSecSuccess
        })
    }
    #endif

    /// The first place that gives back what was written to it; nil = this process can keep nothing.
    public static func first(writable stores: [Self?]) -> Self? {
        stores.lazy.compactMap { $0 }.first { store in
            let mark = Data(UUID().uuidString.utf8), record = "write-check"
            return store.write(mark, record) && store.read(record) == mark
        }
    }
}
