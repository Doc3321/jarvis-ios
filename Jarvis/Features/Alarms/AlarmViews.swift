import SwiftUI
import VisionKit

/// Alarms list (Plan → Alarms).
struct AlarmsView: View {
    @State private var store = AlarmStore.shared
    @State private var editing: MissionAlarm?

    var body: some View {
        List {
            if let e = store.lastError { ErrorBanner(text: e).listRowSeparator(.hidden) }
            if store.alarms.isEmpty {
                EmptyState(symbol: "alarm", title: "No alarms", detail: "Set a wake-up that only stops after push-ups, squats or scanning a barcode.")
            }
            ForEach(store.alarms) { a in
                Button { editing = a } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.timeText).font(.system(size: 44, weight: .light, design: .rounded).monospacedDigit())
                            Text("\(a.label) · \(a.daysText)").font(.subheadline).foregroundStyle(.secondary)
                            Label(a.mission == .barcode || a.mission == .math ? a.mission.title : "\(a.reps) \(a.mission.title.lowercased())", systemImage: a.mission.symbol)
                                .font(.caption).foregroundStyle(Theme.accent)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { a.enabled }, set: { on in var b = a; b.enabled = on; Task { await store.save(b) } })).labelsHidden()
                    }
                    .foregroundStyle(a.enabled ? .primary : .secondary)
                }
                .swipeActions { Button("Delete", role: .destructive) { Task { await store.delete(a) } } }
            }
        }
        .navigationTitle("Alarms")
        .toolbar { Button { editing = MissionAlarm() } label: { Image(systemName: "plus") }.accessibilityIdentifier("alarms.add") }
        .sheet(item: $editing) { a in AlarmEditor(alarm: a) }
        .task { _ = await store.authorize() }
    }
}

struct AlarmEditor: View {
    @State var alarm: MissionAlarm
    @State private var time = Date()
    @State private var scanning = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel).labelsHidden().frame(maxWidth: .infinity)
                Section("Repeat") {
                    HStack {
                        ForEach(1...7, id: \.self) { d in
                            let on = alarm.weekdays.contains(d)
                            Button(String(Calendar.current.veryShortWeekdaySymbols[d - 1])) {
                                if on { alarm.weekdays.remove(d) } else { alarm.weekdays.insert(d) }
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 36, height: 36)
                            .background(on ? Theme.accent : Color.secondary.opacity(0.15), in: .circle)
                            .foregroundStyle(on ? .white : .primary)
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("Mission to turn it off") {
                    Picker("Mission", selection: $alarm.mission) {
                        ForEach(WakeMission.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    if alarm.mission == .pushups || alarm.mission == .squats {
                        Stepper("\(alarm.reps) reps", value: $alarm.reps, in: 5...100, step: 5)
                    }
                    if alarm.mission == .barcode {
                        Button(alarm.barcode == nil ? "Register a barcode" : "Barcode registered ✓ (scan again to change)") { scanning = true }
                        Text("Scan something far from your bed, like a toothpaste box in the bathroom. In the morning you'll have to walk there and scan it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    TextField("Label", text: $alarm.label)
                    Toggle("Morning brief from Jarvis afterwards", isOn: $alarm.morningBrief)
                } footer: {
                    Text("Stop on the alarm screen only snoozes it for a minute. It keeps coming back until the mission is done.")
                }
            }
            .navigationTitle("Alarm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
                        alarm.hour = c.hour ?? 7; alarm.minute = c.minute ?? 0
                        let a = alarm
                        Task { await AlarmStore.shared.save(a) }
                        dismiss()
                    }
                    .disabled(alarm.mission == .barcode && alarm.barcode == nil)
                }
            }
            .onAppear { time = Calendar.current.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: Date()) ?? Date() }
            .sheet(isPresented: $scanning) {
                BarcodeScanner { code in alarm.barcode = code; scanning = false }
            }
        }
    }
}

/// Full-screen mission shown when an alarm is ringing. There is no close button: finishing the mission is the way out.
struct WakeMissionView: View {
    let alarm: MissionAlarm
    var onDone: () -> Void
    @State private var counter: RepCounter
    @State private var scanned = false
    @State private var wrongCode = false
    @State private var math = MathProblem()
    @State private var answer = ""
    @State private var finished = false
    @State private var voice = VoiceSession()
    @State private var restarted = false
    @Environment(\.scenePhase) private var scenePhase

    init(alarm: MissionAlarm, onDone: @escaping () -> Void) {
        self.alarm = alarm
        self.onDone = onDone
        _counter = State(initialValue: RepCounter(mission: alarm.mission))
    }

    var body: some View {
        ZStack {
            if (alarm.mission == .pushups || alarm.mission == .squats) && !finished {
                CameraPreview(session: counter.session).ignoresSafeArea().opacity(0.55)
            }
            LinearGradient(colors: [.black.opacity(0.75), .clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 24) {
                Text(Date().clock).font(.system(size: 64, weight: .thin, design: .rounded)).foregroundStyle(.white)
                Text(alarm.label).font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                Spacer()
                if finished { done } else { mission }
                Spacer()
            }
            .padding(24)
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        .onAppear { if alarm.mission == .pushups || alarm.mission == .squats { counter.start() } }
        .onDisappear { counter.stop(); voice.cancel() }
        .onChange(of: counter.reps) { if counter.reps >= alarm.reps { finish() } }
        // Leaving the app mid-mission (e.g. to open Calculator) starts the math over with new questions.
        .onChange(of: scenePhase) {
            if scenePhase != .active && alarm.mission == .math && !finished { math = MathProblem(); answer = ""; restarted = true }
        }
    }

    @ViewBuilder private var mission: some View {
        switch alarm.mission {
        case .pushups, .squats:
            VStack(spacing: 12) {
                Text("\(min(counter.reps, alarm.reps))")
                    .font(.system(size: 120, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: counter.reps)
                Text("of \(alarm.reps) \(alarm.mission.title.lowercased())").font(.title3).foregroundStyle(.white.opacity(0.8))
                Label(counter.hint, systemImage: counter.seesBody ? "figure.stand" : "camera.viewfinder")
                    .font(.subheadline).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
            }
        case .barcode:
            VStack(spacing: 16) {
                Image(systemName: "barcode.viewfinder").font(.system(size: 80)).foregroundStyle(.white)
                Text("Go scan your barcode").font(.title.weight(.bold)).foregroundStyle(.white)
                if wrongCode { Text("That's not the registered one").foregroundStyle(Theme.urgent) }
                Button { scanned = true } label: { Text("Scan").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6) }
                    .buttonStyle(.glassProminent).controlSize(.large)
            }
            .sheet(isPresented: $scanned) {
                BarcodeScanner { code in
                    scanned = false
                    if code == alarm.barcode { finish() } else { wrongCode = true }
                }
            }
        case .math:
            VStack(spacing: 16) {
                Text(math.question).font(.system(size: 48, weight: .bold, design: .rounded)).foregroundStyle(.white)
                TextField("Answer", text: $answer)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(.title)
                    .padding(14)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                    .onChange(of: answer) {
                        if Int(answer) == math.answer {
                            math.solved += 1; answer = ""
                            if math.solved >= 3 { finish() } else { math.next() }
                        }
                    }
                Text("\(math.solved) of 3").foregroundStyle(.white.opacity(0.7))
                Text(restarted ? "You left the app, so the math started over." : "Leaving the app starts the math over.")
                    .font(.footnote).foregroundStyle(restarted ? Theme.urgent : .white.opacity(0.5))
            }
        }
    }

    private var done: some View {
        VStack(spacing: 18) {
            Image(systemName: "sun.max.fill").font(.system(size: 80)).foregroundStyle(.yellow).symbolEffect(.bounce)
            Text("Good morning").font(.largeTitle.weight(.bold)).foregroundStyle(.white)
            if !voice.replyText.isEmpty { ScrollView { Text(voice.replyText).foregroundStyle(.white.opacity(0.85)) }.frame(maxHeight: 220) }
            Button { onDone() } label: { Text("Start the day").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6) }
                .buttonStyle(.glassProminent).controlSize(.large)
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        counter.stop()
        AlarmStore.shared.completed(alarm.id.uuidString)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if alarm.morningBrief && !Config.demo {
            voice.handsFree = false
            voice.send("Good morning. I just woke up and finished my alarm mission. Give me a short spoken morning brief: what matters today.")
        }
    }
}

struct MathProblem {
    var a = 0, b = 0, c = 0
    var solved = 0
    init() { next() }
    var question: String { "\(a) × \(b) + \(c)" }
    var answer: Int { a * b + c }
    mutating func next() { a = Int.random(in: 6...19); b = Int.random(in: 3...9); c = Int.random(in: 10...99) }
}

/// Barcode / QR scanner (VisionKit Live Text scanner, on-device).
struct BarcodeScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        guard DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
            let vc = UIHostingController(rootView: Text("Barcode scanning isn't available on this device").padding())
            return vc
        }
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode()], qualityLevel: .balanced, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let b) = item, let v = b.payloadStringValue {
                    done = true
                    dataScanner.stopScanning()
                    onCode(v)
                    return
                }
            }
        }
    }
}
