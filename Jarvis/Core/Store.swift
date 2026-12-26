import Foundation
import Observation
import SwiftUI
import UIKit

/// Loads one API resource and keeps it fresh: on appear, on a timer while visible, on pull-to-refresh, and whenever
/// another screen changes something (`Refresh.bump()`). Keeps the last good value on a failed refresh.
@MainActor @Observable
final class Resource<T: Decodable & Sendable> {
    private(set) var value: T?
    private(set) var error: String?
    private(set) var loading = false
    private var again = false
    var path: String

    init(_ path: String) { self.path = path }

    func load() async {
        // A reload asked for while one is running runs again right after it, so a change is never missed.
        if loading { again = true; return }
        loading = true
        defer { loading = false }
        repeat { again = false; await loadOnce() } while again && !Task.isCancelled
    }

    private func loadOnce() async {
        do {
            value = try await API.shared.get(path, as: T.self)
            error = nil
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch let e as DecodingError {
            error = "Unexpected data from Jarvis (\(Self.describe(e)))"
        } catch {
            self.error = error.localizedDescription
        }
    }

    static func describe(_ e: DecodingError) -> String {
        switch e {
        case .keyNotFound(let k, let c): return "missing \(k.stringValue) at \(c.codingPath.map(\.stringValue).joined(separator: "."))"
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): return c.codingPath.map(\.stringValue).joined(separator: ".") + ": " + c.debugDescription
        @unknown default: return "decode"
        }
    }
}

/// App-wide "something changed" signal so every visible screen reloads after an action.
@MainActor @Observable
final class Refresh {
    static let shared = Refresh()
    private(set) var tick = 0
    func bump() { tick += 1 }
}

extension View {
    /// Load now, poll every `every` seconds while the view is on screen, and reload on `Refresh.bump()`.
    func live<T: Decodable & Sendable>(_ r: Resource<T>, every: Double = 15) -> some View {
        modifier(LiveModifier(load: { await r.load() }, every: every))
    }

    func live(every: Double = 15, _ load: @escaping @MainActor () async -> Void) -> some View {
        modifier(LiveModifier(load: load, every: every))
    }
}

private struct LiveModifier: ViewModifier {
    let load: @MainActor () async -> Void
    let every: Double
    @Environment(\.scenePhase) private var phase
    @State private var refresh = Refresh.shared

    func body(content: Content) -> some View {
        content
            .task(id: "\(refresh.tick)-\(phase == .active)") {
                guard phase == .active else { return }
                await load()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(every))
                    if Task.isCancelled { break }
                    await load()
                }
            }
            .refreshable { await load() }
    }
}

/// Runs an action, shows a short toast for the result, and refreshes every screen.
@MainActor @Observable
final class Toaster {
    static let shared = Toaster()
    var message: String?
    var isError = false
    private var hideTask: Task<Void, Never>?

    func show(_ text: String, error: Bool = false) {
        message = text
        isError = error
        hideTask?.cancel()
        hideTask = Task { try? await Task.sleep(for: .seconds(error ? 4 : 2.2)); if !Task.isCancelled { self.message = nil } }
    }

    /// Returns whether it worked: screens clear a field or close only on true, so a failed save never loses text.
    @discardableResult
    func run(_ success: String?, _ work: @escaping () async throws -> Void) async -> Bool {
        var ok = true
        do {
            try await work()
            if let success { show(success) }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            show(error.localizedDescription, error: true)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            ok = false
        }
        Refresh.shared.bump()
        return ok
    }
}

func clientId() -> String { UUID().uuidString.lowercased() }
