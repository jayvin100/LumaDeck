import CTransport
import Foundation
import GameController

/// One controller per session. Game Controller handles USB and already-paired
/// Bluetooth devices. The send callback must enqueue input without blocking.
@MainActor
final class Gamepad {
    private let send: (LDInput) -> Void
    private let status: (Bool) -> Void
    private var observers: [NSObjectProtocol] = []
    private var controller: GCController?
    private var buttons: [GCControllerButtonInput?] = []
    private var gestures: [(GCControllerButtonInput, GCControllerElement.SystemGestureState)] = []
    private var activatedMotion = false
    private var state = PadState()
    private var leftMotor: RumbleMotor?
    private var rightMotor: RumbleMotor?

    init(send: @escaping (LDInput) -> Void, status: @escaping (Bool) -> Void) {
        self.send = send
        self.status = status
    }

    func start() {
        guard observers.isEmpty else { return }
        let events: [Notification.Name] = [.GCControllerDidConnect, .GCControllerDidDisconnect]
        observers = events.map { event in
            NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] notice in
                MainActor.assumeIsolated {
                    let departing = event == .GCControllerDidDisconnect ? notice.object as? GCController : nil
                    self?.selectController(excluding: departing)
                }
            }
        }
        selectController(excluding: nil)
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        detach()
        status(false)
    }

    private func selectController(excluding departing: GCController?) {
        guard !observers.isEmpty else { return }
        let candidates = GCController.controllers().filter { $0 !== departing && $0.extendedGamepad != nil }
        let preferred = candidates.first { $0.extendedGamepad is GCDualSenseGamepad }
        let next = preferred ?? candidates.first
        if let next, next === controller { return }
        detach()
        guard let next, let pad = next.extendedGamepad else {
            status(false)
            return
        }
        controller = next
        next.handlerQueue = .main
        let dualSense = pad as? GCDualSenseGamepad
        // Positions mirror ChiakiControllerButton, including Options vs Create.
        buttons = [
            pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY,
            pad.dpad.left, pad.dpad.right, pad.dpad.up, pad.dpad.down,
            pad.leftShoulder, pad.rightShoulder, pad.leftThumbstickButton, pad.rightThumbstickButton,
            pad.buttonMenu, pad.buttonOptions, dualSense?.touchpadButton, pad.buttonHome
        ]
        for case let button? in buttons where button.isBoundToSystemGesture {
            gestures.append((button, button.preferredSystemGestureState))
            button.preferredSystemGestureState = .disabled
        }
        pad.valueChangedHandler = { [weak self] source, _ in
            MainActor.assumeIsolated {
                guard let self, source === self.controller?.extendedGamepad else { return }
                self.updateControls(source)
            }
        }
        if let motion = next.motion {
            if motion.sensorsRequireManualActivation && !motion.sensorsActive {
                motion.sensorsActive = true
                activatedMotion = true
            }
            motion.valueChangedHandler = { [weak self] sample in
                MainActor.assumeIsolated {
                    guard let self, sample === self.controller?.motion else { return }
                    let a = sample.acceleration
                    let r = sample.rotationRate
                    let q = sample.attitude
                    self.state.motion(acceleration: SIMD3(a.x, a.y, a.z),
                                      rotation: sample.hasRotationRate ? SIMD3(r.x, r.y, r.z) : .zero,
                                      attitude: sample.hasAttitude ? SIMD4(q.x, q.y, q.z, q.w) : nil)
                    self.send(self.state.input)
                }
            }
        }
        if let haptics = next.haptics {
            let localities = haptics.supportedLocalities
            if localities.contains(.leftHandle) && localities.contains(.rightHandle) {
                leftMotor = RumbleMotor(haptics, .leftHandle)
                rightMotor = RumbleMotor(haptics, .rightHandle)
            } else {
                leftMotor = RumbleMotor(haptics, .default)
            }
        }
        updateControls(pad)
        status(true)
    }

    private func updateControls(_ pad: GCExtendedGamepad) {
        let l = pad.leftThumbstick
        let r = pad.rightThumbstick
        state.controls(lx: l.xAxis.value, ly: l.yAxis.value, rx: r.xAxis.value, ry: r.yAxis.value,
                       l2: pad.leftTrigger.value, r2: pad.rightTrigger.value) { buttons[$0]?.isPressed == true }
        if let dual = pad as? GCDualSenseGamepad {
            let first = dual.touchpadPrimary
            let second = dual.touchpadSecondary
            state.touch(secondary: false, x: first.xAxis.value, y: first.yAxis.value)
            state.touch(secondary: true, x: second.xAxis.value, y: second.yAxis.value)
        }
        send(state.input)
    }

    func rumble(left: UInt8, right: UInt8) {
        leftMotor?.set(rightMotor == nil ? max(left, right) : left)
        rightMotor?.set(right)
    }

    func triggers(_ effects: TriggerEffects) {
        guard let dual = controller?.extendedGamepad as? GCDualSenseGamepad else { return }
        effects.left.apply(to: dual.leftTrigger)
        effects.right.apply(to: dual.rightTrigger)
    }

    private func detach() {
        guard let previous = controller else { return }
        if let dual = previous.extendedGamepad as? GCDualSenseGamepad {
            dual.leftTrigger.setModeOff()
            dual.rightTrigger.setModeOff()
        }
        controller = nil
        previous.extendedGamepad?.valueChangedHandler = nil
        previous.motion?.valueChangedHandler = nil
        if activatedMotion { previous.motion?.sensorsActive = false }
        activatedMotion = false
        for (button, oldValue) in gestures { button.preferredSystemGestureState = oldValue }
        gestures.removeAll()
        buttons.removeAll()
        leftMotor?.shutdown()
        rightMotor?.shutdown()
        leftMotor = nil
        rightMotor = nil
        state = PadState()
        send(state.input)
    }
}
