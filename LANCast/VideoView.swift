import SwiftUI
import AVFoundation
import UIKit

/// 承载 AVSampleBufferDisplayLayer 的视图，负责把解出来的画面按比例铺满。
struct VideoView: UIViewRepresentable {
    let player: H264Player

    func makeUIView(context: Context) -> VideoContainerView {
        let view = VideoContainerView()
        player.attach(view.displayLayer)
        return view
    }

    func updateUIView(_ uiView: VideoContainerView, context: Context) {}
}

final class VideoContainerView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer {
        // layerClass 已指定类型，这里一定成立
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
        isUserInteractionEnabled = false
    }
}
