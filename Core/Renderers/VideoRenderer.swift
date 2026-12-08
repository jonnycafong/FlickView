import AVFoundation
import AVKit
import SwiftUI

/// 视频渲染：原生 AVPlayerView（macOS 硬件解码，支持进度条、音量、倍速、画中画、空格暂停/播放；切页自动停播释放）
final class VideoRenderer: BaseCardRenderer {
    init(caches: RenderCaches) {
        super.init(kind: .video, badge: "VID", caches: caches)
    }

    override func makeView(for file: URL) -> AnyView {
        AnyView(VideoPlayerView(file: file, autoPlay: true))
    }
}

struct VideoPlayerView: View {
    let file: URL
    var autoPlay: Bool = true

    var body: some View {
        #if os(macOS)
        MacVideoPlayerHost(file: file, autoPlay: autoPlay)
            .background(Color.black)
        #else
        VideoPlayer(player: AVPlayer(url: file))
        #endif
    }
}

#if os(macOS)
private struct MacVideoPlayerHost: NSViewRepresentable {
    let file: URL
    let autoPlay: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = false
        view.showsSharingServiceButton = false
        view.allowsPictureInPicturePlayback = true
        view.videoGravity = .resizeAspect
        context.coordinator.attach(file: file, autoPlay: autoPlay, to: view)
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if context.coordinator.currentFile != file {
            context.coordinator.attach(file: file, autoPlay: autoPlay, to: nsView)
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.detach(from: nsView)
    }

    final class Coordinator {
        var currentFile: URL?
        private var player: AVPlayer?
        private var spaceToken: NSObjectProtocol?

        func attach(file: URL, autoPlay: Bool, to view: AVPlayerView) {
            detach(from: view)
            currentFile = file
            let player = AVPlayer(url: file)
            self.player = player
            view.player = player
            if autoPlay {
                player.play()
            }
            spaceToken = NotificationCenter.default.addObserver(
                forName: .flickviewToggleVideoPlayPause,
                object: nil,
                queue: .main
            ) { [weak player] _ in
                guard let player else { return }
                if player.timeControlStatus == .playing {
                    player.pause()
                } else {
                    player.play()
                }
            }
        }

        func detach(from view: AVPlayerView) {
            if let spaceToken {
                NotificationCenter.default.removeObserver(spaceToken)
                self.spaceToken = nil
            }
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            view.player = nil
            currentFile = nil
        }

        deinit {
            if let spaceToken {
                NotificationCenter.default.removeObserver(spaceToken)
            }
            player?.pause()
            player?.replaceCurrentItem(with: nil)
        }
    }
}
#endif
