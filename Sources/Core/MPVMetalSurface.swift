import Foundation

#if canImport(UIKit) && canImport(QuartzCore)
import QuartzCore
import SwiftUI
import UIKit

/// 防止 MoltenVK 在切换/重建交换链时把 drawableSize 设为 1×1 导致闪烁或黑屏
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }
}

/// 承载 MPVMetalLayer 的 UIView，确保视图具备有效几何尺寸与 window 后再通知初始化 mpv
final class MPVMetalHostView: UIView {
    let metalLayer = MPVMetalLayer()
    var onSurfaceReady: ((MPVMetalLayer) -> Void)?
    private var didNotifyReady = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .black
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.contentsScale = UIScreen.main.nativeScale
        layer.addSublayer(metalLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLayerGeometry()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let screen = window?.screen {
            metalLayer.contentsScale = screen.nativeScale
        }
        updateLayerGeometry()
    }

    private func updateLayerGeometry() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        CATransaction.commit()

        guard !didNotifyReady,
              window != nil,
              bounds.width > 1,
              bounds.height > 1 else { return }
        didNotifyReady = true
        onSurfaceReady?(metalLayer)
    }
}

/// SwiftUI 视频宿主视图，用于将 MPVKit Metal 图层挂载到 PlayerView
struct MPVVideoSurfaceView: UIViewRepresentable {
    let controller: MPVPlaybackController

    func makeUIView(context: Context) -> MPVMetalHostView {
        let view = MPVMetalHostView()
        view.onSurfaceReady = { [weak controller] layer in
            controller?.attachLayer(layer)
        }
        return view
    }

    func updateUIView(_ uiView: MPVMetalHostView, context: Context) {
        uiView.onSurfaceReady = { [weak controller] layer in
            controller?.attachLayer(layer)
        }
    }
}
#endif
