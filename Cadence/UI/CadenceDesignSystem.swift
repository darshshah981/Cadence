import AppKit
import SwiftUI

/// Keep focus and activation independent from focus-ring visibility. A click
/// can still focus a control. Tab or an arrow restores the keyboard cue before
/// the event reaches that control. This monitor only sees Cadence's own events.
@MainActor
final class CadenceFocusAppearance: ObservableObject {
    static let shared = CadenceFocusAppearance()
    @Published private(set) var showsKeyboardFocus = false
    private var monitor: Any?

    func startIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.receive(event.type, keyCode: event.type == .keyDown ? event.keyCode : nil)
            }
            return event
        }
    }

    func receive(_ type: NSEvent.EventType, keyCode: UInt16? = nil) {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if showsKeyboardFocus { showsKeyboardFocus = false }
        case .keyDown:
            // Tab (including Shift-Tab), arrows, Home, End, Page Up and Page Down.
            guard let keyCode, [48, 115, 116, 119, 121, 123, 124, 125, 126].contains(keyCode) else { return }
            if !showsKeyboardFocus { showsKeyboardFocus = true }
        default:
            break
        }
    }
}

private struct CadenceFocusAppearanceModifier: ViewModifier {
    @ObservedObject private var focus = CadenceFocusAppearance.shared

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled(!focus.showsKeyboardFocus)
            .onAppear { focus.startIfNeeded() }
    }
}

extension View {
    func cadenceFocusAppearance() -> some View { modifier(CadenceFocusAppearanceModifier()) }
}


/// The Compose card has a fixed action strip and a scrolling reading area.
/// A local preference can enlarge the draft even on macOS versions that
/// leave the SwiftUI text category unchanged. Never undo a larger request.
enum ComposeReadingSize: String, CaseIterable, Sendable {
    case standard, larger, largest

    var title: String {
        switch self {
        case .standard: "Standard"
        case .larger: "Larger"
        case .largest: "Largest"
        }
    }

    static func stored(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .standard
    }

    func save(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.preferenceKey)
    }

    private static let preferenceKey = "Cadence.composeReadingSize"

    func points(for category: DynamicTypeSize, minimum: CGFloat = 12) -> CGFloat {
        let preference: CGFloat = switch self {
        case .standard: 12
        case .larger: 15
        case .largest: 18
        }
        let requested: CGFloat = switch category {
        case .xLarge: 13
        case .xxLarge: 14
        case .xxxLarge: 16
        case .accessibility1: 18
        case .accessibility2: 20
        case .accessibility3: 23
        case .accessibility4: 26
        case .accessibility5: 30
        default: 12
        }
        return max(minimum, preference, requested)
    }
}

enum FlowTheme {
    // The canvas is warm, the reading surface neutral. Keep the signal color
    // separate from live audio, safety messages and the always-dark notch.
    static let background = Color(dynamicLight: 0xFBF9F6, dark: 0x1D1C1E)
    static let elevated = Color(dynamicLight: 0xFFFFFF, dark: 0x28272A)
    static let subtle = Color(dynamicLight: 0xF3F0EB, dark: 0x171719)
    static let border = Color(dynamicLight: 0xE6E1DC, dark: 0x3E3C3F)
    static let borderStrong = Color(dynamicLight: 0xBCB4AB, dark: 0x666168)
    static let textPrimary = Color(dynamicLight: 0x262320, dark: 0xF6F3EF)
    static let brandText = Color(dynamicLight: 0x27211F, dark: 0xFFFAF6)
    static let textSecondary = Color(dynamicLight: 0x57514C, dark: 0xC5BFBC)
    static let textTertiary = Color(dynamicLight: 0x655F59, dark: 0xB3AEAB)
    static let placeholder = textTertiary
    static let accent = Color(dynamicLight: 0x282524, dark: 0xF7F3F0)
    static let accentSubtle = Color(dynamicLight: 0xF4F1ED, dark: 0x343336)
    static let accentBorder = Color(dynamicLight: 0xD9D3CD, dark: 0x545155)
    static let brand = Color(dynamicLight: 0xAD3C25, dark: 0xFFA487)
    static let brandPressed = Color(dynamicLight: 0x8E2D19, dark: 0xFFBFA9)
    static let brandWash = Color(dynamicLight: 0xFCEAE2, dark: 0x432D28)
    static let coral = Color(dynamicLight: 0xE55E40, dark: 0xFF967B)
    static let success = Color(dynamicLight: 0x336346, dark: 0x9CD5B9)
    static let successSubtle = Color(dynamicLight: 0xE2EEE6, dark: 0x25372F)
    static let teal = success
    static let tealSubtle = successSubtle
    static let error = Color(dynamicLight: 0xA02E36, dark: 0xFF9FA3)
    static let errorSubtle = Color(dynamicLight: 0xF9E7E7, dark: 0x412629)
}

enum CadenceIconography {
    static let dictation = "mic.fill"
}

enum CadenceFeatureIcon: Equatable {
    case system(String)
    case compose
}

struct CadenceFeatureIconView: View {
    let icon: CadenceFeatureIcon
    var size: CGFloat = 20

    var body: some View {
        Group {
            switch icon {
            case let .system(name):
                Image(systemName: name)
                    .font(.system(size: size * 0.72, weight: .medium))
            case .compose:
                CadenceComposeIcon(size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Cadence's Compose mark: spoken words resolving into structured text.
///
/// This intentionally remains a lightweight SwiftUI mark rather than a
/// bundled bitmap so it inherits tint, contrast, and display scale everywhere.
struct CadenceComposeIcon: View {
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: size * 0.08) {
            Image(systemName: "quote.opening")
                .font(.system(size: size * 0.34, weight: .semibold))
                .frame(width: size * 0.34)

            VStack(alignment: .leading, spacing: size * 0.10) {
                composeLine(width: size * 0.46)
                composeLine(width: size * 0.37)
                composeLine(width: size * 0.28)
            }
            .frame(width: size * 0.46, alignment: .leading)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func composeLine(width: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(.foreground)
            .frame(width: width, height: max(1.5, size * 0.075))
    }
}

struct DictationDeliveryLabel: View {
    let notice: DictationDeliveryNotice

    private var symbol: String {
        switch notice {
        case .clipboardOnly: "doc.on.clipboard"
        case .cursorAdvanced: "text.cursor"
        case .eventsPosted: "keyboard"
        default: "exclamationmark.triangle"
        }
    }

    var body: some View {
        Label(notice.title, systemImage: symbol)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(notice.title))
            .accessibilityIdentifier("delivery-evidence-" + notice.rawValue)
            .font(.caption.weight(.medium))
            .foregroundStyle(FlowTheme.textSecondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct CadenceComposeLabel: View {
    var body: some View {
        HStack(spacing: 4) {
            CadenceComposeIcon(size: 10)
            Text("Compose")
                .font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(FlowTheme.textSecondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Compose")
    }
}

struct HUDChromeStyle: Equatable, Sendable {
    let surfaceHex: UInt32
    let surfaceOpacity: Double
    let borderHex: UInt32
    let borderOpacity: Double

    static func resolve(
        isDark: Bool,
        reduceTransparency: Bool,
        increasedContrast: Bool
    ) -> HUDChromeStyle {
        if isDark {
            return HUDChromeStyle(
                surfaceHex: increasedContrast ? 0x151619 : 0x202124,
                surfaceOpacity: reduceTransparency ? 1 : (increasedContrast ? 0.96 : 0.88),
                borderHex: 0xFFFFFF,
                borderOpacity: increasedContrast ? 0.24 : 0.14
            )
        }

        return HUDChromeStyle(
            surfaceHex: increasedContrast ? 0xFFFFFF : 0xF8F7F3,
            surfaceOpacity: reduceTransparency ? 1 : (increasedContrast ? 0.96 : 0.78),
            borderHex: 0x000000,
            borderOpacity: increasedContrast ? 0.20 : 0.10
        )
    }
}

enum FlowMotion {
    static let control = Animation.spring(response: 0.26, dampingFraction: 0.86, blendDuration: 0.04)
    static let page = Animation.spring(response: 0.34, dampingFraction: 0.9, blendDuration: 0.04)
    static let section = Animation.spring(response: 0.3, dampingFraction: 0.88, blendDuration: 0.04)
    static let quick = Animation.easeOut(duration: 0.16)

    static func enabled(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

extension Color {
    init(dynamicLight lightHex: UInt32, dark darkHex: UInt32) {
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor(hex: isDark ? darkHex : lightHex)
            }
        )
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let red = CGFloat((hex >> 16) & 0xFF) / 255
        let green = CGFloat((hex >> 8) & 0xFF) / 255
        let blue = CGFloat(hex & 0xFF) / 255
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }
}

struct FlowSectionCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cadenceSurface()
    }
}

enum CadenceDesignMetrics {
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 24
    static let radiusS: CGFloat = 8
    static let radiusM: CGFloat = 12
    static let rowMinimumHeight: CGFloat = 32
    static let disclosureHitTarget: CGFloat = 24
    static let disclosureChevronFrame: CGFloat = 24
    static let compactActionBreakpoint: CGFloat = 560
}

struct CadenceAccessibilityPreferences: Equatable, Sendable {
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let differentiateWithoutColor: Bool
    let increasedContrast: Bool

    func resolving(debugOverride: Self?) -> Self {
        debugOverride ?? self
    }

    static let standard = Self(
        reduceMotion: false,
        reduceTransparency: false,
        differentiateWithoutColor: false,
        increasedContrast: false
    )
}

private struct CadenceAccessibilityPreferencesKey: EnvironmentKey {
    static let defaultValue = CadenceAccessibilityPreferences.standard
}

#if DEBUG
private struct CadenceAccessibilityOverrideKey: EnvironmentKey {
    static let defaultValue: CadenceAccessibilityPreferences? = nil
}
#endif

extension EnvironmentValues {
    var cadenceAccessibility: CadenceAccessibilityPreferences {
        get { self[CadenceAccessibilityPreferencesKey.self] }
        set { self[CadenceAccessibilityPreferencesKey.self] = newValue }
    }

    #if DEBUG
    fileprivate var cadenceAccessibilityOverride: CadenceAccessibilityPreferences? {
        get { self[CadenceAccessibilityOverrideKey.self] }
        set { self[CadenceAccessibilityOverrideKey.self] = newValue }
    }
    #endif
}

private struct CadenceAccessibilityPreferenceModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast
    #if DEBUG
    @Environment(\.cadenceAccessibilityOverride) private var debugOverride
    #endif

    func body(content: Content) -> some View {
        let system = CadenceAccessibilityPreferences(
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            differentiateWithoutColor: differentiateWithoutColor,
            increasedContrast: contrast == .increased
        )
        #if DEBUG
        content.environment(\.cadenceAccessibility, system.resolving(debugOverride: debugOverride))
        #else
        content.environment(\.cadenceAccessibility, system)
        #endif
    }
}

extension View {
    func cadenceAccessibilityPreferences() -> some View {
        modifier(CadenceAccessibilityPreferenceModifier())
    }

    #if DEBUG
    func cadenceAccessibilityFixture(_ preferences: CadenceAccessibilityPreferences?) -> some View {
        environment(\.cadenceAccessibilityOverride, preferences)
    }
    #endif
}

enum CadenceControlInteraction: Equatable, Sendable {
    case discreteMenu
    case segmentedSelector
    case continuousSlider
}

struct CadenceControlSemantic: Equatable, Sendable {
    let interaction: CadenceControlInteraction
    let isAccessibilityAdjustable: Bool
}

enum CadenceControlSemantics {
    static let quality = CadenceControlSemantic(interaction: .segmentedSelector, isAccessibilityAdjustable: false)
    static let meetingCaptureSource = CadenceControlSemantic(interaction: .segmentedSelector, isAccessibilityAdjustable: false)
    static let searchDepth = CadenceControlSemantic(interaction: .segmentedSelector, isAccessibilityAdjustable: false)
    static let fillerWords = CadenceControlSemantic(interaction: .segmentedSelector, isAccessibilityAdjustable: false)
    static let recognitionModel = CadenceControlSemantic(interaction: .discreteMenu, isAccessibilityAdjustable: false)
    static let slackBehavior = CadenceControlSemantic(interaction: .discreteMenu, isAccessibilityAdjustable: false)
    static let waveformSensitivity = CadenceControlSemantic(interaction: .continuousSlider, isAccessibilityAdjustable: true)
}

/// Arrow navigation is for reversible preferences. Keep actions such as a
/// model download behind their explicit menu choice.
struct CadenceChoiceNavigation<Choice: Hashable>: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Binding var selection: Choice
    let choices: [Choice]

    func body(content: Content) -> some View {
        content
            .focusable(enabled)
            .accessibilityHint("Use the up and down arrows to change selection")
            .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                guard enabled, key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]),
                      let index = choices.firstIndex(of: selection) else { return .ignored }
                let next = index + (key.key == .upArrow ? -1 : 1)
                if choices.indices.contains(next) { selection = choices[next] }
                return .handled
            }
    }
}

/// Open the native menu belonging to the key window. No system-wide AX
/// lookup, synthetic click, or access to a different window is needed.
struct CadenceMenuActivation: ViewModifier {
    let identifier: String

    func body(content: Content) -> some View {
        content
            .accessibilityIdentifier(identifier)
            .modifier(CadenceButtonActivation {
                guard let window = NSApp.keyWindow else { return }
                // SwiftUI exposes some menu buttons through the optional
                // accessibility methods without adopting the full protocol.
                for item in [NSApp.accessibilityFocusedUIElement, window.accessibilityFocusedUIElement] {
                    guard let view = item as? NSObject else { continue }
                    let target: AnyObject = view
                    guard target.accessibilityIdentifier?() == identifier,
                          let role = target.accessibilityRole?(), role == .menuButton || role == .popUpButton,
                          target.isAccessibilityEnabled?() == true else { continue }
                    if target.accessibilityPerformPress?() == true { return }
                }
            })
    }
}

struct CadenceDiscretePicker<SelectionValue: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: SelectionValue
    @ViewBuilder let content: Content

    var body: some View {
        Picker(title, selection: $selection) { content }
            .pickerStyle(.menu)
            .controlSize(.small)
    }
}

/// Preserve the native checkbox or switch, its mixed state and its AX value.
/// Keyboard navigation can be off while a user still needs to review a draft.
struct CadenceKeyboardToggleStyle<Base: ToggleStyle>: ToggleStyle {
    let base: Base

    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(base)
            .modifier(CadenceButtonActivation { configuration.isOn.toggle() })
    }
}

extension ToggleStyle where Self == CadenceKeyboardToggleStyle<CheckboxToggleStyle> {
    static var cadenceCheckbox: Self { .init(base: .checkbox) }
}

extension ToggleStyle where Self == CadenceKeyboardToggleStyle<SwitchToggleStyle> {
    static var cadenceSwitch: Self { .init(base: .switch) }
}

struct CadenceToggle: View {
    let title: String
    @Binding var isOn: Bool
    var accessibilityIdentifier: String? = nil

    var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(.cadenceSwitch)
            .controlSize(.small)
            .modifier(OptionalAccessibilityIdentifier(identifier: accessibilityIdentifier))
    }
}

struct CadenceSettingsPrimaryButtonStyle: ButtonStyle {
    let isHovered: Bool
    let isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(FlowTheme.background)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(
                (configuration.isPressed || isHovered) ? FlowTheme.brandPressed : FlowTheme.brand,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        isFocused ? FlowTheme.teal : FlowTheme.accentBorder.opacity(configuration.isPressed ? 0.8 : 0.35),
                        lineWidth: isFocused ? 2 : 1
                    )
            )
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(FlowMotion.enabled(FlowMotion.quick, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct CadenceSettingsPrimaryButton: View {
    let title: String
    var isEnabled = true
    let accessibilityIdentifier: String
    let action: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @ObservedObject private var focus = CadenceFocusAppearance.shared

    var body: some View {
        Button(title, action: action)
            .buttonStyle(CadenceSettingsPrimaryButtonStyle(isHovered: isHovered, isFocused: isFocused && focus.showsKeyboardFocus))
            .modifier(CadenceButtonActivation(activate: action))
            .disabled(!isEnabled)
            .focused($isFocused)
            .onHover { isHovered = $0 }
            .accessibilityIdentifier(accessibilityIdentifier)
    }
}

struct CadenceDropdownRow<SelectionValue: Hashable, Content: View>: View {
    let title: String
    let detail: String?
    @Binding var selection: SelectionValue
    let accessibilityIdentifier: String
    let keyboardChoices: [SelectionValue]
    @ViewBuilder let content: Content

    init(
        title: String,
        detail: String? = nil,
        selection: Binding<SelectionValue>,
        accessibilityIdentifier: String,
        keyboardChoices: [SelectionValue],
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.detail = detail
        _selection = selection
        self.keyboardChoices = keyboardChoices
        self.accessibilityIdentifier = accessibilityIdentifier
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top, spacing: CadenceDesignMetrics.spacingM) {
            VStack(alignment: .leading, spacing: CadenceDesignMetrics.spacingXS) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(FlowTheme.textSecondary)
                }
            }
            Spacer(minLength: CadenceDesignMetrics.spacingM)
            let picker = Picker(title, selection: $selection) { content }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .accessibilityLabel(title)
                .accessibilityIdentifier(accessibilityIdentifier)
            picker.modifier(CadenceChoiceNavigation(selection: $selection, choices: keyboardChoices))
        }
        .frame(minHeight: CadenceDesignMetrics.rowMinimumHeight)
    }
}

struct CadenceFieldRow: View {
    let title: String
    let detail: String?
    let placeholder: String
    @Binding var text: String
    let accessibilityIdentifier: String

    init(
        title: String,
        detail: String? = nil,
        placeholder: String,
        text: Binding<String>,
        accessibilityIdentifier: String
    ) {
        self.title = title
        self.detail = detail
        self.placeholder = placeholder
        _text = text
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    var body: some View {
        CadenceLabeledControl(title: title, detail: detail) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .cadenceSettingsFieldChrome()
                .accessibilityLabel(title)
                .accessibilityIdentifier(accessibilityIdentifier)
        }
    }
}

struct CadenceSecureFieldRow: View {
    let title: String
    let detail: String?
    let placeholder: String
    @Binding var text: String
    let accessibilityIdentifier: String

    init(
        title: String,
        detail: String? = nil,
        placeholder: String,
        text: Binding<String>,
        accessibilityIdentifier: String
    ) {
        self.title = title
        self.detail = detail
        self.placeholder = placeholder
        _text = text
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    var body: some View {
        CadenceLabeledControl(title: title, detail: detail) {
            SecureField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .cadenceSettingsFieldChrome()
                .accessibilityLabel(title)
                .accessibilityIdentifier(accessibilityIdentifier)
        }
    }
}

struct CadenceTextEditorRow: View {
    let title: String
    let detail: String?
    @Binding var text: String
    let accessibilityIdentifier: String
    var minimumHeight: CGFloat = 88

    var body: some View {
        CadenceLabeledControl(title: title, detail: detail) {
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .frame(minHeight: minimumHeight)
                .padding(CadenceDesignMetrics.spacingS)
                .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: CadenceDesignMetrics.radiusS))
                .overlay {
                    RoundedRectangle(cornerRadius: CadenceDesignMetrics.radiusS)
                        .stroke(FlowTheme.borderStrong.opacity(0.72), lineWidth: 1)
                }
                .accessibilityLabel(title)
                .accessibilityIdentifier(accessibilityIdentifier)
        }
    }
}

struct CadenceStatusRow: View {
    let symbol: String
    let title: String
    let detail: String
    var accessibilityIdentifier: String?

    var body: some View {
        HStack(alignment: .top, spacing: CadenceDesignMetrics.spacingM) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(FlowTheme.accent)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: CadenceDesignMetrics.spacingXS) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(FlowTheme.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .modifier(OptionalAccessibilityIdentifier(identifier: accessibilityIdentifier))
    }
}

struct CadenceLoadingRow: View {
    let title: String
    let detail: String
    var accessibilityIdentifier: String?

    var body: some View {
        HStack(spacing: CadenceDesignMetrics.spacingM) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: CadenceDesignMetrics.spacingXS) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(FlowTheme.textSecondary)
            }
        }
        .frame(minHeight: CadenceDesignMetrics.rowMinimumHeight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("Loading. \(detail)")
        .modifier(OptionalAccessibilityIdentifier(identifier: accessibilityIdentifier))
    }
}

private struct CadenceLabeledControl<Control: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: CadenceDesignMetrics.spacingS) {
            VStack(alignment: .leading, spacing: CadenceDesignMetrics.spacingXS) {
                Text(title).font(.subheadline.weight(.medium))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(FlowTheme.textSecondary)
                }
            }
            control
        }
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let identifier: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

struct CadenceSensitivitySlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let minimumLabel: String
    let maximumLabel: String
    let accessibilityIdentifier: String
    let showsTitle: Bool

    init(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        minimumLabel: String,
        maximumLabel: String,
        accessibilityIdentifier: String = "cadence-sensitivity-slider",
        showsTitle: Bool = true
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.minimumLabel = minimumLabel
        self.maximumLabel = maximumLabel
        self.accessibilityIdentifier = accessibilityIdentifier
        self.showsTitle = showsTitle
    }

    var body: some View {
        Slider(value: $value, in: range, step: step) {
            if showsTitle {
                Text(title)
            }
        } minimumValueLabel: {
            Text(minimumLabel)
        } maximumValueLabel: {
            Text(maximumLabel)
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityIdentifier)
        .controlSize(.small)
    }
}

private struct CadenceSettingsFieldChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 12))
            .foregroundStyle(FlowTheme.textPrimary)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(
                FlowTheme.elevated,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(FlowTheme.borderStrong.opacity(0.72), lineWidth: 1)
            )
    }
}

extension View {
    func cadenceSettingsFieldChrome() -> some View {
        modifier(CadenceSettingsFieldChrome())
    }
}

struct CadenceDisclosureGroupStyle: DisclosureGroupStyle {
    @Environment(\.cadenceAccessibility) private var accessibility
    let accessibilityIdentifier: String

    init(accessibilityIdentifier: String = "cadence-disclosure") {
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: CadenceDesignMetrics.spacingS) {
            Button {
                withAnimation(FlowMotion.enabled(
                    FlowMotion.control,
                    reduceMotion: accessibility.reduceMotion
                )) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                HStack(alignment: .center, spacing: CadenceDesignMetrics.spacingS) {
                    configuration.label
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: CadenceDesignMetrics.spacingS)
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .frame(
                            width: CadenceDesignMetrics.disclosureChevronFrame,
                            height: CadenceDesignMetrics.disclosureChevronFrame,
                            alignment: .center
                        )
                        .contentShape(Rectangle())
                        .accessibilityHidden(true)
                }
                .frame(
                    minHeight: CadenceDesignMetrics.disclosureHitTarget,
                    alignment: .center
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.cadencePlain)
            .accessibilityIdentifier(accessibilityIdentifier)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(configuration.isExpanded ? "Collapse this section." : "Expand this section.")
            .overlay(alignment: .topLeading) {
                Text(configuration.isExpanded ? "Expanded" : "Collapsed")
                    .font(.system(size: 1))
                    .foregroundStyle(Color.clear)
                    .frame(width: 1, height: 1)
                    .accessibilityLabel("Disclosure state")
                    .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("\(accessibilityIdentifier)-state")
            }

            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

struct CadenceDisclosureLayoutGeometry: Equatable, Sendable {
    let isExpanded: Bool
    let rowHeight: CGFloat
    let chevronFrame: CGRect

    var rowMidY: CGFloat { rowHeight / 2 }
    var chevronMidY: CGFloat { chevronFrame.midY }

    init(labelHeight: CGFloat, isExpanded: Bool) {
        self.isExpanded = isExpanded
        rowHeight = max(CadenceDesignMetrics.disclosureHitTarget, labelHeight)
        chevronFrame = CGRect(
            x: 0,
            y: (rowHeight - CadenceDesignMetrics.disclosureChevronFrame) / 2,
            width: CadenceDesignMetrics.disclosureChevronFrame,
            height: CadenceDesignMetrics.disclosureChevronFrame
        )
    }
}

struct CadencePassiveCard<Content: View>: View {
    @Environment(\.cadenceAccessibility) private var accessibility
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(CadenceDesignMetrics.spacingM)
            .background(FlowTheme.elevated, in: RoundedRectangle(cornerRadius: CadenceDesignMetrics.radiusS))
            .overlay {
                RoundedRectangle(cornerRadius: CadenceDesignMetrics.radiusS)
                    .stroke(
                        accessibility.increasedContrast ? FlowTheme.borderStrong : FlowTheme.border,
                        lineWidth: accessibility.increasedContrast ? 2 : 1
                    )
            }
    }
}
