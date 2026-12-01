// SPDX-License-Identifier: MIT
// Copyright (C) 2026 CFBTEL. All Rights Reserved.

import Foundation

/// Ping, jitter, download and upload speed on Cloudflare's speed test network (speed.cloudflare.com), the same test
/// as CFBTEL VPN on Windows, Mac and Android: 4 streams per direction, pieces growing from 1 MB, the first second
/// not counted, and a pause and retry when Cloudflare asks for one (HTTP 429).
final class SpeedTest: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    enum Phase { case idle, latency, download, upload, done }

    struct Result: Equatable {
        var pingMs = 0.0, jitterMs = 0.0, downMbps = 0.0, upMbps = 0.0
        var server = "", ip = "", isp = ""
    }

    struct Progress { var phase: Phase; var fraction: Double; var mbps: Double; var result: Result }

    struct Busy: LocalizedError {
        var errorDescription: String? { "Cloudflare's speed test is busy for your internet address right now. Wait a minute and try again." }
    }

    let base = "https://speed.cloudflare.com"
    private let pings = 20, streams = 4
    private let duration: TimeInterval = 10, warmup: TimeInterval = 1
    private let chunkDown = 25_000_000, chunkUp = 4_000_000
    private let lock = NSLock()
    private var counted: Int64 = 0
    private var refused = 0
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 16
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    private var waiting: [Int: CheckedContinuation<Int, Error>] = [:]

    private func add(_ n: Int64) { lock.lock(); counted += n; lock.unlock() }

    /// Runs a task through this delegate (so its bytes are counted as they move) and returns the HTTP status.
    private func perform(_ task: URLSessionTask) async throws -> Int {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int, Error>) in
                lock.lock(); waiting[task.taskIdentifier] = cont; lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let cont = waiting.removeValue(forKey: task.taskIdentifier); lock.unlock()
        if let error { cont?.resume(throwing: error) } else { cont?.resume(returning: (task.response as? HTTPURLResponse)?.statusCode ?? 0) }
    }
    private var count: Int64 { lock.lock(); defer { lock.unlock() }; return counted }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if dataTask.originalRequest?.httpMethod == "GET", dataTask.originalRequest?.url?.path == "/__down" { add(Int64(data.count)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        add(bytesSent)
    }

    private func request(_ url: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = method
        r.setValue(base + "/", forHTTPHeaderField: "Referer")
        return r
    }

    func run(progress: @escaping @Sendable (Progress) -> Void) async throws -> Result {
        var res = await meta()
        progress(Progress(phase: .latency, fraction: 0, mbps: 0, result: res))
        let (ping, jitter) = try await latency { f in progress(Progress(phase: .latency, fraction: f * 0.1, mbps: 0, result: res)) }
        res.pingMs = ping; res.jitterMs = jitter
        let snapshot1 = res
        res.downMbps = try await transfer(upload: false) { f, m in progress(Progress(phase: .download, fraction: 0.1 + f * 0.45, mbps: m, result: snapshot1)) }
        let snapshot2 = res
        res.upMbps = try await transfer(upload: true) { f, m in progress(Progress(phase: .upload, fraction: 0.55 + f * 0.45, mbps: m, result: snapshot2)) }
        progress(Progress(phase: .done, fraction: 1, mbps: 0, result: res))
        session.invalidateAndCancel()
        return res
    }

    private func meta() async -> Result {
        var r = Result()
        guard let (data, _) = try? await session.data(for: request(base + "/meta")),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return r }
        if let colo = j["colo"] as? [String: Any] {
            r.server = (colo["iata"] as? String ?? "") + ((colo["city"] as? String).map { " (\($0))" } ?? "")
        } else {
            r.server = j["colo"] as? String ?? ""
        }
        r.ip = j["clientIp"] as? String ?? ""
        r.isp = j["asOrganization"] as? String ?? ""
        return r
    }

    private func latency(_ progress: (Double) -> Void) async throws -> (Double, Double) {
        var rtts: [Double] = []
        for i in 0...pings {
            try Task.checkCancellation()
            let start = Date()
            let (_, resp) = try await session.data(for: request(base + "/__down?bytes=0"))
            let ms = Date().timeIntervalSince(start) * 1000
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 429 { throw Busy() }
            if code != 200 { throw NSError(domain: "SpeedTest", code: code, userInfo: [NSLocalizedDescriptionKey: "The speed test server answered HTTP \(code)"]) }
            if i > 0 { rtts.append(ms) } // the first request opens the connection
            progress(Double(i) / Double(pings))
        }
        var jitter = 0.0
        for i in 1..<rtts.count { jitter += abs(rtts[i] - rtts[i - 1]) }
        if rtts.count > 1 { jitter /= Double(rtts.count - 1) }
        let s = rtts.sorted()
        let n = s.count
        return (n % 2 == 0 ? (s[n / 2 - 1] + s[n / 2]) / 2 : s[n / 2], jitter)
    }

    private func transfer(upload: Bool, _ progress: @escaping (Double, Double) -> Void) async throws -> Double {
        lock.lock(); counted = 0; refused = 0; lock.unlock()
        let start = Date()
        let end = start.addingTimeInterval(warmup + duration)
        let limit = upload ? chunkUp : chunkDown
        let zeros = Data(count: chunkUp)
        let failure = ErrorBox()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<streams {
                group.addTask { [self] in
                    try await Task.sleep(nanoseconds: UInt64(i) * 150_000_000)
                    var chunk = min(1_000_000, limit)
                    while Date() < end, !Task.isCancelled, failure.value == nil {
                        do {
                            let task: URLSessionTask
                            if upload {
                                var r = request(base + "/__up", method: "POST")
                                r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                                task = session.uploadTask(with: r, from: zeros.prefix(chunk))
                            } else {
                                task = session.dataTask(with: request(base + "/__down?bytes=\(chunk)"))
                            }
                            let code = try await perform(task)
                            if code == 429 || code >= 500 {
                                lock.lock(); refused += 1; lock.unlock()
                                try await Task.sleep(nanoseconds: 1_000_000_000)
                                continue
                            }
                            if code != 200 { failure.value = NSError(domain: "SpeedTest", code: code, userInfo: [NSLocalizedDescriptionKey: "The speed test server answered HTTP \(code)"]); return }
                            chunk = min(chunk * 2, limit)
                        } catch {
                            if Date() < end, !Task.isCancelled { failure.value = error }
                            return
                        }
                    }
                }
            }
            // Report about 5 times a second: the speed over the last second.
            group.addTask { [self] in
                var window: [(Date, Int64)] = [(start, 0)]
                while Date() < end, !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 200_000_000)
                    let now = Date(), n = count
                    window.append((now, n))
                    while window.count > 2, now.timeIntervalSince(window[0].0) > 1 { window.removeFirst() }
                    let dt = now.timeIntervalSince(window[0].0)
                    progress(min(1, now.timeIntervalSince(start) / (warmup + duration)), dt > 0 ? Double(n - window[0].1) * 8 / dt / 1e6 : 0)
                }
            }
            // Mark the end of the warm-up.
            group.addTask { [self] in
                try await Task.sleep(nanoseconds: UInt64(warmup * 1e9))
                failure.warmupCount = count
                failure.warmupAt = Date()
            }
            try await group.waitForAll()
        }
        if let e = failure.value { throw NSError(domain: "SpeedTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speed test interrupted: \(e.localizedDescription)"]) }
        lock.lock(); let total = counted, ref = refused; lock.unlock()
        if total == 0 && ref > 0 { throw Busy() }
        let from = failure.warmupAt ?? start
        let secs = Date().timeIntervalSince(from)
        guard secs > 0 else { return 0 }
        return Double(total - failure.warmupCount) * 8 / secs / 1e6
    }

    private final class ErrorBox: @unchecked Sendable {
        private let l = NSLock()
        private var _v: Error?
        var value: Error? { get { l.lock(); defer { l.unlock() }; return _v } set { l.lock(); _v = newValue; l.unlock() } }
        var warmupCount: Int64 = 0
        var warmupAt: Date?
    }
}
