import SwiftUI
import UIKit

/// D.A.D design language: black ground, quiet surfaces, one accent, two weights (400 and 600), radius 28 cards, pills.
/// Glass is left to the system bars. No gradients, no side stripes, no coloured bands: colour means state.
enum Theme {
    static let ground = Color.black
    static let surface = Color(hex: 0x161617)
    static let raised = Color(hex: 0x1D1D1F)
    static let hairline = Color.white.opacity(0.08)

    static let text = Color(hex: 0xF5F5F7)
    static let muted = Color(hex: 0xA1A1A6)
    static let subtle = Color(hex: 0x86868B)

    static let accent = Color(hex: 0x2997FF)
    static let urgent = Color(hex: 0xFF6B5E)
    static let ok = Color(hex: 0x30D158)
    static let waiting = Color(hex: 0xFFB340)

    static let radius: CGFloat = 28
    static let bubble: CGFloat = 20

    static func statusColor(_ status: String) -> Color {
        switch status {
        case "Running", "Queued": accent
        case "WaitingApproval", "WaitingOwner", "AwaitingAuthorization", "Uncertain", "NotLive": waiting
        case "Succeeded", "Active", "Done": ok
        case "Failed", "Denied": urgent
        default: muted
        }
    }

    /// Large titles at 600 (iOS uses 700).
    @MainActor static func applySystemBars() {
        let size = UIFont.preferredFont(forTextStyle: .largeTitle).pointSize
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: UIFont.systemFont(ofSize: size, weight: .semibold)]
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: Buttons

/// The one main action: a light pill with black text.
struct PillButtonStyle: ButtonStyle {
    var filled = true
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let large = size == .large || size == .extraLarge
        configuration.label
            .font((large ? Font.body : Font.subheadline).weight(.semibold))
            .foregroundStyle(filled ? Color.black : (configuration.role == .destructive ? Theme.urgent : Theme.text))
            .padding(.horizontal, large ? 20 : 16)
            .frame(minHeight: large ? 48 : 36)
            .background(filled ? Theme.text : Color.white.opacity(0.1), in: .capsule)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .contentShape(.capsule)
    }
}

/// A round icon button (send, record, talk).
struct RoundButtonStyle: ButtonStyle {
    var filled = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(filled ? Color.black : Theme.text)
            .frame(width: 44, height: 44)
            .background(filled ? Theme.text : Theme.raised, in: .circle)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .contentShape(.circle)
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
    static var quiet: PillButtonStyle { PillButtonStyle(filled: false) }
}

extension ButtonStyle where Self == RoundButtonStyle {
    static var round: RoundButtonStyle { RoundButtonStyle() }
    static var roundQuiet: RoundButtonStyle { RoundButtonStyle(filled: false) }
}

extension View {
    /// A text field on black.
    func field() -> some View {
        padding(.horizontal, 20).frame(minHeight: 52).background(Theme.surface, in: .capsule)
    }
}

// MARK: Blocks

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: .rect(cornerRadius: Theme.radius, style: .continuous))
    }
}

struct StatusPill: View {
    let text: String
    var color: Color = Theme.muted

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: .capsule)
    }
}

struct SectionHeader: View {
    let title: String
    var count: Int? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
            if let count, count > 0 { Text("\(count)").font(.title3.weight(.semibold)).foregroundStyle(Theme.subtle) }
            Spacer()
        }
        .padding(.top, 16)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A row that opens another screen: icon, name, one line of why.
struct LinkRow: View {
    let symbol: String
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.body).foregroundStyle(Theme.muted).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(Theme.text)
                if let detail { Text(detail).font(.footnote).foregroundStyle(Theme.subtle) }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.subtle)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

/// Two-tone: a white statement, then its grey turn.
struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title + ".").foregroundStyle(Theme.text)
            Text(detail).foregroundStyle(Theme.subtle)
        }
        .font(.title2.weight(.semibold))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 32)
        .accessibilityElement(children: .combine)
    }
}

struct ErrorBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundStyle(Theme.urgent)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: .rect(cornerRadius: 16, style: .continuous))
    }
}

struct ToastOverlay: View {
    @State private var toaster = Toaster.shared

    var body: some View {
        VStack {
            if let m = toaster.message {
                Label(m, systemImage: toaster.isError ? "exclamationmark.circle" : "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(toaster.isError ? Theme.urgent : Theme.text)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(Theme.raised, in: .capsule)
                    .overlay(Capsule().strokeBorder(Theme.hairline))
                    .padding(.horizontal, 24)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityIdentifier("toast")
            }
            Spacer()
        }
        .padding(.top, 6)
        .animation(.spring(duration: 0.35), value: toaster.message)
        .allowsHitTesting(false)
    }
}

extension Date {
    var ago: String {
        let s = -timeIntervalSinceNow
        if s < 0 { return "in " + Self.span(-s) }
        if s < 60 { return "just now" }
        return Self.span(s) + " ago"
    }

    var inTime: String {
        let s = timeIntervalSinceNow
        return s <= 0 ? "now" : "in " + Self.span(s)
    }

    static func span(_ s: Double) -> String {
        if s < 3600 { return "\(max(1, Int(s / 60)))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }

    var clock: String { formatted(date: .omitted, time: .shortened) }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
