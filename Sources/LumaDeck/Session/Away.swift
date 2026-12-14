import CTransport
import Foundation
import ImageIO
import Security
import Vision

/// Contains only information suitable for the aggregate recorder.
struct StreamRequest: Equatable, Encodable, Sendable {
    enum Path: String, Encodable, Sendable { case local, tunnel, wireGuard }
    let path: Path
    let kbps: UInt32

    init(route: LDRoute, metered: Bool, retryLimit: UInt32) {
        path = route.away != 0 ? .wireGuard : route.tunnel ? .tunnel : .local
        kbps = path == .local ? 40_000 : min(metered ? 12_000 : 20_000, max(8_000, retryLimit))
    }

    var label: String {
        switch path {
        case .local: return "Local network"
        case .tunnel: return "Private network"
        case .wireGuard: return "Away · WireGuard"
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
    enum Problem: Error { case invalid, unreadable, unavailable, carrierShared, anotherConsole }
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
        if result == 2 { throw Problem.unavailable }
        if result == 3 { throw Problem.carrierShared }
        guard result == 1 else { throw Problem.invalid }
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

    static func open(for registration: Registration) throws -> LDRoute? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let entry = try? JSONDecoder().decode(Stored.self, from: data) else { throw Problem.unreadable }
        guard entry.mac == registration.mac else { throw Problem.anotherConsole }
        let route = entry.configuration.withUnsafeBytes {
            ld_away_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, registration.host)
        }
        guard route.away != 0 else { throw Problem.unavailable }
        return route
    }
}

/// Only a verified reply can lead to a session. A missing or unrelated
/// local host can trigger one separate, authenticated route to the router.
enum SearchStep: Equatable {
    case openAway, probeAgain, continueLocally
    static func next(state: Int32, misses: Int, route: LDRoute, sentWake: Bool, validation: Bool) -> Self {
        guard !validation, !sentWake, route.away == 0, state == 0 || state == -1 else { return .continueLocally }
        if state == 0 && route.direct && misses == 0 { return .probeAgain }
        return .openAway
    }
}
