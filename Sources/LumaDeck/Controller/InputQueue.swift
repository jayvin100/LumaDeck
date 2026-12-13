import CTransport

/// One transport drain per attempt. The caller serializes enqueue and take,
/// including scheduling the drain when enqueue returns true.
struct InputQueue {
    static let capacity = 32
    private var pending: [LDInput] = []
    private var lastTaken: LDInput?
    private var draining = false

    mutating func enqueue(_ input: LDInput) -> Bool {
        if let previous = pending.last ?? lastTaken {
            if input.sameHistory(as: previous) {
                if input.sameMotion(as: previous) { return false }
                // Keep the latest sticks and sensors between history changes.
                if !pending.isEmpty { pending.removeLast() }
            } else if pending.count == 1, lastTaken?.sameHistory(as: previous) == true {
                // A motion-only update needn't delay the next control change.
                pending.removeLast()
            }
        }
        // Under pressure discard intermediate trigger or contact movement
        // before sacrificing a button edge, trigger release or finger lift.
        // A queue of all distinct transitions still keeps the newest states.
        if pending.count == Self.capacity {
            let redundant = pending.indices.first { i in
                let next = i + 1 < pending.count ? pending[i + 1] : input
                return pending[i].sameEdges(as: next)
            }
            pending.remove(at: redundant ?? 0)
        }
        pending.append(input)
        guard !draining else { return false }
        draining = true
        return true
    }

    mutating func take() -> LDInput? {
        guard !pending.isEmpty else {
            // Stay armed through the last send. Input arriving during that
            // call belongs to this drain until it observes an empty queue.
            draining = false
            return nil
        }
        lastTaken = pending.removeFirst()
        return lastTaken
    }
}

private extension LDInput {
    // libchiaki records each change to a button, analog trigger or active touch.
    func sameHistory(as other: LDInput) -> Bool {
        buttons == other.buttons && l2 == other.l2 && r2 == other.r2 &&
        touch0 == other.touch0 && (touch0 < 0 || (x0 == other.x0 && y0 == other.y0)) &&
        touch1 == other.touch1 && (touch1 < 0 || (x1 == other.x1 && y1 == other.y1))
    }

    func sameEdges(as other: LDInput) -> Bool {
        buttons == other.buttons && (l2 == 0) == (other.l2 == 0) && (r2 == 0) == (other.r2 == 0) &&
        touch0 == other.touch0 && touch1 == other.touch1
    }

    func sameMotion(as other: LDInput) -> Bool {
        lx == other.lx && ly == other.ly && rx == other.rx && ry == other.ry &&
        gyroX == other.gyroX && gyroY == other.gyroY && gyroZ == other.gyroZ &&
        accelX == other.accelX && accelY == other.accelY && accelZ == other.accelZ &&
        qx == other.qx && qy == other.qy && qz == other.qz && qw == other.qw
    }
}
