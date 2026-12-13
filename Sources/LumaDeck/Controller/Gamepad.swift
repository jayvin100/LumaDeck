import CTransport
import Foundation
import GameController
import Synchronization

/// One controller per session. Game Controller handles USB and already-paired
/// Bluetooth devices. The send callback must enqueue input without blocking.
@MainActor
final class Gamepad {
    private var send: (@Sendable (LDInput) -> Void)?
    private let status: (Bool) -> Void
    private var observers: [NSObjectProtocol] = []
    private var controller: GCController?
    private var buttons: [GCControllerButtonInput?] = []
    private var gestures: [(GCControllerButtonInput, GCControllerElement.SystemGestureState)] = []
    private var activatedMotion = false
    private var input: PadInput?
    private var previousQueue: DispatchQueue?
    private var leftMotor: RumbleMotor?
    private var rightMotor: RumbleMotor?

    init(status: @escaping (Bool) -> Void) {
        self.status = status
    }

    func start(send: @escaping @Sendable (LDInput) -> Void) {
        guard observers.isEmpty else { return }
        self.send = send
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
        send = nil
        detach()
        status(false)
    }

    private func selectController(excluding departing: GCController?) {
        guard let send else { return }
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
        let input = PadInput(send: send)
        self.input = input
        previousQueue = next.handlerQueue
        next.handlerQueue = input.queue
        buttons = PadInput.buttons(for: pad)
        for case let button? in buttons where button.isBoundToSystemGesture {
            gestures.append((button, button.preferredSystemGestureState))
            button.preferredSystemGestureState = .disabled
        }
        if let motion = next.motion, motion.sensorsRequireManualActivation && !motion.sensorsActive {
            motion.sensorsActive = true
            activatedMotion = true
        }
        input.observe(pad, buttons: buttons, motion: next.motion)
        if let haptics = next.haptics {
            let localities = haptics.supportedLocalities
            if localities.contains(.leftHandle) && localities.contains(.rightHandle) {
                leftMotor = RumbleMotor(haptics, .leftHandle)
                rightMotor = RumbleMotor(haptics, .rightHandle)
            } else {
                leftMotor = RumbleMotor(haptics, .default)
            }
        }
        status(true)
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
        input?.finish()
        input = nil
        for button in buttons { button?.pressedChangedHandler = nil }
        if let pad = previous.extendedGamepad {
            pad.leftTrigger.valueChangedHandler = nil
            pad.rightTrigger.valueChangedHandler = nil
            pad.leftThumbstick.valueChangedHandler = nil
            pad.rightThumbstick.valueChangedHandler = nil
        }
        if let dual = previous.extendedGamepad as? GCDualSenseGamepad {
            dual.touchpadPrimary.valueChangedHandler = nil
            dual.touchpadSecondary.valueChangedHandler = nil
            dual.leftTrigger.setModeOff()
            dual.rightTrigger.setModeOff()
        }
        controller = nil
        previous.motion?.valueChangedHandler = nil
        if let previousQueue { previous.handlerQueue = previousQueue }
        previousQueue = nil
        if activatedMotion { previous.motion?.sensorsActive = false }
        activatedMotion = false
        for (button, oldValue) in gestures { button.preferredSystemGestureState = oldValue }
        gestures.removeAll()
        buttons.removeAll()
        leftMotor?.shutdown()
        rightMotor?.shutdown()
        leftMotor = nil
        rightMotor = nil
    }
}

/// One attachment, even when the same controller reconnects. Game Controller
/// dispatches directly onto this queue. The only other writer is finish() on
/// main. Close and enqueue neutral as one operation before the attempt retires.
final class PadInput: Sendable {
    let queue = DispatchQueue(label: "LumaDeck.controller", qos: .userInteractive)
    private let state = Mutex<PadState?>(PadState())
    private let send: @Sendable (LDInput) -> Void

    init(send: @escaping @Sendable (LDInput) -> Void) {
        self.send = send
    }

    func update(_ change: (inout PadState) -> Void) {
        state.withLock { active in
            guard var current = active else { return }
            change(&current)
            active = current
            send(current.input)
        }
    }

    func finish() {
        state.withLock { active in
            guard active != nil else { return }
            active = nil
            send(PadState.neutral)
        }
    }

    static func buttons(for pad: GCExtendedGamepad) -> [GCControllerButtonInput?] {
        let dualSense = pad as? GCDualSenseGamepad
        // Positions mirror ChiakiControllerButton, including Options vs Create.
        return [
            pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY,
            pad.dpad.left, pad.dpad.right, pad.dpad.up, pad.dpad.down,
            pad.leftShoulder, pad.rightShoulder, pad.leftThumbstickButton, pad.rightThumbstickButton,
            pad.buttonMenu, pad.buttonOptions, dualSense?.touchpadButton, pad.buttonHome
        ]
    }

    // Install before sampling so a release during attachment cannot get lost.
    // Use each event's own values. Re-polling the whole profile from a delayed
    // callback can read a later release in place of a short press.
    func observe(_ pad: GCExtendedGamepad, buttons: [GCControllerButtonInput?], motion: GCMotion?) {
        update { initial in
            for (bit, button) in buttons.enumerated() {
                button?.pressedChangedHandler = { [self] _, _, pressed in
                    update { $0.button(bit, pressed: pressed) }
                }
            }
            pad.leftTrigger.valueChangedHandler = { [self] _, value, _ in
                update { $0.trigger(right: false, value: value) }
            }
            pad.rightTrigger.valueChangedHandler = { [self] _, value, _ in
                update { $0.trigger(right: true, value: value) }
            }
            let l = pad.leftThumbstick
            let r = pad.rightThumbstick
            l.valueChangedHandler = { [self] _, x, y in update { $0.stick(right: false, x: x, y: y) } }
            r.valueChangedHandler = { [self] _, x, y in update { $0.stick(right: true, x: x, y: y) } }
            initial.controls(lx: l.xAxis.value, ly: l.yAxis.value, rx: r.xAxis.value, ry: r.yAxis.value,
                             l2: pad.leftTrigger.value, r2: pad.rightTrigger.value) { buttons[$0]?.isPressed == true }
            if let dual = pad as? GCDualSenseGamepad {
                let first = dual.touchpadPrimary
                let second = dual.touchpadSecondary
                first.valueChangedHandler = { [self] _, x, y in update { $0.touch(secondary: false, x: x, y: y) } }
                second.valueChangedHandler = { [self] _, x, y in update { $0.touch(secondary: true, x: x, y: y) } }
                initial.touch(secondary: false, x: first.xAxis.value, y: first.yAxis.value)
                initial.touch(secondary: true, x: second.xAxis.value, y: second.yAxis.value)
            }
            motion?.valueChangedHandler = { [self] sample in
                let a = sample.acceleration
                let r = sample.rotationRate
                let q = sample.attitude
                let rotation = sample.hasRotationRate ? SIMD3(r.x, r.y, r.z) : .zero
                let attitude = sample.hasAttitude ? SIMD4(q.x, q.y, q.z, q.w) : nil
                update { $0.motion(acceleration: SIMD3(a.x, a.y, a.z), rotation: rotation, attitude: attitude) }
            }
        }
    }
}
