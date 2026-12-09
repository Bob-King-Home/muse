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
///
/// 首页重设计（v2.2）：按悬浮页的监视器风格统一——近黑底、卡片、克制的绿，
/// 不留半屏空黑。上面是示波器意象的头图卡片，中间“悬浮示波器”入口是一张
/// 正经卡片（小图标 + 标题 + 说明 + 箭头），下面三个小卡片点出三种示波器，
/// 用法和隐私收成小字脚注。行为和文案一个字没变，只换样式和排布。
struct HomeView: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    heroCard
                    entryCard
                    scopeCards
                    footnote
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .background(MonitorTheme.background)
            .preferredColorScheme(.dark)
            .navigationTitle("直播示波器")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: 头图：示波器意象——绿波形 + 矢量圈，纯视觉，不加新文案

    private var heroCard: some View {
        ZStack {
            // 淡淡的横网格线，像监视器的刻度
            VStack(spacing: 0) {
                Spacer()
                Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1)
                Spacer()
                Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1)
                Spacer()
            }
            // 第二条淡波形，错开半个周期，有点层次
            HomeHeroWaveform(phase: .pi)
                .stroke(MonitorTheme.accentSoft.opacity(0.35), lineWidth: 1.5)
            // 主波形
            HomeHeroWaveform(phase: 0)
                .stroke(MonitorTheme.accentSoft, lineWidth: 2)
            // 右上角的矢量圈
            Circle()
                .stroke(Color.white.opacity(0.25), lineWidth: 1)
                .frame(width: 84, height: 84)
                .offset(x: 110, y: -28)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 200)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(MonitorTheme.border, lineWidth: 1)
        )
    }

    // MARK: 入口卡片：小图标 + 标题 + 说明 + 箭头

    private var entryCard: some View {
        NavigationLink {
            FloatingScopesView()
        } label: {
            HStack(spacing: 12) {
                // 小图标：深绿底 + 白波形
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(MonitorTheme.accentDeep)
                        .frame(width: 44, height: 44)
                    HomeHeroWaveform(phase: 0)
                        .stroke(Color.white, lineWidth: 1.5)
                        .frame(width: 28, height: 20)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("悬浮示波器")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(MonitorTheme.textPrimary)
                    Text("开着抖音也能看：抓屏算示波器，小窗浮在任何 App 上面。")
                        .font(.system(size: 13))
                        .foregroundColor(MonitorTheme.textSecondary)
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(MonitorTheme.textSecondary)
            }
            .padding(14)
            .background(MonitorTheme.panel)
            .cornerRadius(16)
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(MonitorTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: 三种显示：三个小卡片（名字和悬浮页的选择器是同一套词）

    private var scopeCards: some View {
        HStack(spacing: 12) {
            scopeMiniCard(label: "读数") {
                HomeGaugeGlyph()
                    .stroke(MonitorTheme.accentSoft, lineWidth: 1.5)
            }
            scopeMiniCard(label: "矢量示波器") {
                ZStack {
                    Circle()
                        .stroke(MonitorTheme.accentSoft, lineWidth: 1.5)
                    Circle()
                        .fill(MonitorTheme.accentSoft)
                        .frame(width: 4, height: 4)
                }
            }
            scopeMiniCard(label: "直方图") {
                HomeHistogramGlyph()
                    .fill(MonitorTheme.accentSoft)
            }
        }
    }

    private func scopeMiniCard<Content: View>(label: String, @ViewBuilder glyph: () -> Content) -> some View {
        VStack(spacing: 8) {
            glyph()
                .frame(width: 28, height: 24)
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(MonitorTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(MonitorTheme.panel)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(MonitorTheme.border, lineWidth: 1)
        )
    }

    // MARK: 脚注：用法和隐私，小字，不做卡片

    private var footnote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("用法：点进去，点大绿按钮开始抓屏，选“直播示波器”，小窗自己浮起来；再切到抖音看直播。")
            Text("抓屏走系统录屏，只算示波器，不经过任何服务器。")
        }
        .font(.system(size: 12))
        .foregroundColor(MonitorTheme.textSecondary)
    }
}

// MARK: - 首页的小图形（都是示波器意象，和悬浮页同色）

/// 一条正弦示意线（头图和入口小图标共用）。
struct HomeHeroWaveform: Shape {
    var phase: Double = 0

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midY = rect.height * 0.5
        let amplitude = rect.height * 0.28
        for x in stride(from: CGFloat(0), through: rect.width, by: 2) {
            let y = midY + sin(x / rect.width * .pi * 3 + phase) * amplitude
            if x == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}

/// 读数小图标：仪表盘弧线 + 指针。
struct HomeGaugeGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.height * 0.85)
        let radius = min(rect.width, rect.height) / 2
        path.addArc(center: center, radius: radius, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
        // 指针：指向右上
        let tip = CGPoint(x: center.x + radius * 0.6, y: center.y - radius * 0.6)
        path.move(to: center)
        path.addLine(to: tip)
        return path
    }
}

/// 直方图小图标：五根高低不一的竖条。
struct HomeHistogramGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let heights: [CGFloat] = [0.35, 0.7, 1.0, 0.6, 0.45]
        let barW = rect.width / CGFloat(heights.count * 2 - 1)
        for (i, h) in heights.enumerated() {
            let x = CGFloat(i * 2) * barW
            let barH = rect.height * h
            path.addRect(CGRect(x: x, y: rect.height - barH, width: barW, height: barH))
        }
        return path
    }
}
