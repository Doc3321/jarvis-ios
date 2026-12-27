import SwiftUI

/// Email replies: whom Jarvis answers in his own name, how much he may do alone, and what he may tell people.
struct EmailRepliesView: View {
    @State private var state = Resource<EmailReplyState>("/api/email-replies")
    @State private var draft: EmailReplySettings?
    @State private var newAddress = ""
    @State private var saving = false

    private var saved: EmailReplySettings? { state.value?.settings }
    private var changed: Bool { draft != nil && draft != saved }

    var body: some View {
        Form {
            if let e = state.error { ErrorBanner(text: e) }
            if let binding = Binding($draft) {
                peopleSection(binding)
                othersSection(binding)
                mailboxSection(binding)
                Section {
                    TextField("For example: new versions of the shop go live automatically.", text: binding.facts, axis: .vertical)
                        .lineLimit(3...10)
                        .accessibilityIdentifier("emailReplies.facts")
                } header: { Text("What he may tell people") } footer: {
                    Text("He states only what is written here or in the email itself. Anything else he passes to you.")
                }
                Section {
                    TextField("Jarvis", text: binding.signOff)
                } header: { Text("Signs as") } footer: {
                    Text("He writes as your British personal assistant, in the language of the person he answers.")
                }
                Section {
                    Label("Money, access or agreements", systemImage: "lock.fill").foregroundStyle(.secondary)
                    Label("Links, and anything he says was done", systemImage: "lock.fill").foregroundStyle(.secondary)
                    Label("Anything he is not certain of", systemImage: "lock.fill").foregroundStyle(.secondary)
                } header: { Text("Always waits for you") } footer: { Text("These replies wait in your inbox, whoever they are for.") }
            } else if state.error == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Email replies")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(!changed || saving).accessibilityIdentifier("emailReplies.save")
            }
        }
        .task {
            await state.load()
            if draft == nil { draft = saved }
        }
        .refreshable {
            let untouched = !changed
            await state.load()
            if untouched { draft = saved }
        }
    }

    private func peopleSection(_ s: Binding<EmailReplySettings>) -> some View {
        Section {
            Picker("When they write", selection: s.people) {
                Text("Leave it to me").tag("off")
                Text("Write a draft").tag("draft")
                Text("Ask me first").tag("ask")
                Text("Answer by himself").tag("send")
            }
            ForEach(s.wrappedValue.addresses, id: \.self) { Text($0).font(.callout) }
                .onDelete { s.wrappedValue.addresses.remove(atOffsets: $0) }
            HStack {
                TextField("dana@example.com or *@company.com", text: $newAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                    .onSubmit(add)
                Button("Add", action: add).disabled(!newAddress.contains("@"))
            }
        } header: { Text("People you choose") } footer: {
            Text("Only these people can get an answer without you seeing it first. He tells you each time.")
        }
    }

    private func othersSection(_ s: Binding<EmailReplySettings>) -> some View {
        Section {
            Picker("When they write", selection: s.others) {
                Text("Leave it to me").tag("off")
                Text("Write a draft").tag("draft")
                Text("Ask me first").tag("ask")
            }
        } header: { Text("Everyone else") } footer: { Text("Newsletters, receipts and automatic mail are never answered.") }
    }

    @ViewBuilder
    private func mailboxSection(_ s: Binding<EmailReplySettings>) -> some View {
        if let boxes = state.value?.mailboxes {
            Section {
                ForEach(boxes) { box in
                    Toggle(isOn: Binding(
                        get: { !s.wrappedValue.mutedMailboxes.contains(box.address.lowercased()) },
                        set: { on in
                            s.wrappedValue.mutedMailboxes.removeAll { $0 == box.address.lowercased() }
                            if !on { s.wrappedValue.mutedMailboxes.append(box.address.lowercased()) }
                        }
                    )) {
                        VStack(alignment: .leading) {
                            Text(box.address).font(.callout)
                            if !box.connected { Text("Needs reconnecting in Apps & accounts").font(.caption).foregroundStyle(Theme.urgent) }
                        }
                    }
                }
                if boxes.isEmpty { Text("Connect Gmail in Apps & accounts first.").foregroundStyle(.secondary) }
            } header: { Text("Mailboxes he answers from") }
        }
    }

    private func add() {
        let a = newAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard a.contains("@"), draft?.addresses.contains(a) == false else { return }
        draft?.addresses.append(a)
        newAddress = ""
    }

    private func save() {
        guard let body = draft else { return }
        saving = true
        Task {
            if await Toaster.shared.run("Saved", { try await API.shared.put("/api/email-replies", body) }) {
                await state.load()
                draft = saved
            }
            saving = false
        }
    }
}
