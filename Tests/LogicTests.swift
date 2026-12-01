// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import XCTest
@testable import CFBTELVPN

final class LogicTests: XCTestCase {
    private func answer() -> [String: Any] {
        ["name": "CFBTEL-HQ", "office": "HQ", "device": "iPhone", "address": "10.0.70.9/32", "dns": ["10.0.0.1"], "mtu": 1420,
         "peer_public_key": "x7Ud2C4L9bqtg3mM4m0r3jzB9fd0uKmXgk2JQkUbM2k=", "preshared_key": "",
         "endpoint": "vpn.example.com:51820", "allowed_ips": ["0.0.0.0/0", "::/0"], "persistent_keepalive": 25]
    }

    func testAnswerBecomesOffice() throws {
        let o = try Portal.office(from: answer(), privateKey: "priv", publicKey: "pub")
        XCTAssertEqual(o.office, "HQ")
        XCTAssertEqual(o.endpointHost, "vpn.example.com")
        XCTAssertEqual(o.endpointPort, "51820")
        XCTAssertEqual(o.allowedIPs, ["0.0.0.0/0", "::/0"])
        XCTAssertEqual(o.keepalive, 25)
    }

    func testRejectsUnsafeValues() {
        var a = answer()
        a["endpoint"] = "x.example.com:51820\nPostUp = evil"
        XCTAssertThrowsError(try Portal.office(from: a, privateKey: "p", publicKey: "q"))
        a = answer()
        a["allowed_ips"] = [String]()
        XCTAssertThrowsError(try Portal.office(from: a, privateKey: "p", publicKey: "q"))
    }

    func testRuntimeCounters() {
        let t = "public_key=abc\nrx_bytes=1200\ntx_bytes=560\nlast_handshake_time_sec=1764600000\nlast_handshake_time_nsec=0\n"
        let s = VpnStore.parseRuntime(t)
        XCTAssertEqual(s.rx, 1200)
        XCTAssertEqual(s.tx, 560)
        XCTAssertEqual(s.handshake, Date(timeIntervalSince1970: 1_764_600_000))
        XCTAssertNil(VpnStore.parseRuntime("rx_bytes=0").handshake)
    }

    func testAddressClash() {
        let o = Office(id: "1", name: "HQ", endpoint: "a:1", address: "10.0.70.9/32", dns: [], allowedIPs: ["192.168.1.0/24", "10.20.0.0/16"],
                       device: "", publicKey: "", serverKey: "")
        XCTAssertEqual(Diagnostics.clashes(o, [("en0", "192.168.1.23/24"), ("utun3", "10.0.70.9/32")]).count, 1)
        let full = Office(id: "2", name: "HQ", endpoint: "a:1", address: "10.0.70.9/32", dns: [], allowedIPs: ["0.0.0.0/0"],
                          device: "", publicKey: "", serverKey: "")
        XCTAssertEqual(Diagnostics.clashes(full, [("en0", "192.168.1.23/24")]).count, 0)
    }

    func testFormats() {
        XCTAssertEqual(fmtTimer(3725), "01:02:05")
        XCTAssertEqual(fmtRate(1_500_000), "1.5 MB/s")
        XCTAssertEqual(Diagnostics.human(2048), "2.0 KB")
    }
}
