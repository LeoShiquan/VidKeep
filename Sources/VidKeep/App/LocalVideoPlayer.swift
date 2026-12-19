import AppKit
import AVKit
import VideoToolbox

@MainActor final class LocalVideoPlayer: NSObject, NSWindowDelegate {
    private static let registerVideoDecoder: Void = VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
    private var window: NSWindow?
    private let videoView = AVPlayerView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var itemStatus: NSKeyValueObservation?
    private var playbackFailure: NSObjectProtocol?

    /// False means no regular local file was available. Decoder failures are shown in the player.
    @discardableResult
    func open(_ file: URL) -> Bool {
        guard file.isFileURL, file.host?.isEmpty != false || file.host?.lowercased() == "localhost",
              (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return false }
        _ = Self.registerVideoDecoder
        let win = window ?? makeWindow()
        stopPlayback()
        status.stringValue = "正在打开视频…"
        status.isHidden = false
        let item = AVPlayerItem(url: file)
        let player = AVPlayer(playerItem: item)
        videoView.player = player
        itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async { [weak self, weak item] in
                guard let self, let item, self.videoView.player?.currentItem === item else { return }
                switch item.status {
                case .readyToPlay: self.status.isHidden = true
                case .failed: self.showError(item.error)
                default: break
                }
            }
        }
        playbackFailure = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] notice in
            let error = notice.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            DispatchQueue.main.async { [weak self, weak item] in
                guard let self, let item, self.videoView.player?.currentItem === item else { return }
                self.showError(error ?? item.error)
            }
        }
        win.title = file.lastPathComponent
        if win.isMiniaturized { win.deminiaturize(nil) }
        win.makeKeyAndOrderFront(nil)
        player.play()
        return true
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === window else { return }
        stopPlayback()
        window = nil
    }

    private func stopPlayback() {
        itemStatus?.invalidate()
        itemStatus = nil
        if let playbackFailure { NotificationCenter.default.removeObserver(playbackFailure) }
        playbackFailure = nil
        videoView.player?.pause()
        videoView.player?.replaceCurrentItem(with: nil)
        videoView.player = nil
    }

    private func showError(_ error: Error?) {
        videoView.player?.pause()
        status.stringValue = "此 Mac 无法播放这段视频。" + (error.map { "\n" + $0.localizedDescription } ?? "")
        status.isHidden = false
        NSAccessibility.post(element: status, notification: .valueChanged)
    }

    private func makeWindow() -> NSWindow {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 480),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 320, height: 220)
        win.identifier = .init("CunpianLocalVideoPlayer")
        win.delegate = self
        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        win.contentView = content
        videoView.controlsStyle = .floating
        videoView.videoGravity = .resizeAspect
        videoView.showsFullScreenToggleButton = true
        status.textColor = .white
        status.alignment = .center
        status.maximumNumberOfLines = 4
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [videoView as NSView, status] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            videoView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            videoView.topAnchor.constraint(equalTo: content.topAnchor),
            videoView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            status.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            status.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 20),
            status.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20)
        ])
        win.center()
        window = win
        return win
    }
}
