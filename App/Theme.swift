// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import SwiftUI

/// CFBTEL VPN colours: the same as the Windows, Mac and Android apps (navy #0E2238, cyan #33C5F3).
enum C {
    static let bg = Color(hex: 0x0E2238)
    static let card = Color(hex: 0x132C47)
    static let tile = Color(hex: 0x1E3A5C)
    static let line = Color(hex: 0x24405F)
    static let text = Color.white
    static let text2 = Color(hex: 0xA9C1DA)
    static let text3 = Color(hex: 0x8FA9C4)
    static let link = Color(hex: 0x7FD8F7)
    static let cyan = Color(hex: 0x33C5F3)
    static let cyanHi = Color(hex: 0x5CD3F7)
    static let down = Color(hex: 0x2FD3A0)
    static let up = Color(hex: 0xF5A524)
    static let wait = Color(hex: 0xF5C54A)
    static let bad = Color(hex: 0xFF7A7A)
    static let slate = Color(hex: 0x3B4D6B)
    static let slateHi = Color(hex: 0x475B7C)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

enum BtnKind { case cyan, slate, wait }

/// The big full-width button of the other CFBTEL VPN apps.
struct BigButton: View {
    let title: String
    let kind: BtnKind
    var height: CGFloat = 50
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: height < 44 ? 15 : 17, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(BigButtonStyle(kind: kind))
        .disabled(kind == .wait)
    }
}

struct BigButtonStyle: ButtonStyle {
    let kind: BtnKind
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .foregroundStyle(kind == .cyan ? C.bg : (kind == .wait ? C.text3 : C.text))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(
                kind == .wait ? C.tile : kind == .cyan ? (pressed ? C.cyanHi : C.cyan) : (pressed ? C.slateHi : C.slate)))
            .scaleEffect(pressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: pressed)
    }
}

struct CardBox<Content: View>: View {
    var border: Color = C.line
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(C.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(border, lineWidth: 1))
            .shadow(color: Color(hex: 0x030C18).opacity(0.35), radius: 9, y: 6)
    }
}

struct SectionLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(C.text3).kerning(0.2)
    }
}

struct PageHead: View {
    let title: String
    let sub: String
    var dot: Color?
    var subColor: Color = C.text3
    var subFont: Font = .system(size: 15)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if let dot {
                    Circle().fill(dot).frame(width: 11, height: 11)
                        .padding(4).background(Circle().fill(dot.opacity(0.18)))
                }
                Text(title).font(.system(size: 26, weight: .semibold)).foregroundStyle(C.text)
            }
            Text(sub).font(subFont).foregroundStyle(subColor).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 16)
        .accessibilityElement(children: .combine)
    }
}

func fmtRate(_ bps: Double) -> String {
    bps >= 1_000_000 ? String(format: "%.1f MB/s", bps / 1_000_000) : String(format: "%.0f KB/s", bps / 1000)
}

func fmtTimer(_ t: TimeInterval) -> String {
    let s = Int(max(0, t))
    return String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
}
