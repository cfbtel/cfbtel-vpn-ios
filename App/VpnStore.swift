// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import Foundation
import NetworkExtension
import SwiftUI

enum Phase { case off, connecting, on }

struct Sample: Equatable { var down: Double; var up: Double }

/// One office as the screens see it (from its iOS VPN configuration; no keys).
struct Office: Identifiable, Equatable {
    let id: String
    var name: String
    var endpoint: String
    var address: String
    var dns: [String]
    var allowedIPs: [String]
    var device: String
    var publicKey: String
    var serverKey: String
    var endpointHost: String { endpoint.hasPrefix("[") ? String(endpoint.dropFirst().prefix { $0 != "]" }) : String(endpoint.split(separator: ":").first ?? "") }
}

/// Runs the offices: each is an iOS VPN configuration (NETunnelProviderManager) for CFBTEL VPN's packet tunnel
/// extension. iOS keeps one connected at a time, like CFBTEL VPN on Windows and Mac.
@MainActor
final class VpnStore: ObservableObject {
    @Published var offices: [Office] = []
    @Published var selectedID: String?
    @Published var activeID: String?
    @Published var phase: Phase = .off
    @Published var busy = false
    @Published var since: Date?
    @Published var rx: UInt64 = 0
    @Published var tx: UInt64 = 0
    @Published var handshake: Date?
    @Published var downBps: Double = 0
    @Published var upBps: Double = 0
    @Published var samples: [Sample] = []
    @Published var error: String?

    static let graphPoints = 60
    private var managers: [String: NETunnelProviderManager] = [:]
    private var statusObserver: NSObjectProtocol?
    private var poller: Task<Void, Never>?
    private var last: (rx: UInt64, tx: UInt64, at: Date)?
    let demo = ProcessInfo.processInfo.arguments.contains("-demo")

    var selected: Office? { offices.first { $0.id == selectedID } ?? offices.first }
    var active: Office? { offices.first { $0.id == activeID } }

    init() {
        if demo { loadDemo(); return }
        selectedID = UserDefaults.standard.string(forKey: "selected")
        statusObserver = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        Task { await reload() }
    }

    func reload() async {
        guard !demo else { return }
        let all = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
        var list: [Office] = []
        var map: [String: NETunnelProviderManager] = [:]
        for m in all {
            guard let p = m.protocolConfiguration as? NETunnelProviderProtocol, p.providerBundleIdentifier == Shared.tunnelBundleID,
                  let c = p.providerConfiguration, let id = c["id"] as? String else { continue }
            map[id] = m
            list.append(Office(
                id: id,
                name: m.localizedDescription ?? (c["office"] as? String ?? "Office"),
                endpoint: c["endpoint"] as? String ?? p.serverAddress ?? "",
                address: c["address"] as? String ?? "",
                dns: c["dns"] as? [String] ?? [],
                allowedIPs: c["allowed"] as? [String] ?? [],
                device: c["device"] as? String ?? "",
                publicKey: c["publicKey"] as? String ?? "",
                serverKey: c["serverKey"] as? String ?? ""))
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        managers = map
        offices = list
        if selectedID == nil || !list.contains(where: { $0.id == selectedID }) { selectedID = list.first?.id }
        refreshStatus()
    }

    func select(_ id: String) {
        selectedID = id
        UserDefaults.standard.set(id, forKey: "selected")
    }

    /// Adds a signed-in office as an iOS VPN configuration (iOS asks the person to allow it the first time).
    func add(_ o: OfficeConfig) async throws {
        let ref = try Keychain.save(o)
        let p = NETunnelProviderProtocol()
        p.providerBundleIdentifier = Shared.tunnelBundleID
        p.serverAddress = o.endpoint
        p.passwordReference = ref
        p.providerConfiguration = [
            "id": o.id, "office": o.office, "device": o.device, "endpoint": o.endpoint, "address": o.address,
            "dns": o.dns, "allowed": o.allowedIPs, "publicKey": o.publicKey, "serverKey": o.peerPublicKey,
        ]
        let m = NETunnelProviderManager()
        m.localizedDescription = uniqueName(o.office)
        m.protocolConfiguration = p
        m.isEnabled = true
        do {
            try await m.saveToPreferences()
            try await m.loadFromPreferences()
        } catch {
            Keychain.delete(id: o.id)
            throw NSError(domain: "CFBTELVPN", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "iOS didn't add the VPN. When iOS asks “CFBTEL VPN Would Like to Add VPN Configurations”, tap Allow. (\(error.localizedDescription))"])
        }
        Shared.log("app", "Added office \(o.office)")
        select(o.id)
        await reload()
    }

    private func uniqueName(_ want: String) -> String {
        let name = want.trimmingCharacters(in: .whitespaces).isEmpty ? "CFBTEL office" : want
        let taken = Set(offices.map { $0.name.lowercased() })
        if !taken.contains(name.lowercased()) { return name }
        var i = 2
        while taken.contains("\(name) (\(i))".lowercased()) { i += 1 }
        return "\(name) (\(i))"
    }

    func connect(_ id: String) {
        error = nil
        if demo { demoConnect(id); return }
        guard let m = managers[id] else { return }
        busy = true
        select(id)
        Task {
            do {
                if !m.isEnabled {
                    m.isEnabled = true
                    try await m.saveToPreferences()
                    try await m.loadFromPreferences()
                }
                // Another office connected? iOS runs one VPN at a time: stop it first.
                for (other, om) in managers where other != id && om.connection.status != .disconnected && om.connection.status != .invalid {
                    om.connection.stopVPNTunnel()
                }
                try m.connection.startVPNTunnel()
                Shared.log("app", "Connecting to \(m.localizedDescription ?? id)")
            } catch {
                self.error = "The VPN couldn't start: \(error.localizedDescription)"
                Shared.log("app", "Connect failed: \(error.localizedDescription)")
            }
            busy = false
            refreshStatus()
        }
    }

    func disconnect() {
        if demo { phase = .off; activeID = nil; samples = []; return }
        for m in managers.values where m.connection.status != .disconnected { m.connection.stopVPNTunnel() }
        Shared.log("app", "Disconnected")
    }

    func remove(_ id: String) async {
        if demo { offices.removeAll { $0.id == id }; return }
        guard let m = managers[id] else { return }
        if m.connection.status != .disconnected { m.connection.stopVPNTunnel() }
        try? await m.removeFromPreferences()
        Keychain.delete(id: id)
        Shared.log("app", "Removed office \(m.localizedDescription ?? id)")
        await reload()
    }

    private func refreshStatus() {
        var nowActive: String?
        var newPhase = Phase.off
        for (id, m) in managers {
            switch m.connection.status {
            case .connected: nowActive = id; newPhase = .on
            case .connecting, .reasserting: if newPhase != .on { nowActive = id; newPhase = .connecting }
            default: break
            }
        }
        if nowActive != activeID || newPhase != phase {
            if newPhase == .off { since = nil; samples = []; rx = 0; tx = 0; handshake = nil; downBps = 0; upBps = 0; last = nil }
            if newPhase == .on, let id = nowActive { since = managers[id]?.connection.connectedDate ?? Date() }
            activeID = nowActive
            phase = newPhase
        }
        if newPhase == .on { startPolling() } else { poller?.cancel(); poller = nil }
    }

    private func startPolling() {
        guard poller == nil else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func poll() async {
        guard let id = activeID, let session = managers[id]?.connection as? NETunnelProviderSession else { return }
        let text: String? = await withCheckedContinuation { cont in
            do {
                try session.sendProviderMessage(Data([0])) { data in cont.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) }) }
            } catch {
                cont.resume(returning: nil)
            }
        }
        guard let text else { return }
        let s = Self.parseRuntime(text)
        let now = Date()
        if let l = last {
            let secs = now.timeIntervalSince(l.at)
            if secs > 0 {
                downBps = Double(s.rx >= l.rx ? s.rx - l.rx : 0) / secs
                upBps = Double(s.tx >= l.tx ? s.tx - l.tx : 0) / secs
            }
        }
        last = (s.rx, s.tx, now)
        rx = s.rx; tx = s.tx; handshake = s.handshake
        samples = Array((samples + [Sample(down: downBps, up: upBps)]).suffix(Self.graphPoints))
    }

    /// WireGuard's runtime settings ("rx_bytes=…", "last_handshake_time_sec=…").
    nonisolated static func parseRuntime(_ text: String) -> (rx: UInt64, tx: UInt64, handshake: Date?) {
        var rx: UInt64 = 0, tx: UInt64 = 0, hs: TimeInterval = 0
        for line in text.split(separator: "\n") {
            let kv = line.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "rx_bytes": rx += UInt64(kv[1]) ?? 0
            case "tx_bytes": tx += UInt64(kv[1]) ?? 0
            case "last_handshake_time_sec": hs = max(hs, TimeInterval(kv[1]) ?? 0)
            default: break
            }
        }
        return (rx, tx, hs > 0 ? Date(timeIntervalSince1970: hs) : nil)
    }

    // MARK: Demo (simulator screenshots: launch with -demo)

    private func loadDemo() {
        offices = [
            Office(id: "d1", name: "CFBTEL HQ", endpoint: "vpn.example.com:51820", address: "10.0.70.9/32", dns: ["10.0.0.1"],
                   allowedIPs: ["0.0.0.0/0"], device: "iPhone", publicKey: "demo", serverKey: "demo"),
            Office(id: "d2", name: "Branch office", endpoint: "branch.example.com:51820", address: "10.0.71.4/32", dns: ["10.1.0.1"],
                   allowedIPs: ["10.1.0.0/16"], device: "iPhone", publicKey: "demo", serverKey: "demo"),
        ]
        selectedID = "d1"
        if ProcessInfo.processInfo.arguments.contains("-connected") { demoConnect("d1") }
    }

    private func demoConnect(_ id: String) {
        activeID = id
        phase = .on
        since = Date().addingTimeInterval(-754)
        handshake = Date().addingTimeInterval(-12)
        rx = 48_300_000; tx = 6_100_000
        samples = (0..<Self.graphPoints).map { i in
            let t = Double(i)
            return Sample(down: 380_000 + 260_000 * sin(t / 5) + Double((i * 37) % 90) * 1500, up: 60_000 + 40_000 * cos(t / 7))
        }
        downBps = samples.last?.down ?? 0
        upBps = samples.last?.up ?? 0
    }
}
