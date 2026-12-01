// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import SwiftUI

struct SpeedView: View {
    @EnvironmentObject var vpn: VpnStore
    @EnvironmentObject var ui: UIModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHead(title: "Speed test", sub: vpn.phase != .off
                    ? "How fast this iPhone's internet is right now, measured through your office (the VPN is on)."
                    : "How fast this iPhone's internet is right now.")
                CardBox {
                    VStack(spacing: 0) {
                        Text(big).font(.system(size: 62, weight: .semibold).monospacedDigit()).foregroundStyle(C.text)
                            .accessibilityLabel("\(big) megabits per second")
                        Text("Mbps").font(.system(size: 14)).foregroundStyle(C.text3)
                        Text(phaseText).font(.system(size: 16, weight: .medium)).foregroundStyle(C.text2).padding(.top, 8)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(C.tile)
                                Capsule().fill(C.cyan).frame(width: g.size.width * ui.speedFraction)
                                    .animation(.easeOut(duration: 0.2), value: ui.speedFraction)
                            }
                        }
                        .frame(height: 4).padding(.horizontal, 50).padding(.top, 12)
                    }
                    .frame(maxWidth: .infinity)
                    Group {
                        if ui.speedRunning {
                            BigButton(title: "Stop", kind: .slate) { ui.stopSpeed() }
                        } else {
                            BigButton(title: ui.speedResult == nil ? "Start test" : "Test again", kind: .cyan) { ui.startSpeed() }
                        }
                    }
                    .padding(.vertical, 16)
                    let r = ui.speedResult
                    Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                        GridRow {
                            result("Download", r.flatMap { $0.downMbps > 0 ? mbps($0.downMbps) + " Mbps" : nil }, C.down)
                            result("Upload", r.flatMap { $0.upMbps > 0 ? mbps($0.upMbps) + " Mbps" : nil }, C.up)
                        }
                        GridRow {
                            result("Ping", r.flatMap { $0.pingMs > 0 ? String(format: "%.0f ms", $0.pingMs) : nil }, C.text)
                            result("Jitter", r.flatMap { $0.pingMs > 0 ? String(format: "%.1f ms", $0.jitterMs) : nil }, C.text)
                        }
                    }
                    Text(meta).font(.system(size: 13)).foregroundStyle(ui.speedError == nil ? C.text3 : C.bad).padding(.top, 14)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 18)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
    }

    private var big: String {
        if ui.speedRunning && (ui.speedPhase == .download || ui.speedPhase == .upload) { return mbps(ui.speedLive) }
        if let r = ui.speedResult, ui.speedPhase == .done { return mbps(r.downMbps) }
        return "—"
    }

    private var phaseText: String {
        if ui.speedError != nil { return "Stopped" }
        switch ui.speedPhase {
        case .idle: return "Ready"
        case .latency: return "Measuring ping…"
        case .download: return "Download…"
        case .upload: return "Upload…"
        case .done: return "Done"
        }
    }

    private var meta: String {
        if let e = ui.speedError { return e }
        let note = "A test uses about 100–300 MB — on mobile data that counts toward your plan."
        if let r = ui.speedResult, !r.server.isEmpty {
            return "Measured on Cloudflare's network (\(r.server))" + (r.isp.isEmpty ? "" : " from \(r.isp)") + ". " + note
        }
        return "Measured on Cloudflare's network. " + note
    }

    private func mbps(_ v: Double) -> String { v >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v) }

    private func result(_ label: String, _ value: String?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(label)
            Text(value ?? "—").font(.system(size: 20, weight: .semibold).monospacedDigit()).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.bg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(C.line, lineWidth: 1))
    }
}

struct DiagView: View {
    @EnvironmentObject var vpn: VpnStore
    @EnvironmentObject var ui: UIModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHead(title: "Diagnostics", sub: sub, subFont: .system(size: 15))
                if ui.diagRunning {
                    BigButton(title: "Checking…", kind: .wait) {}
                } else {
                    BigButton(title: ui.diag == nil ? "Run the checks" : "Run the checks again", kind: .cyan) { ui.runDiag(vpn) }
                }
                if !ui.checks.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(ui.checks.enumerated()), id: \.element.id) { i, c in
                            if i == 0 || ui.checks[i - 1].group != c.group {
                                SectionLabel(c.group).padding(.leading, 2).padding(.top, 8)
                            }
                            checkRow(c)
                        }
                    }
                    .padding(.vertical, 14)
                }
                if ui.diag != nil && !ui.diagRunning { supportCard }
            }
            .padding(.horizontal, 22).padding(.vertical, 18)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var sub: String {
        if ui.diagRunning { return "Checking this iPhone, the internet and each office…" }
        if let d = ui.diag { return "\(d.problems) problem(s), \(d.warnings) warning(s). You can send this report to CFBTEL support below." }
        return "Checks this iPhone, the internet and each office, then lets you send the report to CFBTEL support."
    }

    private func checkRow(_ c: Check) -> some View {
        let (icon, tint): (String, Color) = {
            switch c.status {
            case .ok: return ("checkmark.circle", C.down)
            case .warn: return ("exclamationmark.triangle", C.wait)
            case .fail: return ("xmark.circle", C.bad)
            case .info: return ("info.circle", C.text3)
            }
        }()
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).font(.system(size: 17)).accessibilityLabel(c.status.rawValue)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(C.text)
                Text(c.detail).font(.system(size: 14)).foregroundStyle(C.text2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.card))
    }

    private var supportCard: some View {
        CardBox {
            SectionLabel("Send to CFBTEL support").padding(.bottom, 10)
            field("Your name", text: $ui.name).textContentType(.name)
            field("Your email", text: $ui.email).textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never)
            field("What isn't working? (optional)", text: $ui.message, axis: .vertical)
            VStack(spacing: 8) {
                if ui.sending { BigButton(title: "Sending…", kind: .wait, height: 44) {} } else { BigButton(title: "Send", kind: .cyan, height: 44) { ui.send() } }
                HStack(spacing: 8) {
                    BigButton(title: "Email instead", kind: .slate, height: 44) { ui.emailInstead() }
                    BigButton(title: "Copy report", kind: .slate, height: 44) { ui.copyReport() }
                }
            }
            .padding(.top, 6)
            if let s = ui.sendStatus {
                Text(s).font(.system(size: 14)).foregroundStyle(ui.sendOk ? C.down : C.bad).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func field(_ hint: String, text: Binding<String>, axis: Axis = .horizontal) -> some View {
        TextField("", text: text, prompt: Text(hint).foregroundColor(C.text3), axis: axis)
            .lineLimit(axis == .vertical ? 3...6 : 1...1)
            .foregroundStyle(C.text)
            .tint(C.cyan)
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(C.bg))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(C.line, lineWidth: 1))
            .padding(.bottom, 8)
    }
}

struct AboutView: View {
    @EnvironmentObject var ui: UIModel
    var body: some View {
        SheetFrame(title: "About CFBTEL VPN") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image("AppIconImage").resizable().frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading) {
                        Text("CFBTEL VPN \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").font(.headline).foregroundStyle(C.text)
                        Text("for iPhone and iPad").font(.subheadline).foregroundStyle(C.text3)
                    }
                }
                Text("Copyright © 2026 CFBTEL. All rights reserved.").foregroundStyle(C.text2)
                Button("Support: help@cfbtel.com") { ui.openMail(subject: "CFBTEL VPN for iPhone", body: "") }.foregroundStyle(C.link)
                Text("Uses WireGuard® technology. WireGuard is a registered trademark of Jason A. Donenfeld.").font(.footnote).foregroundStyle(C.text3)
                BigButton(title: "Open-source licenses", kind: .slate, height: 44) { ui.sheet = .licenses }.padding(.top, 8)
            }
        }
    }
}

struct LicensesView: View {
    var body: some View {
        SheetFrame(title: "Open-source licenses") {
            Text(Licenses.text).font(.system(size: 13)).foregroundStyle(C.text2).textSelection(.enabled)
        }
    }
}

struct OfficeDetailsView: View {
    let office: Office
    var body: some View {
        SheetFrame(title: office.name) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach([("Device name", office.device.isEmpty ? "—" : office.device), ("Office address", office.endpoint),
                         ("Your VPN address", office.address), ("Office DNS", office.dns.isEmpty ? "—" : office.dns.joined(separator: ", ")),
                         ("Goes through the VPN", office.allowedIPs.joined(separator: ", ")), ("This iPhone's VPN key", office.publicKey)], id: \.0) { k, v in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(k).font(.footnote).foregroundStyle(C.text3)
                        Text(v).foregroundStyle(C.text).textSelection(.enabled)
                    }
                }
            }
        }
    }
}

struct SheetFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView { content.padding(22).frame(maxWidth: .infinity, alignment: .leading) }
                .background(C.card.ignoresSafeArea())
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() }.foregroundStyle(C.cyan) } }
                .toolbarBackground(C.card, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .presentationDetents([.medium, .large])
    }
}
