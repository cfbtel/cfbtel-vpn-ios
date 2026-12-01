// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import SwiftUI

@main
struct CFBTELVPNApp: App {
    @StateObject private var vpn = VpnStore()
    @StateObject private var ui = UIModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(vpn)
                .environmentObject(ui)
                .preferredColorScheme(.dark)
                .tint(C.cyan)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var vpn: VpnStore
    @EnvironmentObject var ui: UIModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .bottom) {
            C.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                Image("Wordmark").resizable().scaledToFit().frame(height: 24).padding(.top, 10).padding(.bottom, 14)
                    .accessibilityLabel("CFBTEL")
                tabs
                Group {
                    switch ui.tab {
                    case .home: HomeView()
                    case .speed: SpeedView()
                    case .diag: DiagView()
                    }
                }
                .frame(maxHeight: .infinity)
                footer
            }
            if let t = ui.toast {
                Text(t.text)
                    .font(.system(size: 15))
                    .foregroundStyle(t.ok ? Color(hex: 0xD5FBEF) : Color(hex: 0xFFD9D9))
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.ok ? Color(hex: 0x12362F) : Color(hex: 0x3A1F2B)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke((t.ok ? C.down : C.bad).opacity(0.5), lineWidth: 1))
                    .padding(.horizontal, 18).padding(.bottom, 56)
                    .transition(.opacity)
                    .onTapGesture { ui.toast = nil }
            }
        }
        .animation(.easeOut(duration: 0.2), value: ui.toast)
        .sheet(item: $ui.sheet) { kind in
            switch kind {
            case .about: AboutView()
            case .licenses: LicensesView()
            case .office(let o): OfficeDetailsView(office: o)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await vpn.reload() } }
        }
        .onOpenURL { _ in } // cfbtelvpn://signin is handled by the sign-in sheet itself
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { ui.tab = t } label: {
                    Text(t.rawValue)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ui.tab == t ? C.text : C.text3)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(ui.tab == t ? C.tile : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(ui.tab == t ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(C.line, lineWidth: 1))
        .padding(.horizontal, 22)
        .frame(maxWidth: 560)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").foregroundStyle(C.text3)
            Text("·").foregroundStyle(C.text3.opacity(0.6))
            Button("Help") { ui.openMail(subject: "CFBTEL VPN for iPhone", body: "") }.foregroundStyle(C.link)
            Text("·").foregroundStyle(C.text3.opacity(0.6))
            Button("About") { ui.sheet = .about }.foregroundStyle(C.link)
        }
        .font(.system(size: 14, weight: .medium))
        .frame(maxWidth: .infinity, minHeight: 44)
        .overlay(Rectangle().fill(C.line).frame(height: 1), alignment: .top)
    }
}
