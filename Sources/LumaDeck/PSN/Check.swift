import CTransport
import Foundation

/// `--check-psn`. Tests the stored PSN sign-in against PlayStation only. It
/// opens the notification channel and an empty PSN session, prepares the
/// local offer a connection would post, then removes everything. It names no
/// console, sends no console request and cannot wake one. Output holds no
/// grant, account, address or console value.
enum PSNCheck {
    static func run(renew: Bool) async -> Int32 {
        func say(_ line: String) { FileHandle.standardOutput.write(Data(("LumaDeck PSN check · " + line + "\n").utf8)) }
        let registration: Registration
        do {
            guard let saved = try Pairing.load() else { say("No pairing. Nothing contacted."); return 2 }
            registration = saved
        } catch { say("Pairing unavailable. Nothing contacted."); return 2 }
        let account = PSNAccount.provisioned()
        let ticket: PSNAccess
        do {
            guard let found = try await account.access(for: registration, renew: renew, inspecting: true) else {
                say("No PSN sign-in is stored. Nothing else contacted.")
                return 2
            }
            ticket = found
        } catch {
            say("Sign-in lookup failed: \((error as? PSNProblem).map { "\($0)" } ?? "unexpected").")
            return 2
        }
        say(renew ? "Sign-in renewed and accepted." : "Sign-in accepted.")
        let device = (try? await account.deviceSignIn()) ?? false
        say(device ? "This sign-in carried a device identifier." : "This sign-in carried no device identifier. Connect will ask for a new one.")
        if let description = try? await account.describe(ticket.access) {
            let granted = Set(description.permissions)
            let missing = PSNClient.permissions.filter { !granted.contains($0) }
            say("Grant fields: " + description.fields.map { masked($0, hiding: [ticket.access]) }.joined(separator: " "))
            say("Permissions: \(granted.count) granted, missing " + (missing.isEmpty ? "none" : missing.joined(separator: " ")))
            say("Sub-account: " + (description.subAccount.map { $0 ? "yes" : "no" } ?? "not stated"))
        } else {
            say("Permissions could not be read.")
        }
        let (code, network) = await withCheckedContinuation { (done: CheckedContinuation<(Int32, Int32), Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var network: Int32 = -1
                let code = ld_psn_check(ticket.access, &network)
                done.resume(returning: (code, network))
            }
        }
        var bytes = [CChar](repeating: 0, count: 32769)
        let capacity = bytes.count
        if ld_psn_report(&bytes, capacity) > 0 {
            for line in String(cString: bytes).split(separator: "\n") { say("  " + masked(String(line), hiding: [ticket.access])) }
        }
        if code == 0 {
            say("Passed. PlayStation opened the notification channel and a PSN session.")
            say(network == 0 ? "This network returned a public address for the offer. Reaching the PS5 is untested."
                             : "This network returned no usable public address. Offer code \(network).")
            return network == 0 ? 0 : 1
        }
        say("Failed with code \(code). No console was contacted.")
        for line in refusal(ticket.access) { say("  " + line) }
        return 1
    }

    /// Mask anything that could be a credential, identifier or address.
    static func masked(_ text: String, hiding secrets: [String] = []) -> String {
        var text = String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7f }.prefix(400))
        for secret in secrets where !secret.isEmpty { text = text.replacingOccurrences(of: secret, with: "<grant>") }
        text = text.replacing(#/\b[0-9A-Fa-f]{2}(?:[:-][0-9A-Fa-f]{2}){5}\b/#, with: "<mac>")
        text = text.replacing(#/\b[0-9]{1,3}(?:[.-][0-9]{1,3}){3}\b/#, with: "<ip>")
        text = text.replacing(#/[0-9A-Fa-f:]{16,}/#, with: "<hex>")
        // Long runs holding a digit. Library function names stay readable.
        return text.replacing(#/(?=[A-Za-z_+\/=-]*[0-9])[A-Za-z0-9_+\/=-]{20,}/#, with: "<long>")
    }

    /// The library discards a refusal's headers and body. Repeat the same
    /// request with the system tool, which reads the grant from standard
    /// input, and keep only the status, descriptive headers and a masked body.
    private static func refusal(_ access: String) -> [String] {
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        func curl(_ arguments: [String], url: String, headers: [String]) -> String? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = ["-q", "-sS", "--proto", "=https", "--max-redirs", "0"] + arguments + ["-K", "-"]
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let config = (["url = " + quoted(url)] + headers.map { "header = " + quoted($0) }).joined(separator: "\n") + "\n"
            input.fileHandleForWriting.write(Data(config.utf8))
            try? input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data.prefix(16_384), as: UTF8.self)
        }
        let bearer = "Authorization: Bearer " + access
        guard let address = curl(["-m", "10"], url: "https://mobile-pushcl.np.communication.playstation.net/np/serveraddr?version=2.1&fields=keepAliveStatus&keepAliveStatusType=3",
                                 headers: [bearer, "User-Agent: WebSocket++/0.8.2"]),
              let fields = try? JSONSerialization.jsonObject(with: Data(address.utf8)) as? [String: Any],
              let host = fields["fqdn"] as? String, host.wholeMatch(of: #/[a-z0-9-]{1,60}\.np\.communication\.playstation\.net/#) != nil
        else { return ["Channel address lookup failed."] }
        guard let reply = curl(["-m", "6", "--http1.1", "-i"], url: "https://" + host + "/np/pushNotification", headers: [
            bearer, "Connection: Upgrade", "Upgrade: websocket", "Sec-WebSocket-Version: 13",
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==", "Sec-WebSocket-Protocol: np-pushpacket",
            "User-Agent: WebSocket++/0.8.2", "X-PSN-APP-TYPE: REMOTE_PLAY", "X-PSN-APP-VER: RemotePlay/1.0",
            "X-PSN-KEEP-ALIVE-STATUS-TYPE: 3", "X-PSN-OS-VER: Windows/10.0", "X-PSN-PROTOCOL-VERSION: 2.1",
            "X-PSN-RECONNECTION: false"
        ]) else { return ["Channel request could not run."] }
        let parts = reply.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n\n", maxSplits: 1, omittingEmptySubsequences: false)
        let head = (parts.first ?? "").split(separator: "\n").map(String.init)
        var lines = ["Same request by the system tool: " + masked(head.first ?? "no reply", hiding: [access])]
        for line in head.dropFirst() {
            let name = line.prefix { $0 != ":" }.lowercased()
            guard name == "www-authenticate" || name == "content-type" || name == "server" || name.hasPrefix("x-psn") ||
                  name.hasPrefix("x-np") || name == "sec-websocket-protocol" || name == "upgrade" else { continue }
            lines.append(masked(line, hiding: [access]))
        }
        if parts.count > 1, !parts[1].isEmpty { lines.append("Body: " + masked(String(parts[1]), hiding: [access])) }
        return lines
    }
}
