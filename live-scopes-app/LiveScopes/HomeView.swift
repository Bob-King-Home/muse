import SwiftUI

/// 深色专业监看配色（全 App 共用）：近黑底 + 细分割线 + 一个克制的绿点缀。
/// 只改样式时用这组颜色，别在各处另起颜色。
enum MonitorTheme {
    /// 近黑底（不是纯黑，暗环境看不刺眼）
    static let background = Color(red: 0.04, green: 0.04, blue: 0.05)
    /// 深底面板（输入框、次按钮）
    static let panel = Color.white.opacity(0.06)
    /// 细分割线
    static let hairline = Color.white.opacity(0.10)
    /// 细边框
    static let border = Color.white.opacity(0.14)
    /// 主文字
    static let textPrimary = Color.white
    /// 次文字
    static let textSecondary = Color.white.opacity(0.45)
    /// 唯一的点缀色：克制的绿，和新 logo 的绿波形同系
    static let accent = Color(red: 0.16, green: 0.60, blue: 0.36)
    /// 主按钮填充：比 accent 再深两档的监视器绿，大面积铺也不刺眼
    static let accentDeep = Color(red: 0.09, green: 0.36, blue: 0.21)
    /// 小圆点/微光点缀：偏暗的绿，和 logo 的绿波形同系
    static let accentSoft = Color(red: 0.30, green: 0.72, blue: 0.46)
    /// 兜底通道提示：暗琥珀
    static let amber = Color(red: 0.85, green: 0.62, blue: 0.25)

    /// 小字号分组标题
    static func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(textSecondary)
    }
}

// MARK: - 首页：只做一件事，抓手机屏幕看示波器

/// v1.9 重构：首页不再放粘贴链接、播放器、历史记录。
/// 这个 App 只做获取手机屏幕的展示：开着抖音/快手直播，示波器小窗浮在上面。
struct HomeView: View {
    var body: some View {
        NavigationStack {
            List {
                Section(header: MonitorTheme.sectionHeader("悬浮示波器")) {
                    NavigationLink {
                        FloatingScopesView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("悬浮示波器")
                                .font(.system(size: 15))
                                .foregroundColor(MonitorTheme.textPrimary)
                            Text("开着抖音也能看：抓屏算示波器，小窗浮在任何 App 上面。")
                                .font(.system(size: 12))
                                .foregroundColor(MonitorTheme.textSecondary)
                        }
                    }
                }
                .listRowBackground(MonitorTheme.background)

                Section {
                    Text("用法：点进去，点大绿按钮开始抓屏，选“直播示波器”，小窗自己浮起来；再切到抖音看直播。")
                        .font(.subheadline)
                        .foregroundColor(MonitorTheme.textSecondary)
                    Text("抓屏走系统录屏，只算示波器，不经过任何服务器。")
                        .font(.subheadline)
                        .foregroundColor(MonitorTheme.textSecondary)
                }
                .listRowBackground(MonitorTheme.background)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(MonitorTheme.background)
            .listRowSeparatorTint(MonitorTheme.hairline)
            .preferredColorScheme(.dark)
            .navigationTitle("直播示波器")
            .navigationBarTitleDisplayMode(.large)
        }
    }
}
