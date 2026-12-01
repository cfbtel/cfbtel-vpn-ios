// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import Foundation
import Network
import NetworkExtension
import WireGuardKit

/// The VPN itself: WireGuard (wireguard-go through WireGuardKit) inside iOS's packet tunnel extension.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private lazy var adapter = WireGuardAdapter(with: self) { level, message in
        if level == .error { Shared.log("tunnel", message) }
    }

    enum TunnelError: LocalizedError {
        case noSettings, badSettings(String)
        var errorDescription: String? {
            switch self {
            case .noSettings: return "This office's settings are missing on this iPhone. Sign in again with “Add an office”."
            case .badSettings(let what): return "This office's settings can't be used (\(what)). Sign in again with “Add an office”."
            }
        }
    }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        guard let proto = protocolConfiguration as? NETunnelProviderProtocol, let ref = proto.passwordReference,
              let office = Keychain.load(reference: ref) else {
            Shared.log("tunnel", "Start failed: settings missing")
            completionHandler(TunnelError.noSettings)
            return
        }
        let config: TunnelConfiguration
        do {
            config = try Self.tunnelConfiguration(office)
        } catch {
            Shared.log("tunnel", "Start failed: \(error.localizedDescription)")
            completionHandler(error)
            return
        }
        Shared.log("tunnel", "Connecting to \(office.office) (\(office.endpoint))" + (options == nil ? " — started by iOS" : ""))
        adapter.start(tunnelConfiguration: config) { error in
            if let error {
                Shared.log("tunnel", "Start failed: \(error)")
                completionHandler(error)
            } else {
                Shared.log("tunnel", "Tunnel up on \(self.adapter.interfaceName ?? "utun")")
                completionHandler(nil)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        Shared.log("tunnel", "Stopping (reason \(reason.rawValue))")
        adapter.stop { _ in completionHandler() }
    }

    /// The app asks for the live counters: answer with WireGuard's runtime settings (no private key: it is removed).
    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
        guard let completionHandler else { return }
        adapter.getRuntimeConfiguration { text in
            let safe = text?.split(separator: "\n").filter { !$0.hasPrefix("private_key=") && !$0.hasPrefix("preshared_key=") }.joined(separator: "\n")
            completionHandler(safe.map { Data($0.utf8) })
        }
    }

    static func tunnelConfiguration(_ o: OfficeConfig) throws -> TunnelConfiguration {
        guard let key = PrivateKey(base64Key: o.privateKey) else { throw TunnelError.badSettings("device key") }
        var iface = InterfaceConfiguration(privateKey: key)
        iface.addresses = o.address.split(separator: ",").compactMap { IPAddressRange(from: $0.trimmingCharacters(in: .whitespaces)) }
        guard !iface.addresses.isEmpty else { throw TunnelError.badSettings("address") }
        iface.dns = o.dns.compactMap { DNSServer(from: $0) }
        if o.mtu > 0 { iface.mtu = UInt16(clamping: o.mtu) }
        guard let peerKey = PublicKey(base64Key: o.peerPublicKey) else { throw TunnelError.badSettings("office key") }
        var peer = PeerConfiguration(publicKey: peerKey)
        if !o.presharedKey.isEmpty { peer.preSharedKey = PreSharedKey(base64Key: o.presharedKey) }
        peer.allowedIPs = o.allowedIPs.compactMap { IPAddressRange(from: $0) }
        guard let endpoint = Endpoint(from: o.endpoint) else { throw TunnelError.badSettings("office address") }
        peer.endpoint = endpoint
        if o.keepalive > 0 { peer.persistentKeepAlive = UInt16(clamping: o.keepalive) }
        return TunnelConfiguration(name: o.office, interface: iface, peers: [peer])
    }
}
