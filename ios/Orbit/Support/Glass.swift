import SwiftUI

/// Orbit 的原创背景：深色渐变加几团柔和的光斑，让上面的毛玻璃层有东西可透。
struct OrbitBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: scheme == .dark
                    ? [Color(red: 0.05, green: 0.06, blue: 0.16), Color(red: 0.11, green: 0.07, blue: 0.23)]
                    : [Color(red: 0.90, green: 0.92, blue: 1.00), Color(red: 0.97, green: 0.93, blue: 1.00)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            Circle()
                .fill(Theme.accent.opacity(scheme == .dark ? 0.45 : 0.30))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(x: -120, y: -260)
            Circle()
                .fill(Color(red: 0.75, green: 0.45, blue: 1.00).opacity(0.30))
                .frame(width: 280, height: 280)
                .blur(radius: 100)
                .offset(x: 140, y: 120)
            Circle()
                .fill(Color(red: 0.30, green: 0.80, blue: 0.95).opacity(0.18))
                .frame(width: 240, height: 240)
                .blur(radius: 90)
                .offset(x: -60, y: 380)
        }
        .ignoresSafeArea()
    }
}

/// 列表行用的半透明背景。
struct GlassRowBackground: View {
    var body: some View {
        Rectangle().fill(.ultraThinMaterial)
    }
}

extension View {
    /// 毛玻璃卡片：iOS 26 上用系统的 Liquid Glass，更早的系统用 ultraThinMaterial。
    @ViewBuilder
    func glassCard<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        let style = Prefs.string(Prefs.glass, "liquid")
        if style == "solid" {
            self.background {
                ZStack {
                    shape.fill(Color(.secondarySystemBackground))
                    if let tint { shape.fill(tint.opacity(0.18)) }
                }
            }
        } else if style == "frosted" {
            self.legacyGlass(shape, tint: tint)
        } else {
            self.liquidGlass(shape, tint: tint)
        }
    }

    @ViewBuilder
    private func liquidGlass<S: Shape>(_ shape: S, tint: Color?) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint.opacity(0.35)), in: shape)
            } else {
                self.glassEffect(.regular, in: shape)
            }
        } else {
            self.legacyGlass(shape, tint: tint)
        }
        #else
        self.legacyGlass(shape, tint: tint)
        #endif
    }

    func legacyGlass<S: Shape>(_ shape: S, tint: Color?) -> some View {
        self.background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                if let tint { shape.fill(tint.opacity(0.22)) }
            }
            .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 0.7))
        }
    }

    /// 让 List / Form / ScrollView 透出 Orbit 背景。
    func orbitScreen() -> some View {
        self.scrollContentBackground(.hidden)
            .background(OrbitBackground())
    }
}
