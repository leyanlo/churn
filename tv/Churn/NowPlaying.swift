import ImageIO
import UIKit

final class NowPlaying: UIView {
    private let cover = UIImageView()
    private let title = UILabel()
    private let artist = UILabel()
    private var artworkID = 0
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
        for label in [title, artist] {
            label.textColor = .white
            label.layer.shadowOpacity = 0.8
            label.layer.shadowRadius = 5
            label.lineBreakMode = .byTruncatingTail
        }
        artist.textColor = .white.withAlphaComponent(0.85)
        let details = UIStackView(arrangedSubviews: [title, artist])
        details.axis = .vertical
        details.spacing = 5
        let row = UIStackView(arrangedSubviews: [cover, details])
        row.alignment = .center
        row.spacing = 24
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        // A hidden arranged image collapses to zero width.
        let square = cover.widthAnchor.constraint(equalTo: cover.heightAnchor)
        square.priority = .defaultHigh
        NSLayoutConstraint.activate([
            cover.heightAnchor.constraint(equalToConstant: 128), square,
            details.widthAnchor.constraint(equalToConstant: 625),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 32),
            row.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        clear()
    }

    required init?(coder: NSCoder) { fatalError() }

    func clear() {
        title.text = nil
        artist.text = nil
        title.isHidden = true
        artist.isHidden = true
        setArtwork(Data())
        hideAt = 0
        alpha = 0
    }

    func update(_ track: Track) {
        guard track.title != nil || track.artist != nil else { clear(); return }
        let changed = title.text != track.title || artist.text != track.artist
        title.text = track.title
        artist.text = track.artist
        title.isHidden = track.title?.isEmpty ?? true
        artist.isHidden = track.artist?.isEmpty ?? true
        if changed {
            setArtwork(Data())
            reveal()
        }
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
            if alpha != 0 { alpha = 0 }
            return
        }
        let content = !title.isHidden || !artist.isHidden || !cover.isHidden
        let target: CGFloat = content && (pinned || time < hideAt) ? 1 : 0
        if alpha != target {
            UIView.animate(withDuration: 0.4, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
                self.alpha = target
            }
        }
    }
}
