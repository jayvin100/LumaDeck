import Foundation
import CoreHaptics
import GameController

/// Maps an ordinary rumble channel to an available actuator. Engine startup
/// is asynchronous. A late start completion uses only the latest request.
@MainActor
final class RumbleMotor {
    private let haptics: GCDeviceHaptics
    private let locality: GCHapticsLocality
    private var engine: CHHapticEngine?
    private var generation: UInt64 = 0
    private var ready = false
    private var player: CHHapticPatternPlayer?
    private var level: UInt8 = 0
    private var expiry: Timer?

    init(_ haptics: GCDeviceHaptics, _ locality: GCHapticsLocality) {
        self.haptics = haptics
        self.locality = locality
    }

    func set(_ value: UInt8) {
        level = value
        guard value > 0 else {
            expiry?.invalidate()
            expiry = nil
            try? player?.stop(atTime: CHHapticTimeImmediate)
            player = nil
            return
        }
        // Release even if the final stop packet is lost.
        if expiry == nil {
            let timer = Timer(timeInterval: 5, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(0) }
            }
            RunLoop.main.add(timer, forMode: .common)
            expiry = timer
        }
        expiry?.fireDate = Date(timeIntervalSinceNow: 5)
        if let engine {
            if ready { update(engine) }
            return
        }
        guard let new = haptics.createEngine(withLocality: locality) else { return }
        engine = new
        generation &+= 1
        let current = generation
        let interrupt: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current else { return }
                self.shutdown()
            }
        }
        new.stoppedHandler = { _ in interrupt() }
        new.resetHandler = interrupt
        new.start { [weak self] error in
            DispatchQueue.main.async { [weak self] in
                guard let self, let engine = self.engine, self.generation == current else { return }
                guard error == nil else { self.shutdown(); return }
                self.ready = true
                if self.level > 0 { self.update(engine) }
            }
        }
    }

    private func update(_ engine: CHHapticEngine) {
        do {
            let control = CHHapticDynamicParameter(parameterID: .hapticIntensityControl,
                                                    value: Float(level) / 255, relativeTime: 0)
            if let player {
                try player.sendParameters([control], atTime: CHHapticTimeImmediate)
            } else {
                let strength = CHHapticEventParameter(parameterID: .hapticIntensity, value: 1)
                let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [strength],
                                          relativeTime: 0, duration: TimeInterval(GCHapticDurationInfinite))
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let new = try engine.makePlayer(with: pattern)
                try new.sendParameters([control], atTime: CHHapticTimeImmediate)
                try new.start(atTime: CHHapticTimeImmediate)
                player = new
            }
        } catch {
            shutdown()
        }
    }

    func shutdown() {
        generation &+= 1
        ready = false
        set(0)
        engine?.stop(completionHandler: nil)
        engine = nil
    }
}
