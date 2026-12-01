# CFBTEL VPN for iPhone and iPad

CFBTEL's VPN app for iPhone and iPad (iOS 16 or later). It connects to the offices a company's administrator gives
it access to, over WireGuard® ([WireGuardKit](https://git.zx2c4.com/wireguard-apple), the official WireGuard library
for Apple platforms, in a packet tunnel extension; vendored from wireguard-apple 1.0.16-27 in `WireGuardKit/`). "WireGuard" is a registered trademark of Jason A. Donenfeld; this
is an independent app by CFBTEL and is not endorsed by the WireGuard project. The other apps:
[Windows](https://github.com/cfbtel/cfbtel-vpn-windows), [Mac](https://github.com/cfbtel/cfbtel-vpn-macos) and
[Android](https://github.com/cfbtel/cfbtel-vpn-android); all of them use the same sign-in.

## Install

From the App Store (link on the CFBTEL VPN page, with a QR code to scan from a computer). Open **CFBTEL VPN** and tap
**Sign in to CFBTEL**. The first time, iOS asks to allow CFBTEL VPN to add VPN configurations: tap **Allow**.

## How it works

* **App** (`App/`, SwiftUI): Home, Speed test and Diagnostics in the same dark CFBTEL look as the other apps.
* **VPN** (`PacketTunnel/`): an `NEPacketTunnelProvider` running WireGuardKit (wireguard-go). Each office is an iOS
  VPN configuration (`NETunnelProviderManager`); iOS keeps one connected at a time. The app reads the live counters
  from the extension (`sendProviderMessage`).
* **Storage**: each office's settings, with the private key made on the iPhone, are in the keychain
  (`<team>.com.cfbtel.vpn` access group, this device only); the VPN configuration only holds a reference to it.
* **Sign in to CFBTEL** (same flow as the other apps): the app makes a key pair (CryptoKit Curve25519), opens
  `<VPN page>/vpn/app?state=…&cb=ios&pub=…&name=…` in a secure sign-in sheet (`ASWebAuthenticationSession`); after
  sign-in the page returns `cfbtelvpn://signin?code=…&state=…` and the app swaps the one-time code at `/vpn/app/token`.
  Needs PFCentral 0.22.0 or later.
* **The VPN page address** is built in from the `CFBTEL_PORTAL_URL` secret. Administrators can set it with managed app
  configuration (key `portal_url`).
* **Speed test** (Cloudflare) and **Diagnostics** with **Send to CFBTEL support** (`/vpn/app/status`,
  `/vpn/app/support`), like the other apps. iOS doesn't let apps ping, so there are no ping checks.
* **Updates** come from the App Store.

## Building

Xcode 16 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Go 1.21 (for WireGuardKit's Go bridge):

```sh
xcodegen generate
xcodebuild test -project CFBTELVPN.xcodeproj -scheme CFBTELVPNPreview -destination 'platform=iOS Simulator,name=iPhone 16'
```

`CFBTELVPNPreview` is the same app without the VPN extension, for the simulator (which can't run VPNs); launch it
with `-demo` (and `-connected`) to see sample offices. `.github/workflows/check.yml` runs the tests, builds the full
app for devices and keeps screenshots.

## Releasing

Raise `MARKETING_VERSION` in `project.yml` and add a CHANGELOG entry, then run the **Release** workflow
(`.github/workflows/release.yml`). It signs the app with the Apple Distribution certificate, installs the App Store
provisioning profiles (creating or renewing them through the App Store Connect API when needed, see
`tools/asc_profiles.py`), archives with the run number as the build number and uploads to App Store Connect. Testing
and App Review are then done in App Store Connect.

Repository secrets:

* `IOS_DIST_P12`, `IOS_DIST_P12_PASSWORD`: the Apple Distribution certificate and its private key (`.p12`, base64).
  Make the key and a CSR on your own computer, create the certificate from the CSR in the Apple Developer account,
  then bundle the two into a `.p12`.
* `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`: an App Store Connect API team key (Admin), for the profiles and the
  upload.
* `CFBTEL_PORTAL_URL`: the company's VPN page, built into the app.

## License

MIT — see [LICENSE](LICENSE). Open-source parts are listed in the app under About › Open-source licenses.
