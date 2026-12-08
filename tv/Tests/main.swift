import Foundation

for count in [1, 2, 51] {
    var rotation = PresetRotation(count: count, shuffled: true)
    var previous: Int?
    for _ in 0..<5 {
        var seen = Set<Int>()
        for _ in 0..<count {
            let current = rotation.current
            if count > 1 { precondition(previous != current) }
            precondition(seen.insert(current).inserted)
            rotation.step(1, at: 0)
            let next = rotation.current
            rotation.step(-1, at: 0)
            precondition(rotation.current == current)
            rotation.step(1, at: 0)
            precondition(rotation.current == next)
            previous = current
        }
        precondition(seen == Set(0..<count))
    }
    let selected = rotation.current
    rotation.toggleShuffle()
    precondition(rotation.current == selected)
    rotation.step(-1, at: 0)
    precondition(rotation.current == (selected + count - 1) % count)
    rotation.toggleShuffle()
    let start = rotation.current
    rotation.step(-1, at: 0)
    rotation.step(1, at: 0)
    precondition(rotation.current == start)
}

// A sustained note should not trigger the transition. A new kick should,
// even with opposite phases in the stereo channels or a quiet phone volume.
for amplitude in [80, 12_000] {
    var detector = BeatDetector()
    var rotation = PresetRotation(count: 3, shuffled: true)
    rotation.restart(at: 0)
    var transitions = [Int]()
    for block in 0..<2170 {
        var pcm = [Int16]()
        for frame in 0..<882 {
            let t = Double(frame) / 44100
            let kick = block == 1990 || block == 2020
            let value = Int16(Double(amplitude) * (kick ? sin(2 * .pi * 100 * t) : 0.2 * sin(2 * .pi * 400 * t)))
            pcm.append(value)
            pcm.append(-value)
        }
        let beat = pcm.withUnsafeBufferPointer { detector.detect($0) }
        let time = Double(block) / 50
        if rotation.shouldAdvance(at: time, playing: true, beat: beat) {
            transitions.append(block)
            rotation.step(1, at: time)
        }
    }
    precondition(transitions == [2020])
    precondition(!rotation.shouldAdvance(at: 83, playing: true, beat: false))
    precondition(rotation.shouldAdvance(at: 84, playing: true, beat: false))
    rotation.toggleLock(at: 85)
    precondition(!rotation.shouldAdvance(at: 140, playing: true, beat: true))
    rotation.toggleLock(at: 141)
    precondition(!rotation.shouldAdvance(at: 142, playing: true, beat: true))
    precondition(rotation.shouldAdvance(at: 181, playing: false, beat: false))
}
print("Shuffle, navigation, beat timing, fallback, and lock checks passed.")
