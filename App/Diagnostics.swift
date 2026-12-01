// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import CryptoKit
import Foundation
import Network
import UIKit

enum CheckStatus: String { case ok = "OK", warn = "WARNING", fail = "PROBLEM", info = "INFO" }

struct Check: Identifiable, Equatable {
    let id = UUID()
    let group: String
    let name: String
    let status: CheckStatus
    let detail: String
}

/// One office as the checks see it. No private or preshared keys.
struct OfficeInfo {
    let office: Office
    let connected: Bool
    let state: String
    let handshakeAgo: TimeInterval? // nil = never
    let rx: String
    let tx: String
}

struct DiagResult {
    let checks: [Check]
    let report: String
    let problems: Int
    let warnings: Int
    let publicKeys: [String]
    let phone: String
    let deviceID: String
}

/// The CFBTEL VPN connection checks and the support report, the same as on Windows, Mac and Android.
/// (iOS doesn't let apps ping, so there are no ping checks.)
enum Diagnostics {
    static let me = "This iPhone"
    static let dnsName = "www.microsoft.com"
    static var app: String { "CFBTEL VPN \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") for iPhone" }

    struct DeviceInfo: Sendable { let phone: String; let deviceID: String; let os: String }

    @MainActor static func deviceInfo() -> DeviceInfo {
        DeviceInfo(phone: phone, deviceID: deviceID, os: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
    }

    @MainActor static var phone: String {
        var u = utsname()
        uname(&u)
        let model = withUnsafePointer(to: &u.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
        return "\(UIDevice.current.model) \(model) (\(Portal.deviceName))"
    }

    @MainActor static var deviceID: String {
        let v = UIDevice.current.identifierForVendor?.uuidString ?? "unknown"
        let sum = SHA256.hash(data: Data("cfbtel-vpn:\(v)".utf8)).map { String(format: "%02x", $0) }.joined()
        return "CFB-" + sum.prefix(12).uppercased()
    }

    static func human(_ n: UInt64) -> String {
        let d = Double(n)
        if d >= 1_073_741_824 { return String(format: "%.2f GB", d / 1_073_741_824) }
        if d >= 1_048_576 { return String(format: "%.1f MB", d / 1_048_576) }
        if d >= 1024 { return String(format: "%.1f KB", d / 1024) }
        return "\(n) B"
    }

    static func ago(_ t: TimeInterval) -> String {
        let s = Int(max(0, t))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    static func run(offices: [OfficeInfo], progress: @escaping @MainActor (Check) -> Void) async -> DiagResult {
        var out: [Check] = []
        func add(_ c: Check) async {
            out.append(c)
            await progress(c)
        }
        let base = Portal.base()

        switch await httpStatus("https://www.cloudflare.com/cdn-cgi/trace") {
        case .success(let code) where code < 500: await add(Check(group: me, name: "Internet (HTTPS)", status: .ok, detail: "Web pages open."))
        case .success(let code): await add(Check(group: me, name: "Internet (HTTPS)", status: .fail, detail: "Web pages answer with an error (HTTP \(code))."))
        case .failure(let e): await add(Check(group: me, name: "Internet (HTTPS)", status: .fail, detail: "Can't open a secure web page: \(short(e)). The internet connection itself is down or blocked — the VPN can't work until it's back."))
        }
        switch await lookup(dnsName) {
        case .success(let ip): await add(Check(group: me, name: "Name lookup (DNS)", status: .ok, detail: "\(dnsName) → \(ip)"))
        case .failure(let e): await add(Check(group: me, name: "Name lookup (DNS)", status: .fail, detail: "Can't look up \(dnsName): \(short(e))"))
        }
        switch await udpDNS("1.1.1.1") {
        case .success(let ms): await add(Check(group: me, name: "UDP traffic out", status: .ok, detail: "UDP works (\(ms) ms)."))
        case .failure(let e): await add(Check(group: me, name: "UDP traffic out", status: .fail, detail: "No answer over UDP from 1.1.1.1:53: \(short(e)). This network may block UDP, which the VPN needs. Try another network (e.g. mobile data instead of Wi-Fi)."))
        }
        if let base {
            switch await httpStatus(base + "/vpn") {
            case .success(let code) where code < 500: await add(Check(group: me, name: "CFBTEL VPN service", status: .ok, detail: "Reachable."))
            case .success(let code): await add(Check(group: me, name: "CFBTEL VPN service", status: .warn, detail: "The CFBTEL VPN page answers with an error (HTTP \(code))."))
            case .failure(let e): await add(Check(group: me, name: "CFBTEL VPN service", status: .warn, detail: "The CFBTEL VPN page doesn't answer: \(short(e))"))
            }
        } else {
            await add(Check(group: me, name: "CFBTEL VPN service", status: .warn, detail: "This copy of CFBTEL VPN doesn't know your company's VPN page."))
        }
        if offices.isEmpty {
            await add(Check(group: me, name: "Offices", status: .warn, detail: "No office is set up in CFBTEL VPN. Use “Add an office (sign in)” on the Home tab."))
        }
        let ifaces = interfaces()
        let dev = await deviceInfo()
        for o in offices { await checkOffice(o, base: base, ifaces: ifaces, add: add) }

        let problems = out.filter { $0.status == .fail }.count
        let warnings = out.filter { $0.status == .warn }.count
        return DiagResult(checks: out, report: report(offices: offices, checks: out, problems: problems, warnings: warnings, ifaces: ifaces, dev: dev),
                          problems: problems, warnings: warnings, publicKeys: offices.map(\.office.publicKey).filter { !$0.isEmpty },
                          phone: dev.phone, deviceID: dev.deviceID)
    }

    private static func checkOffice(_ o: OfficeInfo, base: String?, ifaces: [(String, String)], add: (Check) async -> Void) async {
        let g = o.office.name
        let host = o.office.endpointHost
        let port = String(o.office.endpoint.split(separator: ":").last ?? "")
        if host.isEmpty {
            await add(Check(group: g, name: "Office address", status: .fail, detail: "The connection has no valid office address."))
            return
        }
        if host.first?.isNumber == true || host.contains(":") {
            await add(Check(group: g, name: "Office address", status: .info, detail: "\(o.office.endpoint) (UDP)"))
        } else {
            switch await lookup(host) {
            case .success(let ip): await add(Check(group: g, name: "Office address", status: .ok, detail: "\(host) → \(ip), UDP port \(port)"))
            case .failure(let e): await add(Check(group: g, name: "Office address", status: .fail, detail: "Can't look up \(host): \(short(e))")); return
            }
        }
        if base != nil, !o.office.publicKey.isEmpty {
            do {
                let (code, s) = try await Portal.postJSON("/vpn/app/status", ["public_key": o.office.publicKey], timeout: 20)
                let msg = s["message"] as? String ?? ""
                func b(_ k: String) -> Bool { s[k] as? Bool ?? false }
                let listen = s["listen_port"] as? Int ?? 0
                if code == 404 || !b("device_active") {
                    await add(Check(group: g, name: "This device at the office", status: .fail, detail: msg.isEmpty ? "This device was removed from the VPN. Sign in again with “Add an office”, or ask your administrator for access." : msg))
                } else if code != 200 {
                    await add(Check(group: g, name: "Office firewall (checked by CFBTEL)", status: .warn, detail: "CFBTEL answered HTTP \(code)."))
                } else if !b("access_allowed") {
                    await add(Check(group: g, name: "This device at the office", status: .fail, detail: msg.isEmpty ? "You don't have access to this office any more. Ask your administrator." : msg))
                } else if !b("firewall_reachable") {
                    await add(Check(group: g, name: "Office firewall (checked by CFBTEL)", status: .warn, detail: msg.isEmpty ? "CFBTEL can't reach the office firewall right now. The office internet or firewall may be down." : msg))
                } else if !b("tunnel_found") || !b("tunnel_enabled") {
                    await add(Check(group: g, name: "Office firewall (checked by CFBTEL)", status: .fail, detail: msg.isEmpty ? "The VPN is not running on the office firewall." : msg))
                } else if !b("peer_present") {
                    await add(Check(group: g, name: "Office firewall (checked by CFBTEL)", status: .fail, detail: msg.isEmpty ? "The firewall doesn't know this device yet. It's added within 15 minutes; if it stays like this, contact support." : msg))
                } else if listen > 0, !port.isEmpty, String(listen) != port {
                    await add(Check(group: g, name: "Office firewall (checked by CFBTEL)", status: .warn, detail: "The firewall listens on UDP \(listen) but this device uses \(port). Sign in again to get the new settings."))
                } else {
                    await add(Check(group: g, name: "Office firewall (checked by CFBTEL)", status: .ok, detail: "The office firewall is up, the VPN is running and this device is allowed."))
                }
            } catch {
                await add(Check(group: g, name: "Office firewall (checked by CFBTEL)", status: .warn, detail: "Couldn't ask CFBTEL about the firewall: \(short(error))"))
            }
        }
        for c in clashes(o.office, ifaces) { await add(Check(group: g, name: "Address clash", status: .warn, detail: c)) }
        guard o.connected else {
            await add(Check(group: g, name: "Connection", status: .info, detail: "Not connected (\(o.state))."))
            return
        }
        if let ago = o.handshakeAgo {
            if ago > 180 {
                await add(Check(group: g, name: "Connection", status: .fail, detail: "No answer from the office firewall for \(Self.ago(ago)). UDP port \(port) may be blocked, or the office internet is down."))
            } else {
                await add(Check(group: g, name: "Connection", status: .ok, detail: "Office firewall answered \(Self.ago(ago)) ago. Received \(o.rx), sent \(o.tx)."))
            }
        } else {
            await add(Check(group: g, name: "Connection", status: .fail, detail: "Connected, but the office firewall never answered. UDP port \(port) may be blocked by this network, or the office firewall is down."))
        }
        if let d = o.office.dns.first(where: { $0.first?.isNumber == true }) {
            switch await udpDNS(d) {
            case .success: await add(Check(group: g, name: "Office DNS (\(d))", status: .ok, detail: "Name lookups through the office DNS work."))
            case .failure(let e): await add(Check(group: g, name: "Office DNS (\(d))", status: .warn, detail: "Name lookups through the office DNS fail: \(short(e))"))
            }
        }
    }

    // MARK: Network helpers

    static func httpStatus(_ url: String) async -> Swift.Result<Int, Error> {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: 10)
        r.httpMethod = "GET"
        do {
            let (_, resp) = try await URLSession.shared.data(for: r)
            return .success((resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            return .failure(error)
        }
    }

    static func lookup(_ name: String) async -> Swift.Result<String, Error> {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
                var res: UnsafeMutablePointer<addrinfo>?
                let rc = getaddrinfo(name, nil, &hints, &res)
                guard rc == 0, let first = res else {
                    cont.resume(returning: .failure(NSError(domain: "DNS", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: String(cString: gai_strerror(rc))])))
                    return
                }
                defer { freeaddrinfo(res) }
                var p: UnsafeMutablePointer<addrinfo>? = first
                var best: String?
                while let a = p {
                    var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(a.pointee.ai_addr, a.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let s = String(cString: buf)
                        if a.pointee.ai_family == AF_INET { best = s; break }
                        if best == nil { best = s }
                    }
                    p = a.pointee.ai_next
                }
                cont.resume(returning: best.map { .success($0) } ?? .failure(NSError(domain: "DNS", code: 0, userInfo: [NSLocalizedDescriptionKey: "no address"])))
            }
        }
    }

    /// One DNS question over UDP (Network framework); returns the time in ms.
    static func udpDNS(_ server: String) async -> Swift.Result<Int, Error> {
        let conn = NWConnection(host: NWEndpoint.Host(server), port: 53, using: .udp)
        let start = Date()
        let id = UInt16.random(in: 1...65000)
        var q = Data([UInt8(id >> 8), UInt8(id & 0xff), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0])
        for label in dnsName.split(separator: ".") { q.append(UInt8(label.utf8.count)); q.append(contentsOf: Array(label.utf8)) }
        q.append(contentsOf: [0, 0, 1, 0, 1])
        let result: Swift.Result<Int, Error> = await withCheckedContinuation { cont in
            let once = Once()
            conn.stateUpdateHandler = { state in
                if case .failed(let e) = state { once.run { cont.resume(returning: .failure(e)) } }
            }
            conn.start(queue: .global())
            conn.send(content: q, completion: .contentProcessed { e in
                if let e { once.run { cont.resume(returning: .failure(e)) } }
            })
            conn.receiveMessage { data, _, _, e in
                if let data, data.count >= 12, data[0] == UInt8(id >> 8), data[1] == UInt8(id & 0xff) {
                    once.run { cont.resume(returning: .success(Int(Date().timeIntervalSince(start) * 1000))) }
                } else {
                    once.run { cont.resume(returning: .failure(e ?? NSError(domain: "DNS", code: 0, userInfo: [NSLocalizedDescriptionKey: "bad answer"]))) }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                once.run { cont.resume(returning: .failure(NSError(domain: "DNS", code: 0, userInfo: [NSLocalizedDescriptionKey: "no answer within 4 seconds"]))) }
            }
        }
        conn.cancel()
        return result
    }

    private final class Once: @unchecked Sendable {
        private let l = NSLock()
        private var done = false
        func run(_ f: () -> Void) {
            l.lock(); defer { l.unlock() }
            if !done { done = true; f() }
        }
    }

    /// This iPhone's network interfaces with IPv4 addresses: (name, "a.b.c.d/len").
    static func interfaces() -> [(String, String)] {
        var out: [(String, String)] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            if let addr = i.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET), (Int32(i.pointee.ifa_flags) & IFF_UP) != 0,
               let mask = i.pointee.ifa_netmask {
                var a = [CChar](repeating: 0, count: Int(NI_MAXHOST)), m = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(addr, socklen_t(addr.pointee.sa_len), &a, socklen_t(a.count), nil, 0, NI_NUMERICHOST)
                getnameinfo(mask, socklen_t(mask.pointee.sa_len), &m, socklen_t(m.count), nil, 0, NI_NUMERICHOST)
                let bits = String(cString: m).split(separator: ".").compactMap { UInt8($0) }.reduce(0) { $0 + $1.nonzeroBitCount }
                let name = String(cString: i.pointee.ifa_name)
                if name != "lo0" { out.append((name, "\(String(cString: a))/\(bits)")) }
            }
            p = i.pointee.ifa_next
        }
        return out
    }

    static func ipv4(_ cidr: String) -> (UInt32, Int)? {
        let parts = cidr.split(separator: "/")
        let octets = parts[0].split(separator: ".").compactMap { UInt32($0) }
        guard octets.count == 4, octets.allSatisfy({ $0 < 256 }) else { return nil }
        let bits = parts.count > 1 ? Int(parts[1]) ?? 32 : 32
        guard (0...32).contains(bits) else { return nil }
        return (octets.reduce(0) { $0 << 8 | $1 }, bits)
    }

    static func overlaps(_ a: (UInt32, Int), _ b: (UInt32, Int)) -> Bool {
        let m = min(a.1, b.1)
        let mask: UInt32 = m == 0 ? 0 : ~UInt32(0) << UInt32(32 - m)
        return (a.0 & mask) == (b.0 & mask)
    }

    /// The office network can't be reached when this iPhone's own network uses the same addresses.
    static func clashes(_ o: Office, _ ifaces: [(String, String)]) -> [String] {
        let own = o.address.split(separator: ",").compactMap { ipv4(String($0).trimmingCharacters(in: .whitespaces)) }
        let office = o.allowedIPs.compactMap(ipv4).filter { (8...31).contains($0.1) }
        var out: [String] = []
        for (name, cidr) in ifaces where !name.hasPrefix("utun") {
            guard let net = ipv4(cidr), (8...30).contains(net.1), !own.contains(where: { overlaps($0, net) }) else { continue }
            if let hit = o.allowedIPs.first(where: { s in ipv4(s).map { (8...31).contains($0.1) && overlaps($0, net) } ?? false }), !office.isEmpty {
                out.append("This iPhone's network \(name) (\(cidr)) uses the same addresses as the office network \(hit). Office devices in that range can't be reached while on this network. Try mobile data or another Wi-Fi.")
            }
        }
        return out
    }

    private static func short(_ e: Error) -> String {
        let m = e.localizedDescription.replacingOccurrences(of: "\n", with: " ")
        return m.count > 140 ? String(m.prefix(140)) + "…" : m
    }

    static func report(offices: [OfficeInfo], checks: [Check], problems: Int, warnings: Int, ifaces: [(String, String)], dev: DeviceInfo) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        var s = "CFBTEL VPN diagnostic report\n"
        s += "Created:   \(f.string(from: Date()))\n"
        s += "App:       \(app)\n"
        s += "iOS:       \(dev.os)\n"
        s += "Phone:     \(dev.phone)\n"
        s += "Device ID: \(dev.deviceID)\n"
        s += "Result:    \(problems) problem(s), \(warnings) warning(s)\n\n== Offices ==\n"
        if offices.isEmpty { s += "(none)\n" }
        for o in offices {
            let x = o.office
            s += "- \(x.name): \(o.state)\n"
            s += "    VPN address: \(x.address)   Office: \(x.endpoint)   DNS: \(x.dns.joined(separator: ", "))\n"
            s += "    Routed: \(x.allowedIPs.joined(separator: ", "))\n"
            s += "    Device public key: \(x.publicKey)\n    Office public key: \(x.serverKey)\n"
            if o.connected {
                s += "    Last handshake: \(o.handshakeAgo.map { ago($0) + " ago" } ?? "never")   Received: \(o.rx)   Sent: \(o.tx)\n"
            }
        }
        s += "\n== Checks ==\n"
        var group = ""
        for c in checks {
            if c.group != group { group = c.group; s += "[\(group)]\n" }
            s += "  \(c.status.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) \(c.name): \(c.detail)\n"
        }
        s += "\n== Network ==\n"
        for (n, a) in ifaces { s += "- \(n) \(a)\n" }
        s += "\n== Log (latest) ==\n"
        for l in Shared.recentLog() { s += l + "\n" }
        return s
    }
}
