// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import SwiftUI
import UIKit

enum Tab: String, CaseIterable { case home = "Home", speed = "Speed test", diag = "Diagnostics" }

enum SheetKind: Identifiable {
    case about, licenses, office(Office)
    var id: String {
        switch self {
        case .about: return "about"
        case .licenses: return "licenses"
        case .office(let o): return "office-" + o.id
        }
    }
}

struct Toast: Equatable { let text: String; let ok: Bool }

/// Screen state shared by the tabs: sign-in, toasts, sheets, Speed test and Diagnostics.
@MainActor
final class UIModel: ObservableObject {
    @Published var tab: Tab = .home
    @Published var sheet: SheetKind?
    @Published var toast: Toast?
    @Published var signingIn = false

    // Speed test
    @Published var speedRunning = false
    @Published var speedPhase: SpeedTest.Phase = .idle
    @Published var speedFraction = 0.0
    @Published var speedLive = 0.0
    @Published var speedResult: SpeedTest.Result?
    @Published var speedError: String?
    private var speedTask: Task<Void, Never>?

    // Diagnostics
    @Published var diagRunning = false
    @Published var checks: [Check] = []
    @Published var diag: DiagResult?
    @Published var name = UserDefaults.standard.string(forKey: "support_name") ?? "" { didSet { UserDefaults.standard.set(name, forKey: "support_name") } }
    @Published var email = UserDefaults.standard.string(forKey: "support_email") ?? "" { didSet { UserDefaults.standard.set(email, forKey: "support_email") } }
    @Published var message = ""
    @Published var sending = false
    @Published var sendStatus: String?
    @Published var sendOk = false

    init() {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count, let t = Tab.allCases.first(where: { "\($0)" == args[i + 1] }) { tab = t }
    }

    func show(_ text: String, ok: Bool = false) {
        toast = Toast(text: text, ok: ok)
        let t = toast
        Task {
            try? await Task.sleep(nanoseconds: ok ? 3_500_000_000 : 6_000_000_000)
            if toast == t { toast = nil }
        }
    }

    func signIn(_ vpn: VpnStore) {
        guard !signingIn else { return }
        signingIn = true
        Task {
            defer { signingIn = false }
            do {
                let office = try await Portal.shared.signIn()
                try await vpn.add(office)
                show("\(office.office) added. Connecting…", ok: true)
                vpn.connect(office.id)
            } catch is CancellationError {
            } catch {
                Shared.log("app", "Sign in: \(error.localizedDescription)")
                show(error.localizedDescription)
            }
        }
    }

    func startSpeed() {
        guard !speedRunning else { return }
        speedRunning = true; speedError = nil; speedPhase = .latency; speedFraction = 0; speedLive = 0
        speedTask = Task {
            do {
                let r = try await SpeedTest().run { p in
                    Task { @MainActor in
                        self.speedPhase = p.phase; self.speedFraction = p.fraction; self.speedLive = p.mbps; self.speedResult = p.result
                    }
                }
                speedResult = r; speedPhase = .done; speedFraction = 1
                Shared.log("app", String(format: "Speed test: down %.1f Mbps, up %.1f Mbps, ping %.0f ms", r.downMbps, r.upMbps, r.pingMs))
            } catch is CancellationError {
                speedError = "Stopped."
            } catch {
                speedError = (error as? URLError)?.code == .cancelled ? "Stopped." : error.localizedDescription
            }
            speedRunning = false
        }
    }

    func stopSpeed() { speedTask?.cancel() }

    func runDiag(_ vpn: VpnStore) {
        guard !diagRunning else { return }
        diagRunning = true; checks = []; diag = nil; sendStatus = nil
        let now = Date()
        let infos = vpn.offices.map { o -> OfficeInfo in
            let active = vpn.activeID == o.id && vpn.phase != .off
            return OfficeInfo(office: o, connected: active, state: !active ? "off" : (vpn.phase == .on ? "connected" : "connecting"),
                              handshakeAgo: active ? vpn.handshake.map { now.timeIntervalSince($0) } : nil,
                              rx: Diagnostics.human(active ? vpn.rx : 0), tx: Diagnostics.human(active ? vpn.tx : 0))
        }
        Task {
            let r = await Diagnostics.run(offices: infos) { c in self.checks.append(c) }
            diag = r; checks = r.checks; diagRunning = false
            Shared.log("app", "Diagnostics: \(r.problems) problem(s), \(r.warnings) warning(s)")
        }
    }

    var subject: String { "CFBTEL VPN problem on \(diag?.phone ?? "iPhone")" }

    func send() {
        guard let r = diag else { return }
        let mail = email.trimmingCharacters(in: .whitespaces)
        guard mail.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil else {
            sendStatus = "Enter your email address so CFBTEL support can answer you."; sendOk = false; return
        }
        guard !r.publicKeys.isEmpty else {
            sendStatus = "This iPhone has no office set up yet, so CFBTEL can't receive the ticket. Tap “Email instead”."; sendOk = false; return
        }
        sending = true; sendStatus = nil
        let body: [String: Any] = [
            "public_keys": r.publicKeys, "device_id": r.deviceID, "computer": String(r.phone.prefix(64)), "app": String(Diagnostics.app.prefix(40)),
            "contact_name": name.trimmingCharacters(in: .whitespaces), "contact_email": mail, "subject": String(subject.prefix(150)),
            "message": message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(No message — see the diagnostic report.)" : message,
            "problems": r.problems, "warnings": r.warnings, "report": r.report,
        ]
        Task {
            do {
                let (code, j) = try await Portal.postJSON("/vpn/app/support", body, timeout: 45)
                guard code == 200, let ref = j["reference"] as? String else {
                    throw PortalError(message: (j["error"] as? String) ?? (j["message"] as? String) ?? "CFBTEL answered HTTP \(code)")
                }
                sendStatus = (j["emailed"] as? Bool ?? false) ? "Sent. Your ticket is \(ref); CFBTEL support will email you." : "Received as ticket \(ref). CFBTEL support will see it in CFBTEL."
                sendOk = true
                Shared.log("app", "Support ticket \(ref) sent")
            } catch {
                sendStatus = "Not sent: \(error.localizedDescription). Tap “Email instead”."; sendOk = false
            }
            sending = false
        }
    }

    func emailInstead() {
        guard let r = diag else { return }
        var body = message.isEmpty ? "" : message + "\n\n"
        body += "Name: \(name)\nEmail: \(email)\nPhone: \(r.phone)\nDevice ID: \(r.deviceID)\n\n" + r.report
        openMail(subject: subject, body: body)
    }

    func openMail(subject: String, body: String) {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = "help@cfbtel.com"
        c.queryItems = [URLQueryItem(name: "subject", value: subject)] + (body.isEmpty ? [] : [URLQueryItem(name: "body", value: String(body.prefix(60_000)))])
        if let u = c.url {
            UIApplication.shared.open(u) { ok in
                if !ok { Task { @MainActor in UIPasteboard.general.string = "help@cfbtel.com"; self.show("No email app is set up. Write to help@cfbtel.com (copied).") } }
            }
        }
    }

    func copyReport() {
        guard let r = diag else { return }
        UIPasteboard.general.string = r.report
        show("Report copied.", ok: true)
    }
}
