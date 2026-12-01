// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

struct PortalError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The company's CFBTEL staff VPN page (PFCentral). "Sign in to CFBTEL", the same as on Windows, Mac and Android:
///  1. this iPhone makes its own WireGuard key pair (the private key never leaves it),
///  2. a secure browser sheet opens <page>/vpn/app?state=…&cb=ios&pub=…&name=…, the person signs in and picks the office,
///  3. the page sends the browser to cfbtelvpn://signin?code=…&state=…, which closes the sheet,
///  4. the app swaps the one-time code at /vpn/app/token for the tunnel settings.
@MainActor
final class Portal: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = Portal()
    private var session: ASWebAuthenticationSession?

    /// The VPN page address, without a trailing slash. Managed app settings ("portal_url") win over the built-in one.
    nonisolated static func base() -> String? {
        if let managed = UserDefaults.standard.dictionary(forKey: "com.apple.configuration.managed")?["portal_url"] as? String,
           managed.hasPrefix("https://") {
            return trim(managed)
        }
        if let built = Bundle.main.object(forInfoDictionaryKey: "CFBTELPortalURL") as? String, built.hasPrefix("https://") {
            return trim(built)
        }
        return nil
    }

    nonisolated private static func trim(_ s: String) -> String {
        var v = s.trimmingCharacters(in: .whitespaces)
        while v.hasSuffix("/") { v.removeLast() }
        return v
    }

    nonisolated static func requireBase() throws -> String {
        guard let b = base() else { throw PortalError(message: "This copy of CFBTEL VPN doesn't know your company's VPN page. Contact CFBTEL support.") }
        return b
    }

    static var deviceName: String {
        let n = UIDevice.current.name.filter { $0.isLetter || $0.isNumber || " ._'()-".contains($0) }
        return String(n.prefix(32)).isEmpty ? UIDevice.current.model : String(n.prefix(32))
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    /// Runs the whole sign-in and returns the new office (not yet added to iOS).
    func signIn() async throws -> OfficeConfig {
        let base = try Self.requireBase()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        var stateBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, stateBytes.count, &stateBytes)
        let state = Data(stateBytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var c = URLComponents(string: base + "/vpn/app")!
        c.queryItems = [
            URLQueryItem(name: "state", value: state), URLQueryItem(name: "cb", value: "ios"),
            URLQueryItem(name: "pub", value: pub), URLQueryItem(name: "name", value: Self.deviceName),
        ]
        Shared.log("app", "Sign in started (device key \(pub.prefix(8))…)")
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: "cfbtelvpn") { url, error in
                if let url { cont.resume(returning: url); return }
                if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
                    cont.resume(throwing: CancellationError())
                } else {
                    cont.resume(throwing: PortalError(message: "The sign-in didn't finish: \(error?.localizedDescription ?? "unknown error")."))
                }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            session = s
            if !s.start() { cont.resume(throwing: PortalError(message: "Couldn't open the sign-in page.")) }
        }
        session = nil
        let q = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let code = q.first { $0.name == "code" }?.value ?? ""
        guard q.first(where: { $0.name == "state" })?.value == state, !code.isEmpty, code.count <= 512 else {
            throw PortalError(message: "The sign-in didn't finish. Tap Sign in to CFBTEL to try again.")
        }
        let answer = try await Self.exchange(base: base, code: code, state: state)
        return try Self.office(from: answer, privateKey: key.rawRepresentation.base64EncodedString(), publicKey: pub)
    }

    nonisolated static func exchange(base: String, code: String, state: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: base + "/vpn/app/token")!, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = "code=\(form(code))&state=\(form(state))".data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: r)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PortalError(message: "The VPN page sent an unexpected answer (HTTP \(status)).")
        }
        guard status == 200 else { throw PortalError(message: (json["error"] as? String) ?? "The VPN page answered HTTP \(status).") }
        return json
    }

    nonisolated private static func form(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }

    private nonisolated static let safe = try! NSRegularExpression(pattern: "^[A-Za-z0-9+/=:.,\\[\\]\\-_ ]*$")

    /// Checks the page's answer and makes the office settings.
    nonisolated static func office(from j: [String: Any], privateKey: String, publicKey: String) throws -> OfficeConfig {
        func str(_ k: String) -> String { ((j[k] as? String) ?? "").trimmingCharacters(in: .whitespaces) }
        func list(_ k: String) -> [String] { ((j[k] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        let office = str("office").isEmpty ? str("name") : str("office")
        let o = OfficeConfig(
            id: UUID().uuidString, office: office.isEmpty ? "CFBTEL office" : office, device: str("device"),
            privateKey: privateKey, publicKey: publicKey, address: str("address"), dns: list("dns"),
            mtu: (j["mtu"] as? Int) ?? 0, peerPublicKey: str("peer_public_key"), presharedKey: str("preshared_key"),
            endpoint: str("endpoint"), allowedIPs: list("allowed_ips"), keepalive: (j["persistent_keepalive"] as? Int) ?? 0)
        let values = [o.address, o.peerPublicKey, o.presharedKey, o.endpoint] + o.dns + o.allowedIPs
        let bad = values.contains { v in safe.firstMatch(in: v, range: NSRange(v.startIndex..., in: v)) == nil }
        if o.address.isEmpty || o.peerPublicKey.isEmpty || o.endpoint.isEmpty || o.allowedIPs.isEmpty || bad {
            throw PortalError(message: "The VPN page sent settings this app can't use.")
        }
        return o
    }

    // MARK: Diagnostics and support

    nonisolated static func postJSON(_ path: String, _ body: [String: Any], timeout: TimeInterval = 30) async throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: try requireBase() + path)!, timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, json)
    }
}
