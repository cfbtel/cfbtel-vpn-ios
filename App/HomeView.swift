// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import SwiftUI

struct HomeView: View {
    @EnvironmentObject var vpn: VpnStore
    @EnvironmentObject var ui: UIModel
    @State private var details = false
    @State private var menuFor: Office?
    @State private var confirmRemove: Office?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    head(now: ctx.date)
                    card(now: ctx.date)
                    SectionLabel("Your offices").padding(.top, 22).padding(.bottom, 8).padding(.leading, 2)
                    VStack(spacing: 6) { ForEach(vpn.offices) { officeRow($0) } }
                    addRow.padding(.top, 6)
                }
                .padding(.horizontal, 22).padding(.vertical, 18)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
        .confirmationDialog(menuFor?.name ?? "", isPresented: Binding(get: { menuFor != nil }, set: { if !$0 { menuFor = nil } }), titleVisibility: .visible, presenting: menuFor) { o in
            Button("Details") { ui.sheet = .office(o) }
            Button("Remove…", role: .destructive) { confirmRemove = o }
        }
        .alert("Remove \(confirmRemove?.name ?? "")?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }), presenting: confirmRemove) { o in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await vpn.remove(o.id) } }
        } message: { _ in
            Text("This iPhone forgets the office. To use it again, tap “Add an office (sign in)”. Your administrator can also remove the device in CFBTEL.")
        }
    }

    @ViewBuilder private func head(now: Date) -> some View {
        if let e = vpn.error {
            PageHead(title: "Not connected", sub: e, subColor: C.bad, subFont: .system(size: 15))
        } else {
            switch vpn.phase {
            case .on: PageHead(title: "Securely connected", sub: fmtTimer(now.timeIntervalSince(vpn.since ?? now)), dot: C.down, subColor: C.text2, subFont: .system(size: 19, weight: .medium).monospacedDigit())
            case .connecting: PageHead(title: "Connecting…", sub: "Waiting for \(vpn.active?.name ?? "the office") to answer", dot: C.wait)
            case .off: PageHead(title: "Not connected", sub: vpn.offices.isEmpty ? "Sign in to add your office" : "Choose an office and connect")
            }
        }
    }

    private func card(now: Date) -> some View {
        let office = vpn.active ?? vpn.selected
        return CardBox(border: vpn.phase == .on ? C.down.opacity(0.55) : C.line) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.tile).frame(width: 46, height: 46)
                    .overlay(Image(systemName: "server.rack").font(.system(size: 20, weight: .medium)).foregroundStyle(C.cyan))
                VStack(alignment: .leading, spacing: 1) {
                    Text(office?.name ?? "No office yet").font(.system(size: 18, weight: .semibold)).foregroundStyle(C.text).lineLimit(1)
                    Text(office?.endpointHost ?? "Your administrator gives you access").font(.system(size: 14)).foregroundStyle(C.text3).lineLimit(1)
                }
            }
            .padding(.bottom, 14)

            if vpn.busy || ui.signingIn {
                BigButton(title: "Please wait…", kind: .wait) {}
            } else if office == nil {
                BigButton(title: "Sign in to CFBTEL", kind: .cyan) { ui.signIn(vpn) }
            } else {
                switch vpn.phase {
                case .off: BigButton(title: "Connect", kind: .cyan) { vpn.connect(office!.id) }
                case .connecting: BigButton(title: "Cancel", kind: .slate) { vpn.disconnect() }
                case .on: BigButton(title: "Disconnect", kind: .slate) { vpn.disconnect() }
                }
            }

            HStack {
                SectionLabel("Traffic")
                Spacer()
                Button(details ? "Show graph" : "More details") { details.toggle() }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(C.link)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .overlay(Capsule().stroke(C.line, lineWidth: 1))
            }
            .padding(.top, 16).padding(.bottom, 6)

            // The graph and the details share the same height, so the card never changes size.
            ZStack {
                if details {
                    detailRows(now: now)
                } else {
                    TrafficGraph(samples: vpn.phase == .off ? [] : vpn.samples)
                    if vpn.phase == .off { Text("Connect to see live traffic").font(.system(size: 14)).foregroundStyle(C.text3) }
                }
            }
            .frame(height: 108)

            HStack(spacing: 4) {
                Image(systemName: "arrow.down").font(.system(size: 11, weight: .bold)).foregroundStyle(C.down)
                Text(fmtRate(vpn.downBps)).foregroundStyle(C.down).padding(.trailing, 10)
                Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(C.up)
                Text(fmtRate(vpn.upBps)).foregroundStyle(C.up)
                Spacer()
                Text(handshakeText(now)).font(.system(size: 13, weight: .regular)).foregroundStyle(C.text3)
            }
            .font(.system(size: 15, weight: .semibold).monospacedDigit())
            .padding(.top, 10)
        }
    }

    private func handshakeText(_ now: Date) -> String {
        if vpn.phase == .off { return "" }
        guard let h = vpn.handshake else { return "No answer yet" }
        return "Answered \(Diagnostics.ago(now.timeIntervalSince(h))) ago"
    }

    private func detailRows(now: Date) -> some View {
        let o = vpn.active ?? vpn.selected
        let off = vpn.phase == .off
        let rows: [(String, String)] = [
            ("Received in total", off ? "—" : Diagnostics.human(vpn.rx)),
            ("Sent in total", off ? "—" : Diagnostics.human(vpn.tx)),
            ("Connected for", off ? "—" : fmtTimer(now.timeIntervalSince(vpn.since ?? now))),
            ("Your VPN address", o?.address ?? "—"),
            ("Office address", o?.endpoint ?? "—"),
        ]
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                HStack {
                    Text(r.0).foregroundStyle(C.text3)
                    Spacer()
                    Text(r.1).foregroundStyle(C.text).lineLimit(1).textSelection(.enabled)
                }
                .font(.system(size: 14).monospacedDigit())
                .frame(maxHeight: .infinity)
                if i < rows.count - 1 { Rectangle().fill(C.line).frame(height: 1) }
            }
        }
    }

    private func officeRow(_ o: Office) -> some View {
        let isActive = vpn.activeID == o.id
        let selected = (vpn.selectedID ?? vpn.offices.first?.id) == o.id
        let dot: Color = isActive ? (vpn.phase == .on ? C.down : C.wait) : C.text3
        return HStack(spacing: 10) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(o.name).font(.system(size: 16, weight: .medium)).foregroundStyle(C.text).lineLimit(1)
            Spacer()
            if isActive && vpn.phase == .on {
                Button("Disconnect") { vpn.disconnect() }.foregroundStyle(C.down)
            } else if isActive {
                Text("Connecting…").foregroundStyle(C.wait)
            } else {
                Button("Connect") { vpn.connect(o.id) }.foregroundStyle(vpn.busy ? C.text3 : C.link).disabled(vpn.busy)
            }
            Button { menuFor = o } label: {
                Image(systemName: "ellipsis").foregroundStyle(C.text3).frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .accessibilityLabel("More for \(o.name)")
        }
        .font(.system(size: 15, weight: .medium))
        .padding(.leading, 14).padding(.trailing, 4)
        .frame(minHeight: 50)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? C.line : C.card, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { vpn.select(o.id) }
    }

    private var addRow: some View {
        Button { ui.signIn(vpn) } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                Text("Add an office (sign in)").font(.system(size: 15, weight: .medium))
                Spacer()
            }
            .foregroundStyle(C.link)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(C.line, style: StrokeStyle(lineWidth: 1, dash: [6, 4])))
            .contentShape(Rectangle())
        }
        .disabled(ui.signingIn)
    }
}

/// Live traffic of the last minute: download in green (filled), upload in orange.
struct TrafficGraph: View {
    let samples: [Sample]
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            for i in 1...3 {
                let y = h * CGFloat(i) / 4
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: w, y: y)) }, with: .color(C.line.opacity(0.55)), lineWidth: 1)
            }
            guard samples.count >= 2 else { return }
            let mx = max(samples.map { max($0.down, $0.up) }.max() ?? 0, 20_000) * 1.15
            let step = w / CGFloat(VpnStore.graphPoints - 1)
            let x0 = w - CGFloat(samples.count - 1) * step
            func y(_ v: Double) -> CGFloat { h - 2 - CGFloat(v / mx) * (h - 6) }
            var down = Path()
            for (i, s) in samples.enumerated() {
                let p = CGPoint(x: x0 + CGFloat(i) * step, y: y(s.down))
                i == 0 ? down.move(to: p) : down.addLine(to: p)
            }
            var fill = down
            fill.addLine(to: CGPoint(x: x0 + CGFloat(samples.count - 1) * step, y: h))
            fill.addLine(to: CGPoint(x: x0, y: h))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [C.down.opacity(0.32), C.down.opacity(0.02)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            ctx.stroke(down, with: .color(C.down), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            var up = Path()
            for (i, s) in samples.enumerated() {
                let p = CGPoint(x: x0 + CGFloat(i) * step, y: y(s.up))
                i == 0 ? up.move(to: p) : up.addLine(to: p)
            }
            ctx.stroke(up, with: .color(C.up), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            let last = CGPoint(x: w - 1, y: y(samples.last!.down))
            ctx.fill(Path(ellipseIn: CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)), with: .color(C.down))
        }
        .accessibilityLabel(samples.last.map { "Live traffic graph, down \(fmtRate($0.down)), up \(fmtRate($0.up))" } ?? "Live traffic graph")
    }
}
