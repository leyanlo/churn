import AVFoundation
import GLKit
import UIKit

@main
final class App: UIResponder, UIApplicationDelegate {
    func application(_ app: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = Scene.self
        return config
    }
}

final class Scene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let screen = Screen()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = screen
        self.window = window
        window.makeKeyAndVisible()
    }
    func sceneDidBecomeActive(_ scene: UIScene) { screen.start() }
    func sceneWillResignActive(_ scene: UIScene) { screen.stop() }
}

final class Screen: UIViewController, GLKViewDelegate {
    #if DIRECT
    private let bridge = DirectReceiver()
    #else
    private let bridge = Bridge()
    #endif
    private var link: CADisplayLink?
    private var renderer: OpaquePointer?
    private var canvas: GLKView!
    private var reconnect: Timer?
    private lazy var rotation = PresetRotation(count: presets.count,
        shuffled: UserDefaults.standard.object(forKey: "shufflePresets") as? Bool ?? true)
    private var detector = BeatDetector()
    private var playing = false
    private var connected = false
    private var hideNotice: Timer?
    private let presets = ["Presets", "Presets/Community"]
        .flatMap { Bundle.main.urls(forResourcesWithExtension: "milk", subdirectory: $0) ?? [] }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    private let status = UILabel()
    private let detail = UILabel()
    private let nowPlaying = NowPlaying()
    private let panel = UIStackView()
    private let notice = UILabel()
    private let shade = CAGradientLayer()
    private var preview = [Float](repeating: 0, count: 512)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        if let context = EAGLContext(api: .openGLES3) {
            canvas = GLKView(frame: view.bounds, context: context)
            canvas.delegate = self
            canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            canvas.enableSetNeedsDisplay = false
            view.addSubview(canvas)
        }
        shade.colors = [UIColor.black.withAlphaComponent(0.88).cgColor, UIColor.clear.cgColor]
        shade.startPoint = CGPoint(x: 0, y: 0.75)
        shade.endPoint = CGPoint(x: 0.9, y: 0.25)
        view.layer.addSublayer(shade)
        panel.axis = .vertical
        panel.alignment = .leading
        panel.spacing = 16
        panel.translatesAutoresizingMaskIntoConstraints = false
        let title = UILabel()
        title.text = "Churn"
        title.font = .systemFont(ofSize: 90, weight: .bold)
        status.font = .systemFont(ofSize: 40, weight: .medium)
        detail.font = .systemFont(ofSize: 32)
        detail.numberOfLines = 2
        nowPlaying.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(nowPlaying)
        notice.font = .systemFont(ofSize: 30, weight: .medium)
        notice.numberOfLines = 2
        notice.translatesAutoresizingMaskIntoConstraints = false
        notice.layer.shadowOpacity = 1
        notice.layer.shadowRadius = 8
        for label in [title, status, detail, notice] { label.textColor = .white }
        detail.textColor = .white.withAlphaComponent(0.83)
        [title, status, detail].forEach(panel.addArrangedSubview)
        panel.setCustomSpacing(36, after: title)
        view.addSubview(panel)
        view.addSubview(notice)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 32),
            panel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, multiplier: 0.78),
            notice.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            notice.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -32),
            notice.topAnchor.constraint(equalTo: safe.topAnchor, constant: 16),
            nowPlaying.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            nowPlaying.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            nowPlaying.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            nowPlaying.heightAnchor.constraint(equalToConstant: 380)
        ])
        bridge.onTrack = { [weak self] in self?.nowPlaying.update($0) }
        bridge.onArtwork = { [weak self] in self?.nowPlaying.setArtwork($0) }
        bridge.onReady = { [weak self] in
            self?.connected = true
            self?.showStatus()
        }
        bridge.onDisconnect = { [weak self] in self?.retry() }
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = direction
            view.addGestureRecognizer(swipe)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        shade.frame = view.bounds
        canvas?.contentScaleFactor = min(1, 1920 / max(1, view.bounds.width))
    }

    func start() {
        loadViewIfNeeded()
        guard link == nil else { return }
        guard let canvas, !presets.isEmpty, EAGLContext.setCurrent(canvas.context) else {
            status.text = "Visualizer unavailable"
            return
        }
        if renderer == nil {
            renderer = projectm_create()
            guard let renderer else { status.text = "Couldn’t start projectM"; return }
            projectm_set_preset_locked(renderer, true)
            projectm_set_soft_cut_duration(renderer, 2)
            projectm_set_fps(renderer, 60)
            projectm_set_preset_switch_failed_event_callback(renderer, { _, _, pointer in
                guard let pointer else { return }
                let screen = Unmanaged<Screen>.fromOpaque(pointer).takeUnretainedValue()
                screen.message("Couldn’t load this preset")
            }, Unmanaged.passUnretained(self).toOpaque())
            canvas.bindDrawable()
            resize()
            change(0, announce: false)
        }
        rotation.restart(at: CACurrentMediaTime())
        let display = CADisplayLink(target: self, selector: #selector(tick))
        display.add(to: .main, forMode: .common)
        link = display
        connect()
    }

    private func connect() {
        showStatus()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            try bridge.start()
        } catch { retry() }
    }

    private func retry() {
        bridge.stop()
        connected = false
        nowPlaying.clear()
        playing = false
        showStatus()
        #if DIRECT
        detail.text = "Check local network access in Settings."
        #else
        detail.text = "Check the media server and local network access."
        #endif
        reconnect?.invalidate()
        reconnect = .scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in self?.connect() }
    }

    func stop() {
        reconnect?.invalidate()
        link?.invalidate()
        link = nil
        bridge.stop()
        connected = false
        nowPlaying.clear()
        playing = false
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func showStatus() {
        panel.isHidden = playing
        shade.isHidden = playing
        UIApplication.shared.isIdleTimerDisabled = playing
        #if DIRECT
        let waiting = "Starting AirPlay receiver…"
        #else
        let waiting = "Connecting to your media server…"
        #endif
        status.text = connected ? "Choose Churn in AirPlay on your iPhone" : waiting
        detail.text = nil
    }

    private func message(_ text: String) {
        notice.text = text
        hideNotice?.invalidate()
        hideNotice = .scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.notice.text = nil }
    }

    private func change(_ step: Int, announce: Bool = true) {
        guard let renderer else { return }
        rotation.step(step, at: CACurrentMediaTime())
        EAGLContext.setCurrent(canvas.context)
        let file = presets[rotation.current]
        if announce { message(file.deletingPathExtension().lastPathComponent) }
        projectm_load_preset_file(renderer, file.path, step != 0)
    }

    @objc private func swiped(_ sender: UISwipeGestureRecognizer) {
        change(sender.direction == .left ? 1 : -1)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        switch presses.first?.type {
        case .rightArrow: change(1)
        case .leftArrow: change(-1)
        case .select: nowPlaying.reveal()
        case .downArrow:
            message(nowPlaying.togglePinned() ? "Now Playing always visible" : "Now Playing hides after 8 seconds")
        case .upArrow:
            rotation.toggleLock(at: CACurrentMediaTime())
            message(rotation.locked ? "Preset locked" : "Auto-advance on")
        case .playPause:
            rotation.toggleShuffle()
            UserDefaults.standard.set(rotation.shuffled, forKey: "shufflePresets")
            message(rotation.shuffled ? "Shuffle on" : "Shuffle off")
        default: super.pressesBegan(presses, with: event)
        }
    }

    @objc private func tick(_ display: CADisplayLink) {
        guard let renderer else { return }
        var beat = false
        let live = bridge.render(at: display.targetTimestamp) { bytes in
            // Feed projectM in chunks smaller than its 576-sample analysis window.
            bytes.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                if detector.detect(samples) { beat = true }
                for start in stride(from: 0, to: samples.count / 2, by: 441) {
                    projectm_pcm_add_int16(renderer, samples.baseAddress! + start * 2,
                                           UInt32(min(441, samples.count / 2 - start)), PROJECTM_STEREO)
                }
            }
        }
        if live != playing {
            playing = live
            rotation.restart(at: display.timestamp)
            if live { nowPlaying.reveal() } else { detector = BeatDetector() }
            showStatus()
        }
        if rotation.shouldAdvance(at: display.timestamp, playing: live, beat: beat) {
            change(1, announce: false)
        }
        nowPlaying.render(at: display.timestamp, playing: live)
        if !live {
            let t = display.timestamp
            for i in preview.indices {
                let x = Double(i) / 512
                preview[i] = Float(0.38 * sin(31*x + t*3) + 0.17 * sin(83*x - t*4))
            }
            projectm_pcm_add_float(renderer, preview, UInt32(preview.count), PROJECTM_MONO)
        }
        canvas.display()
    }

    private var size = CGSize.zero
    private func resize() {
        let current = CGSize(width: canvas.drawableWidth, height: canvas.drawableHeight)
        if current != size {
            size = current
            projectm_set_window_size(renderer, Int(size.width), Int(size.height))
        }
    }

    func glkView(_ view: GLKView, drawIn rect: CGRect) {
        resize()
        projectm_opengl_render_frame(renderer)
    }

    deinit {
        if let renderer {
            EAGLContext.setCurrent(canvas.context)
            projectm_destroy(renderer)
        }
    }
}
