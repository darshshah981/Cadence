import SwiftUI

/// The same line as the app icon, drawn without the icon's square matte.
private struct CadenceSignature: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        var line = Path()
        line.move(to: point(0.06, 0.52))
        line.addCurve(to: point(0.36, 0.12), control1: point(0.27, 0.6), control2: point(0.18, 0.12))
        line.addCurve(to: point(0.65, 0.87), control1: point(0.51, 0.12), control2: point(0.47, 0.87))
        line.addCurve(to: point(0.87, 0.47), control1: point(0.8, 0.87), control2: point(0.76, 0.47))
        return line
    }
}

struct CadenceWordmark: View {
    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .trailing) {
                CadenceSignature()
                    .stroke(style: StrokeStyle(lineWidth: 2.9, lineCap: .round))
                    .frame(width: 31, height: 21)
                Circle().frame(width: 5, height: 5).offset(y: -0.5)
            }
            .foregroundStyle(FlowTheme.coral)
            .accessibilityHidden(true)
            Text("Cadence")
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .tracking(-0.4)
                .foregroundStyle(FlowTheme.brandText)
        }
        .fixedSize()
    }
}

/// Static linework for the welcome page and shortcut guide. No timer or
/// microphone subscription. Live levels are reserved for the recording HUD.
struct CadenceRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        var result = Path()
        for layer in 0...16 {
            let t = CGFloat(layer) / 16
            result.move(to: p(0, 0.61 - 0.15 * t))
            result.addCurve(to: p(0.39 + t * 0.12, 0.10 + t * 0.37),
                            control1: p(0.24, 0.60 + t * 0.30),
                            control2: p(0.24 + 0.12 * t, 0.10 + t * 0.37))
            result.addCurve(to: p(0.68 + 0.11 * t, 0.90 - 0.48 * t),
                            control1: p(0.55 + 0.07 * t, 0.10 + t * 0.37),
                            control2: p(0.53 + 0.13 * t, 0.90 - 0.48 * t))
            result.addCurve(to: p(1, 0.19 + t * 0.58),
                            control1: p(0.84 + 0.12 * t, 0.90 - 0.48 * t),
                            control2: p(0.84, 0.19 + t * 0.58))
        }
        return result
    }
}

struct CadencePageTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 28, weight: .semibold))
            .tracking(-0.6)
            .foregroundStyle(FlowTheme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct CadenceKeycap: View {
    let shortcut: OnboardingShortcut

    var body: some View {
        Text(shortcut.keys)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(FlowTheme.textPrimary)
            .padding(.horizontal, 9)
            .frame(minWidth: 32, minHeight: 25)
            .cadenceSurface(radius: 6, border: FlowTheme.accentBorder)
            .fixedSize()
            .accessibilityLabel(shortcut.spokenKeys)
    }
}

private struct CadenceSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.cadenceAccessibility) private var accessibility
    let radius: CGFloat
    let fill: Color
    let border: Color

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let strong = contrast == .increased || accessibility.increasedContrast
        content
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(strong ? FlowTheme.textTertiary : border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func cadenceSurface(radius: CGFloat = CadenceDesignMetrics.radiusM,
                        fill: Color = FlowTheme.elevated,
                        border: Color = FlowTheme.border) -> some View {
        modifier(CadenceSurface(radius: radius, fill: fill, border: border))
    }
}

/// Sidebar selection and hover treatment. Place this inside the Button label
/// so the entire highlighted row, including the trailing space, is clickable.
struct CadenceNavigationLabel: View {
    let title: String
    let icon: CadenceFeatureIcon
    let selected: Bool
    var count: Int?
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.cadenceAccessibility) private var accessibility

    var body: some View {
        let strong = contrast == .increased || accessibility.increasedContrast
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 10) {
            CadenceFeatureIconView(icon: icon, size: 19)
                .foregroundStyle(selected ? FlowTheme.brand : FlowTheme.textSecondary)
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? FlowTheme.brand : FlowTheme.textPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let count {
                Text(count, format: .number)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(FlowTheme.textSecondary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .background(selected ? FlowTheme.brandWash : (hovered ? FlowTheme.textPrimary.opacity(0.055) : .clear), in: shape)
        .overlay {
            if selected && (strong || accessibility.differentiateWithoutColor) { shape.strokeBorder(FlowTheme.brand, lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}
