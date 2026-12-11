import SwiftUI

/// One task on Jarvis's own computer. With `actions`, the card carries what the owner can do right now: approve or
/// refuse the click Jarvis is waiting on, open the live screen to take over, say he's done, or stop the task.
struct ComputerTaskCard: View {
    let t: ComputerTask
    let actions: Bool
    @State private var busy = false

    var body: some View {
        Card(tint: Theme.statusColor(t.status)) {
            HStack {
                Label(t.statusLabel, systemImage: "desktopcomputer").font(.caption.weight(.semibold)).foregroundStyle(Theme.statusColor(t.status))
                if t.status == "Running" { ProgressView().controlSize(.mini) }
                Spacer()
                Text((t.updatedAt ?? t.createdAt).ago).font(.caption).foregroundStyle(.tertiary)
            }
            Text(t.title).font(.headline).foregroundStyle(.primary).multilineTextAlignment(.leading)
            if let h = t.help, t.status == "WaitingOwner" { Label(h, systemImage: "hand.point.up.left.fill").font(.subheadline).foregroundStyle(Theme.waiting) }
            if let r = t.result, !r.isEmpty { Text(r).font(.subheadline).foregroundStyle(.secondary).lineLimit(4).multilineTextAlignment(.leading) }
            if let e = t.error, !e.isEmpty { Text(e).font(.subheadline).foregroundStyle(Theme.urgent).lineLimit(3) }
            if actions { buttons.controlSize(.large).disabled(busy) }
        }
    }

    @ViewBuilder private var buttons: some View {
        if t.status == "WaitingApproval", let approval = t.pendingApprovalId {
            HStack(spacing: 10) {
                Button { act("Approved") { try await Approvals.approve(approval) } } label: { Label("Approve", systemImage: "checkmark").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).tint(Theme.ok)
                    .accessibilityIdentifier("computer.approve")
                Button { act("Jarvis won't click it") { try await Approvals.deny(approval, reason: "denied in the iPhone app") } } label: { Label("Don't", systemImage: "xmark").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
            }
            NavigationLink(value: Route.computer) { Label("Watch his screen", systemImage: "eye").frame(maxWidth: .infinity) }.buttonStyle(.glass)
        } else if t.status == "WaitingOwner" {
            HStack(spacing: 10) {
                NavigationLink(value: Route.computer) { Label("Take over", systemImage: "hand.raised").lineLimit(1).frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
                Button {
                    act("Thanks: Jarvis continues") {
                        // Give the screen back first if he still holds it, then let the task go on.
                        do { try await API.shared.post("/api/computer/handback", ["target": "jarvis"]) } catch {}
                        try await API.shared.post("/api/computer/tasks/\(t.id)/done")
                    }
                } label: { Text("Done, continue").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
            }
        } else if t.isOpen {
            HStack(spacing: 10) {
                NavigationLink(value: Route.computer) { Label("Watch", systemImage: "eye").frame(maxWidth: .infinity) }.buttonStyle(.glass)
                Button(role: .destructive) { act("Stopped") { try await API.shared.post("/api/computer/tasks/\(t.id)/cancel") } } label: { Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
            }
        }
    }

    private func act(_ success: String, _ work: @escaping () async throws -> Void) {
        busy = true
        Task { await Toaster.shared.run(success, work); busy = false }
    }
}

/// Jarvis's computer, live: the web page (noVNC view, take over / hand back, steps with screenshots) in a web view, so
/// the owner can watch and take over from the phone.
struct ComputerView: View {
    @State private var reloadKey = 0

    var body: some View {
        WebContainer(path: "/ai/computer")
            .id(reloadKey)
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            .navigationTitle("His computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { reloadKey += 1 } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Reload")
                }
            }
    }
}
