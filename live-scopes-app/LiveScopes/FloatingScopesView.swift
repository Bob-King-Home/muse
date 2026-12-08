import SwiftUI

/// 悬浮示波器：开着抖音/快手也能看示波器。
/// 抓屏那条路拿掉了——系统录屏扩展在容器里装不上，那个按钮点了永远没反应；
/// 浮窗现在走播放器里的画中画，不用抓屏，一样能浮在任何 App 上面。
struct FloatingScopesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section(header: MonitorTheme.sectionHeader("浮窗这样开")) {
                step("1", "首页粘贴直播间链接，点「解析并播放」")
                step("2", "播放器里点「画中画浮窗」或「浮窗（新试验）」")
                step("3", "切到抖音/快手，小窗跟着走；点小窗上的 × 收起")
            }
            .listRowBackground(MonitorTheme.background)

            Section {
                Text("抓屏按钮已经拿掉了：在容器里装不上，点了也没反应。上面两条路不用抓屏。")
                    .font(.footnote)
                    .foregroundColor(MonitorTheme.textSecondary)
            }
            .listRowBackground(MonitorTheme.background)

            Section {
                Button("去播放器") { dismiss() }
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(MonitorTheme.accent)
            }
            .listRowBackground(MonitorTheme.background)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(MonitorTheme.background)
        .listRowSeparatorTint(MonitorTheme.hairline)
        .preferredColorScheme(.dark)
        .navigationTitle("悬浮示波器")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(MonitorTheme.accent)
            Text(text)
                .font(.system(size: 15))
                .foregroundColor(MonitorTheme.textPrimary)
        }
        .padding(.vertical, 4)
    }
}
