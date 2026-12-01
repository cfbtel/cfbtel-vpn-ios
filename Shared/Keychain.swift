// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import Foundation
import Security

/// Office settings (with the private key) in the keychain, in an access group the app and its VPN extension share.
/// The VPN configuration keeps only a persistent reference to the item (`passwordReference`), like WireGuard.
enum Keychain {
    /// "<TEAMID>.com.cfbtel.vpn" — the team prefix comes from Info.plist (AppIdentifierPrefix).
    static var accessGroup: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty,
              !prefix.contains("$") else { return nil }
        return prefix + Shared.keychainService
    }

    /// Saves (or replaces) the office and returns the item's persistent reference.
    static func save(_ office: OfficeConfig) throws -> Data {
        let data = try JSONEncoder().encode(office)
        delete(id: office.id)
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Shared.keychainService,
            kSecAttrAccount as String: office.id,
            kSecAttrLabel as String: "CFBTEL VPN: \(office.office)",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
            kSecReturnPersistentRef as String: true,
        ]
        if let g = accessGroup { q[kSecAttrAccessGroup as String] = g }
        var ref: CFTypeRef?
        let status = SecItemAdd(q as CFDictionary, &ref)
        guard status == errSecSuccess, let r = ref as? Data else {
            throw NSError(domain: "CFBTELKeychain", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Couldn't save the office in the keychain (\(status))."])
        }
        return r
    }

    static func load(reference: Data) -> OfficeConfig? {
        let q: [String: Any] = [
            kSecValuePersistentRef as String: reference,
            kSecReturnData as String: true,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(OfficeConfig.self, from: data)
    }

    static func delete(id: String) {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Shared.keychainService,
            kSecAttrAccount as String: id,
        ]
        if let g = accessGroup { q[kSecAttrAccessGroup as String] = g }
        SecItemDelete(q as CFDictionary)
    }
}
