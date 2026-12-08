import Foundation

/// Keep the previous shuffle cycle so Left and Right retrace the same path.
struct PresetRotation {
    private let count: Int
    private var order: [Int]
    private var cursor = 0
    private(set) var shuffled: Bool
    private(set) var locked = false
    private var due = 0.0

    var current: Int { order[cursor] }

    init(count: Int, shuffled: Bool) {
        self.count = count
        self.shuffled = shuffled
        order = Array(0..<count)
        if shuffled { order.shuffle() }
    }

    mutating func toggleShuffle() {
        let index = current
        shuffled.toggle()
        if shuffled {
            order = [index] + (0..<count).filter { $0 != index }.shuffled()
            cursor = 0
        } else {
            order = Array(0..<count)
            cursor = index
        }
    }

    mutating func toggleLock(at time: Double) {
        locked.toggle()
        restart(at: time)
    }

    mutating func restart(at time: Double) {
        due = time + 40
    }

    func shouldAdvance(at time: Double, playing: Bool, beat: Bool) -> Bool {
        !locked && count > 1 && time >= due && (!playing || beat || time >= due + 3)
    }

    mutating func step(_ direction: Int, at time: Double) {
        restart(at: time)
        guard count > 1 else { return }
        if !shuffled {
            cursor = (cursor + direction + count) % count
            return
        }
        if cursor + direction >= order.count {
            var cycle = Array(0..<count).shuffled()
            if cycle.first == current { cycle.swapAt(0, Int.random(in: 1..<count)) }
            order += cycle
            if order.count > 2 * count {
                order.removeFirst(count)
                cursor -= count
            }
        } else if cursor + direction < 0 {
            var cycle = Array(0..<count).shuffled()
            if cycle.last == current { cycle.swapAt(count - 1, Int.random(in: 0..<(count - 1))) }
            order = cycle + order.prefix(count)
            cursor += count
        }
        cursor += direction
    }
}

/// Detect bass attacks in 20 ms blocks of interleaved 44.1 kHz stereo.
struct BeatDetector {
    private var left: Float = 0
    private var right: Float = 0
    private var average: Float = 0
    private var previous: Float = 0
    private var cooldown = 10

    mutating func detect(_ samples: UnsafeBufferPointer<Int16>) -> Bool {
        var power: Float = 0
        for i in stride(from: 0, to: samples.count, by: 2) {
            // One-pole low-pass at about 160 Hz. Keep channels separate for out-of-phase audio.
            left += 0.0225 * (Float(samples[i]) - left)
            right += 0.0225 * (Float(samples[i + 1]) - right)
            power += left * left + right * right
        }
        power /= Float(samples.count)
        let attack = cooldown == 0 && power > max(64, average * 1.8) && power > previous * 1.35
        average += 0.045 * (power - average)
        previous = power
        cooldown = attack ? 11 : max(0, cooldown - 1)
        return attack
    }
}
