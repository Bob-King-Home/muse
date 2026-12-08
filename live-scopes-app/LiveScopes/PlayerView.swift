import AVFoundation
import SwiftUI

/// 持有播放器画面的 AVPlayerLayer，画中画控制器要挂在它上面（弱引用，不拥有画面）。
final class PlayerLayerStore {
    weak var layer: AVPlayerLayer?
}

/// AVPlayer 的画面（AVPlayerLayer），用来播直播流。
struct PlayerView: UIViewRepresentable {
    let player: AVPlayer
    var layerStore: PlayerLayerStore? = nil

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.player = player
        layerStore?.layer = view.layer as? AVPlayerLayer
        return view
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        uiView.player = player
        layerStore?.layer = uiView.layer as? AVPlayerLayer
    }
}

final class PlayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    var player: AVPlayer? {
        get { (layer as? AVPlayerLayer)?.player }
        set {
            (layer as? AVPlayerLayer)?.player = newValue
            (layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
        }
    }
}
