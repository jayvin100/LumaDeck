import CTransport
import Foundation
import ImageIO
import Security
import Vision

/// Contains only information suitable for the aggregate recorder.
struct StreamRequest: Equatable, Encodable, Sendable {
    enum Path: String, Encodable, Sendable { case local, tunnel, wireGuard, psn }
    let path: Path
    let kbps: UInt32
    // The console paces each frame out at about the requested rate, so a higher
    // home request shortens frame assembly. The encoded video rate does not rise.
    static let home: UInt32 = 80_000

    init(route: LDRoute, metered: Bool, retryLimit: UInt32) {
        self.init(path: route.away != 0 ? .wireGuard : route.tunnel ? .tunnel : .local,
                  metered: metered, retryLimit: retryLimit)
    }

    init(path: Path, metered: Bool, retryLimit: UInt32) {
        self.path = path
        kbps = path == .local ? Self.home : min(metered ? 12_000 : 20_000, max(8_000, retryLimit))
    }

    var label: String {
        switch path {
        case .local: return "Local network"
        case .tunnel: return "Private network"
        case .wireGuard: return "Away · WireGuard"
        case .psn: return "Away · PSN"
        }
    }

    // During play the console gets the regular loss reports every 200 ms.
    // Re-negotiate only if a reconnect is already necessary. No switch of
    // codec, resolution, renderer or synthetic loss to manipulate the sender.
    func retryLimit(frames: Int, lost: Int, failedRepairs: Int) -> UInt32 {
        guard path != .local, frames >= 60 else { return kbps }
        guard failedRepairs >= 2 || (lost >= 2 && Double(lost) >= Double(frames) * 0.01) else { return kbps }
        return max(8_000, kbps * 3 / 4)
    }
}

enum Away {
    enum Problem: Error { case invalid, unreadable, unavailable, carrierShared, anotherConsole, noHandshake }
    private struct Stored: Codable {
        let mac: Data
        let configuration: Data
    }
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.lumadeck.local.away",
        kSecAttrAccount as String: "home-router",
        kSecAttrSynchronizable as String: false
    ]

    static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw Problem.invalid }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
              size > 0, size <= 12 * 1024 * 1024 else { throw Problem.invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: 12 * 1024 * 1024 + 1) ?? Data()
    }

    // Decode a single QR locally. No image, URL or file name enters the Keychain.
    static func configuration(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= 12 * 1024 * 1024 else { throw Problem.invalid }
        if data.count <= 16_384, String(data: data, encoding: .utf8) != nil { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              var image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400
              ] as CFDictionary) else { throw Problem.invalid }
        // Tether may export a tightly cropped low-resolution code. Add the
        // missing white quiet zone and preserve sharp edges for the scanner.
        let scale = min(8, max(1, 1400 / max(image.width, image.height)))
        let width = image.width * scale, height = image.height * scale
        if let canvas = CGContext(data: nil, width: width + 160, height: height + 160, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) {
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: width + 160, height: height + 160))
            canvas.interpolationQuality = .none
            canvas.draw(image, in: CGRect(x: 80, y: 80, width: width, height: height))
            image = canvas.makeImage() ?? image
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let codes = request.results, codes.count == 1, let text = codes[0].payloadStringValue
        else { throw Problem.invalid }
        return Data(text.utf8)
    }

    static func validate(_ bytes: Data, host: String) throws {
        guard !host.utf8.contains(0), !bytes.isEmpty, bytes.count <= 16_384 else { throw Problem.invalid }
        let result = bytes.withUnsafeBytes {
            ld_away_validate($0.bindMemory(to: UInt8.self).baseAddress, $0.count, host)
        }
        try requireValid(result)
    }

    private static func requireValid(_ result: Int32) throws {
        if result == 2 { throw Problem.unavailable }
        if result == 3 { throw Problem.carrierShared }
        guard result == 1 else { throw Problem.invalid }
    }

    // A router may export its carrier address even when it also has a global
    // IPv6 address. Replace only the host in memory and preserve the UDP port.
    // The Go parser still checks the entire result before any DNS lookup.
    static func routerConfiguration(_ data: Data, override: String) throws -> Data {
        var bytes = try configuration(data)
        let name = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            guard name.utf8.count <= 253,
                  name.utf8.allSatisfy({ (48...58).contains($0) || (65...90).contains($0) ||
                      (97...122).contains($0) || $0 == 45 || $0 == 46 }),
                  let text = String(data: bytes, encoding: .utf8) else { throw Problem.invalid }
            var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            let indices = lines.indices.filter {
                lines[$0].prefix(while: { $0 != "=" }).trimmingCharacters(in: .whitespaces).lowercased() == "endpoint"
            }
            guard indices.count == 1, let i = indices.first,
                  let value = lines[i].prefix(while: { $0 != "#" }).split(separator: "=", maxSplits: 1).last,
                  let colon = value.lastIndex(of: ":"), colon != value.startIndex else { throw Problem.invalid }
            let port = value[value.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard let number = UInt16(port), number > 0 else { throw Problem.invalid }
            let host = name.contains(":") ? "[\(name)]" : name
            lines[i] = "Endpoint = \(host):\(number)"
            bytes = Data(lines.joined(separator: "\n").utf8)
        }
        try requireValid(bytes.withUnsafeBytes {
            ld_router_validate($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        })
        return bytes
    }

    // Setup workers only. The same bounded search handles checks and playback.
    static func authenticate(cancelled: () -> Bool, step: () -> Int32) throws -> Int32 {
        while !cancelled() {
            switch step() {
            case 0: Thread.sleep(forTimeInterval: 0.025)
            case let family where family == 4 || family == 6: return family
            default: throw Problem.noHandshake
            }
        }
        throw CancellationError()
    }

    static func checkRouter(_ bytes: Data, cancelled: () -> Bool) throws -> Int32 {
        guard !cancelled() else { throw CancellationError() }
        let route = bytes.withUnsafeBytes {
            ld_router_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        guard route.away != 0 else { throw Problem.unavailable }
        defer { ld_away_close(route) }
        return try authenticate(cancelled: cancelled) { ld_away_step(route) }
    }

    static func save(_ data: Data, for registration: Registration, replace: Bool) throws {
        let bytes = try configuration(data)
        guard registration.valid else { throw Problem.invalid }
        try validate(bytes, host: registration.host)
        let entry = Stored(mac: registration.mac, configuration: bytes)
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(entry),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = replace ? SecItemUpdate(query as CFDictionary, attributes as CFDictionary) : errSecItemNotFound
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Problem.unreadable }
    }

    static func remove() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw Problem.unreadable }
    }

    static func open(for registration: Registration, cancelled: () -> Bool) throws -> LDRoute? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let entry = try? JSONDecoder().decode(Stored.self, from: data) else { throw Problem.unreadable }
        guard entry.mac == registration.mac else { throw Problem.anotherConsole }
        guard !cancelled() else { throw CancellationError() }
        let route = entry.configuration.withUnsafeBytes {
            ld_away_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, registration.host)
        }
        guard route.away != 0 else { throw Problem.unavailable }
        do {
            _ = try authenticate(cancelled: cancelled) { ld_away_step(route) }
            return route
        } catch {
            ld_away_close(route)
            throw error
        }
    }
}

/// Only a verified reply can lead to a session. A missing or unrelated
/// local host can trigger one separate, authenticated route to the router.
enum SearchStep: Equatable {
    case openAway, probeAgain, continueLocally
    // Recovery can still find the PS5 at home during a service outage.
    // It cannot fix rejected sign-in, pairing or account details. Retries
    // never use PSN, so a refused PSN setup waits for the next Connect.
    static func failure(psn: PSNProblem?, fallback: String, retry: Bool) -> (message: String, retry: Bool) {
        if let psn { return (psn.message, retry && psn == .unavailable) }
        return (fallback, retry)
    }

    static func retryMiss(misses: Int, allowWake: Bool, route: LDRoute, sentWake: Bool) -> Bool {
        !sentWake && (allowWake || route.away != 0) && misses < 6
    }

    static func next(state: Int32, misses: Int, route: LDRoute, sentWake: Bool, validation: Bool,
                     allowWake: Bool, triedAway: Bool = false) -> Self {
        guard !triedAway, !validation, !sentWake, route.away == 0, state == 0 || state == -1 else { return .continueLocally }
        if state == 0 && route.direct && misses == 0 { return .probeAgain }
        // Give a slow local PS5 or a Mac still joining Wi-Fi the full local
        // search budget before a saved away route can contact the console.
        if state == 0 && (route.direct || route.index == 0) &&
            retryMiss(misses: misses, allowWake: allowWake, route: route, sentWake: sentWake) {
            return .continueLocally
        }
        return .openAway
    }
}
