// AnyAnime/IntroVideoView.swift
import SwiftUI
import AVFoundation

struct IntroVideoView: UIViewControllerRepresentable {
    let finished: () -> Void
    func makeUIViewController(context: Context) -> IntroVideoController { IntroVideoController(finished: finished) }
    func updateUIViewController(_ controller: IntroVideoController, context: Context) {}
    static func dismantleUIViewController(_ controller: IntroVideoController, coordinator: ()) { controller.stop() }
}

final class IntroVideoController: UIViewController {
    private let finished: () -> Void
    private var player: AVPlayer?
    private var surface: AVPlayerLayer?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var deadline: DispatchWorkItem?
    private var completed = false

    init(finished: @escaping () -> Void) {
        self.finished = finished
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let url = Bundle.main.url(forResource: "Intro", withExtension: "mp4") else {
            complete()
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        self.player = player

        let surface = AVPlayerLayer(player: player)
        surface.backgroundColor = UIColor.black.cgColor
        surface.videoGravity = .resizeAspect
        surface.opacity = 0
        self.surface = surface
        view.layer.addSublayer(surface)

        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] playerItem, _ in
            DispatchQueue.main.async {
                guard let self, !self.completed else { return }
                switch playerItem.status {
                case .readyToPlay:
                    self.surface?.opacity = 1
                case .failed:
                    self.complete()
                default:
                    break
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.complete()
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.complete()
        }
        let deadline = DispatchWorkItem { [weak self] in self?.complete() }
        self.deadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: deadline)
        player.play()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let maxW = min(bounds.width * 0.90, 560)
        let maxH = min(bounds.height * 0.60, maxW * 9.0 / 16.0)
        surface?.frame = CGRect(
            x: (bounds.width - maxW) / 2,
            y: (bounds.height - maxH) / 2,
            width: maxW,
            height: maxH
        )
    }

    private func complete() {
        guard !completed else { return }
        completed = true
        stop()
        DispatchQueue.main.async(execute: finished)
    }

    func stop() {
        deadline?.cancel()
        deadline = nil
        statusObserver?.invalidate()
        statusObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
            self.failureObserver = nil
        }
    }
}
