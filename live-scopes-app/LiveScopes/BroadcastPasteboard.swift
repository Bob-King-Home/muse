import Foundation
import UIKit

/// 剪贴板通道：广播扩展和主 App 之间传示波器画面的兜底路。
/// 背景：App Groups 共享容器在 SideStore + 免费证书重签时会被去掉，
/// v2.0 虽然把权限写进了包，云端模拟器里容器显示“正常”，
/// 真机上 SideStore 重签完还是“打不开”。所以容器不能再当唯一通道。
/// 同名剪贴板（UIPasteboard(name:create:)）不需要任何权限、不用 entitlement，
/// 同一个 team 的 App 和扩展共享，免费证书也能用。
///
/// 两个剪贴板，分开用，互相不抢内容：
/// - frames：扩展 → 主 App 的示波器画面（JPEG + 序号）
/// - selection：主 App → 扩展的用户选择（示波器种类、波形模式）
///   容器打不开时，共享 UserDefaults 也是各进程自己的，选了哪种示波器传不过去，
///   所以选择也走剪贴板。
///
/// 注意：setItems 是整体替换，写之前先读出现有的 item，把自己的键并进去再写回，
/// 别把同一块剪贴板里的别的键清掉。所有方法都不抛异常，写失败就悄悄跳过。
enum BroadcastPasteboard {
    static let framesName = "com.example.livescopes.frames"
    static let selectionName = "com.example.livescopes.selection"

    /// 画面 JPEG 的 UTI（自定义类型，只在我们自己的剪贴板里用）
    static let frameImageUTI = "com.example.livescopes.frame-jpeg"
    /// 画面序号的 UTI（主 App 靠它判断是不是新帧；和共享容器那路共用同一个序号）
    static let frameSequenceUTI = "com.example.livescopes.frame-seq"
    /// 选择的示波器种类 UTI
    static let selectionKindUTI = "com.example.livescopes.sel-kind"
    /// 选择的波形模式 UTI
    static let selectionModeUTI = "com.example.livescopes.sel-mode"

    /// 画面宽度：沿用小窗内容宽度 360（原图 480×360，4:3 不变）
    static let frameWidth: CGFloat = 360
    static let frameHeight: CGFloat = 270
    /// JPEG 质量：0.6，360×270 一张约 20–40KB，5fps 也没压力
    static let jpegQuality: CGFloat = 0.6

    struct Frame {
        let image: UIImage
        let sequence: Int
    }

    private static var framesBoard: UIPasteboard? {
        UIPasteboard(name: UIPasteboard.Name(framesName), create: true)
    }

    private static var selectionBoard: UIPasteboard? {
        UIPasteboard(name: UIPasteboard.Name(selectionName), create: true)
    }

    // MARK: - 画面（扩展写，主 App 读）

    /// 扩展每帧调一次：把算好的示波器图缩到 360 宽、压成 JPEG 写进剪贴板。
    /// 和共享容器那路共用同一个序号，主 App 按序号认新帧。
    static func writeFrame(cgImage: CGImage, sequence: Int) {
        guard let board = framesBoard,
              let jpeg = jpegData(from: cgImage),
              let seqData = String(sequence).data(using: .utf8) else { return }
        var item = board.items.first ?? [:]
        item[frameImageUTI] = jpeg
        item[frameSequenceUTI] = seqData
        board.setItems([item], options: [:])
    }

    /// 主 App 读最新一帧；没有、坏了、序号读不出来都返回 nil。
    static func readFrame() -> Frame? {
        guard let item = framesBoard?.items.first,
              let jpeg = item[frameImageUTI] as? Data,
              let seqData = item[frameSequenceUTI] as? Data,
              let seqString = String(data: seqData, encoding: .utf8),
              let sequence = Int(seqString),
              let image = UIImage(data: jpeg) else { return nil }
        return Frame(image: image, sequence: sequence)
    }

    /// 扩展停播时清掉最后一帧，免得主 App 拿旧图当新画面。
    static func clearFrame() {
        framesBoard?.items = []
    }

    // MARK: - 选择（主 App 写，扩展读）

    /// 用户在悬浮页改了示波器种类/波形模式就调一次。
    static func writeSelection(kind: FloatingScopeKind, mode: FloatingWaveformMode) {
        guard let board = selectionBoard,
              let kindData = kind.rawValue.data(using: .utf8),
              let modeData = mode.rawValue.data(using: .utf8) else { return }
        var item = board.items.first ?? [:]
        item[selectionKindUTI] = kindData
        item[selectionModeUTI] = modeData
        board.setItems([item], options: [:])
    }

    /// 扩展每帧读一次；没有或坏了返回 nil（就用默认的组合+亮度波形）。
    static func readSelection() -> (kind: FloatingScopeKind, mode: FloatingWaveformMode)? {
        guard let item = selectionBoard?.items.first,
              let kindData = item[selectionKindUTI] as? Data,
              let modeData = item[selectionModeUTI] as? Data,
              let kindRaw = String(data: kindData, encoding: .utf8),
              let modeRaw = String(data: modeData, encoding: .utf8),
              let kind = FloatingScopeKind(rawValue: kindRaw),
              let mode = FloatingWaveformMode(rawValue: modeRaw) else { return nil }
        return (kind, mode)
    }

    // MARK: - 编码

    static func jpegData(from cgImage: CGImage) -> Data? {
        let size = CGSize(width: frameWidth, height: frameHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: size))
        }
        return image.jpegData(compressionQuality: jpegQuality)
    }

    // MARK: - 调试图

    /// 调试图：启动参数 -TestPasteboardFrame 时，App 启动时往剪贴板写一张假示波器图。
    /// 模拟器里没有真广播扩展，这样也能验证主 App 这一侧的剪贴板读帧路径。
    /// 真机上永远不带这个参数，不影响使用。
    static func writeTestFrame() {
        let size = CGSize(width: frameWidth, height: frameHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.black.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            // 假波形：一条绿色正弦轨迹
            cg.setStrokeColor(UIColor(red: 0, green: 0.9, blue: 0.4, alpha: 1).cgColor)
            cg.setLineWidth(2)
            cg.beginPath()
            for x in stride(from: CGFloat(0), through: size.width, by: 2) {
                let y = size.height * 0.45 + sin(x / size.width * .pi * 4) * size.height * 0.25
                if x == 0 { cg.move(to: CGPoint(x: x, y: y)) } else { cg.addLine(to: CGPoint(x: x, y: y)) }
            }
            cg.strokePath()
            // 假矢量圈
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.5).cgColor)
            cg.setLineWidth(1)
            cg.strokeEllipse(in: CGRect(x: size.width - 100, y: 20, width: 80, height: 80))
            // 文字：说明这是测试帧
            let text = "剪贴板测试帧" as NSString
            text.draw(at: CGPoint(x: 16, y: size.height - 36), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 20),
                .foregroundColor: UIColor.white,
            ])
        }
        guard let board = framesBoard,
              let jpeg = image.jpegData(compressionQuality: jpegQuality),
              let seqData = "1".data(using: .utf8) else { return }
        var item = board.items.first ?? [:]
        item[frameImageUTI] = jpeg
        item[frameSequenceUTI] = seqData
        board.setItems([item], options: [:])
    }
}
