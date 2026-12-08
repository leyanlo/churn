import ImageIO
import UIKit

final class NowPlaying: UIView {
    private let cover = UIImageView()
    private let title = UILabel()
    private let artist = UILabel()
    private let timeline = UIStackView()
    private let elapsed = UILabel()
    private let duration = UILabel()
    private let bar = UIProgressView(progressViewStyle: .default)
    private var artworkID = 0
    private var position = 0.0
    private var length: Double?
    private var lastFrame: CFTimeInterval?
    private var hideAt = 0.0
    private var pinned = UserDefaults.standard.bool(forKey: "pinNowPlaying")

    override class var layerClass: AnyClass { CAGradientLayer.self }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        alpha = 0
        let gradient = layer as! CAGradientLayer
        gradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.8).cgColor]
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.layer.cornerRadius = 15
        cover.layer.cornerCurve = .continuous
        cover.isHidden = true
        title.font = .systemFont(ofSize: 40, weight: .semibold)
        artist.font = .systemFont(ofSize: 31, weight: .medium)
        for label in [title, artist, elapsed, duration] {
            label.textColor = .white
            label.layer.shadowOpacity = 0.8
            label.layer.shadowRadius = 5
            label.lineBreakMode = .byTruncatingTail
        }
        artist.textColor = .white.withAlphaComponent(0.85)
        for label in [elapsed, duration] {
            label.font = .monospacedDigitSystemFont(ofSize: 23, weight: .medium)
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        bar.progressTintColor = .white
        bar.trackTintColor = .white.withAlphaComponent(0.3)
        timeline.spacing = 15
        timeline.alignment = .center
        [elapsed, bar, duration].forEach(timeline.addArrangedSubview)
        let details = UIStackView(arrangedSubviews: [title, artist, timeline])
        details.axis = .vertical
        details.spacing = 3
        details.setCustomSpacing(12, after: artist)
        let row = UIStackView(arrangedSubviews: [cover, details])
        row.alignment = .center
        row.spacing = 28
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        // A hidden arranged image collapses to zero width.
        let square = cover.widthAnchor.constraint(equalTo: cover.heightAnchor)
        square.priority = .defaultHigh
        NSLayoutConstraint.activate([
            cover.heightAnchor.constraint(equalToConstant: 150), square,
            details.widthAnchor.constraint(equalToConstant: 625),
            bar.heightAnchor.constraint(equalToConstant: 5),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 32),
            row.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        clear()
    }

    required init?(coder: NSCoder) { fatalError() }

    func clear() {
        lastFrame = nil
        title.text = nil
        artist.text = nil
        title.isHidden = true
        artist.isHidden = true
        setArtwork(Data())
        length = nil
        timeline.isHidden = true
        position = 0
        hideAt = 0
        alpha = 0
    }

    func update(_ track: Track) {
        if track.title == nil, track.artist == nil, let seconds = track.elapsed, let total = track.duration {
            position = seconds
            length = total
            updateTime()
            return
        }
        guard track.title != nil || track.artist != nil else { clear(); return }
        let changed = title.text != track.title || artist.text != track.artist
        title.text = track.title
        artist.text = track.artist
        title.isHidden = track.title?.isEmpty ?? true
        artist.isHidden = track.artist?.isEmpty ?? true
        if changed {
            setArtwork(Data())
            position = track.elapsed ?? 0
            length = track.duration
            reveal()
        } else if let total = track.duration {
            length = total
        }
        updateTime()
    }

    func setArtwork(_ data: Data) {
        artworkID += 1
        let id = artworkID
        cover.image = nil
        cover.isHidden = true
        guard !data.isEmpty else { return }
        // Decode a thumbnail off the audio and rendering queue. Ignore late results.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 320
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, id == self.artworkID else { return }
                self.cover.image = UIImage(cgImage: image)
                self.cover.isHidden = false
            }
        }
    }

    func reveal() {
        hideAt = CACurrentMediaTime() + 8
    }

    func togglePinned() -> Bool {
        pinned.toggle()
        UserDefaults.standard.set(pinned, forKey: "pinNowPlaying")
        reveal()
        return pinned
    }

    func render(at time: CFTimeInterval, playing: Bool) {
        guard playing else {
            lastFrame = nil
            if alpha != 0 { alpha = 0 }
            return
        }
        if let lastFrame {
            position += max(0, time - lastFrame)
        } else {
            reveal()
        }
        lastFrame = time
        let content = !title.isHidden || !artist.isHidden || !timeline.isHidden || !cover.isHidden
        let target: CGFloat = content && (pinned || time < hideAt) ? 1 : 0
        if alpha != target {
            UIView.animate(withDuration: 0.4, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
                self.alpha = target
            }
        }
        if target > 0 { updateTime() }
    }

    private func updateTime() {
        guard let length, length > 0 else { timeline.isHidden = true; return }
        let current = min(position, length)
        let text = Self.clock(Int(current))
        if elapsed.text != text { elapsed.text = text }
        let total = Self.clock(Int(length))
        if duration.text != total { duration.text = total }
        bar.progress = Float(current / length)
        timeline.isHidden = false
    }

    private static func clock(_ seconds: Int) -> String {
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
