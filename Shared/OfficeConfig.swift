// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import Foundation

/// One office this phone connects to: what the staff VPN page sent for a finished sign-in, plus the private key made
/// on this phone. Kept in the keychain (shared by the app and its VPN extension), never in a file.
struct OfficeConfig: Codable, Equatable {
    var id: String
    var office: String
    var device: String
    var privateKey: String
    var publicKey: String
    var address: String
    var dns: [String]
    var mtu: Int
    var peerPublicKey: String
    var presharedKey: String
    var endpoint: String
    var allowedIPs: [String]
    var keepalive: Int

    var endpointHost: String {
        if endpoint.hasPrefix("["), let end = endpoint.firstIndex(of: "]") {
            return String(endpoint[endpoint.index(after: endpoint.startIndex)..<end])
        }
        return endpoint.split(separator: ":").first.map(String.init) ?? endpoint
    }

    var endpointPort: String {
        endpoint.split(separator: ":").last.map(String.init) ?? ""
    }
}

enum Shared {
    static let appGroup = "group.com.cfbtel.vpn"
    static let tunnelBundleID = "com.cfbtel.vpn.tunnel"
    static let keychainService = "com.cfbtel.vpn"

    /// Small shared log (VPN extension and app), for the Diagnostics report. Never holds keys.
    static var logURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?.appendingPathComponent("vpn.log")
    }

    static func log(_ who: String, _ message: String) {
        guard let url = logURL else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date()))  [\(who)] \(message)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
        // Keep the file small: the latest ~400 lines.
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let size = attrs[.size] as? Int, size > 200_000,
           let text = try? String(contentsOf: url, encoding: .utf8) {
            let kept = text.split(separator: "\n").suffix(400).joined(separator: "\n") + "\n"
            try? kept.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    static func recentLog(_ lines: Int = 400) -> [String] {
        guard let url = logURL, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(lines).map(String.init)
    }
}
