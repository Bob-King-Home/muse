import ReplayKit
import SwiftUI
import UIKit

/// 系统录屏选择器的程序化触发器。
///
/// 为什么不用透明覆盖那套：RPSystemBroadcastPickerView 里面真正能点的只是一个固定大小的
/// 圆形按钮，把它放大、盖透明层都扩不大可点区域——v1.1 的 60×44、v1.8 的整行覆盖都栽在这上面，
/// 用户点绿条边上永远没反应。
/// 可靠做法：界面上放一个普通大按钮，点了去按选择器内部那个按钮（sendActions），
/// 系统列表照样弹出来；按不到就直接给一句提示，不会悄悄没反应。
/// 选择器本身放在界面里一个 1×1 的角落，不拦截任何点击。
final class BroadcastPickerTrigger: ObservableObject {
    private weak var picker: RPSystemBroadcastPickerView?

    func attach(_ picker: RPSystemBroadcastPickerView) {
        self.picker = picker
    }

    /// 点内部按钮，弹出系统录屏列表。返回是否按到了按钮。
    @discardableResult
    func present() -> Bool {
        guard let picker else { return false }
        picker.setNeedsLayout()
        picker.layoutIfNeeded()
        guard let button = findButton(in: picker) else { return false }
        button.sendActions(for: .touchUpInside)
        return true
    }

    private func findButton(in view: UIView) -> UIButton? {
        if let button = view as? UIButton { return button }
        for sub in view.subviews {
            if let found = findButton(in: sub) { return found }
        }
        return nil
    }
}

/// 藏起来的系统录屏选择器：只负责提供内部按钮给触发器按，自己不占地方、不接点击。
struct HiddenBroadcastPicker: UIViewRepresentable {
    let trigger: BroadcastPickerTrigger

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView()
        picker.preferredExtension = BroadcastShared.broadcastExtensionBundleID
        picker.showsMicrophoneButton = false
        trigger.attach(picker)
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
