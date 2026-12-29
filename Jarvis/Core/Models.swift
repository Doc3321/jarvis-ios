import Foundation

// Shapes returned by the Jarvis API (camelCase JSON). Optional where the server may omit a field.

struct Decision: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let question: String
    let whatJarvisDid: String
    let status: String
    let deadlineUtc: Date?
    let deferredUntil: Date?
    let isFixture: Bool
    let createdAt: Date
}

struct HandoffAgent: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let objective: String
    let environmentKey: String
    let status: String
    let lastUpdateAt: Date
    let nextActionOwner: String
    let isFixture: Bool
}

struct Advanced: Codable, Sendable, Hashable {
    let kind: String
    let title: String
    let detail: String
    let ref: String?
    let at: Date
    let isFixture: Bool
}

struct Commitment: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let startUtc: Date
    let endUtc: Date
    let `protected`: Bool
    let isFixture: Bool
}

struct Today: Codable, Sendable {
    var paused: Bool = false
    var decisions: [Decision] = []
    var agents: [HandoffAgent] = []
    var advanced: [Advanced]? = nil
    var commitments: [Commitment]? = nil
}

struct Approval: Codable, Sendable, Hashable {
    let id: String
    let action: String
    let riskLevel: Risk
    let status: String?
    let payload: JSONValue?
    var summary: String? { payload?["summary"]?.string }
    var details: String? { payload?["details"]?.string }
    var kind: String? { payload?["kind"]?.string }
}

struct AgentTask: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let instruction: String?
    let status: String
    let origin: String?
    let result: String?
    let error: String?
    let help: String?
    /// What he didn't get to before the task gave up; "Done" still starts it again.
    var helpMissed: String? = nil
    let createdAt: Date
    let completedAt: Date?
    let approval: Approval?
    var parentTaskId: String? = nil
    var notesLog: String? = nil
    var updatedAt: Date? = nil

    var isOpen: Bool { ["Queued", "Running", "WaitingApproval", "WaitingOwner"].contains(status) }
    /// A task that gave up waiting for him isn't a failure: it goes on as soon as he did his part.
    var shownStatus: String { helpMissed == nil ? status : "WaitingOwner" }

    var statusLabel: String {
        switch shownStatus {
        case "Queued": "Queued"
        case "Running": "Working"
        case "WaitingApproval": "Needs your OK"
        case "WaitingOwner": "Needs you"
        case "Succeeded": "Done"
        case "NotLive": "Ready, not live yet"
        case "Failed": "Couldn't finish"
        case "Cancelled": "Cancelled"
        default: status
        }
    }
}

/// A task on Jarvis's own computer (computer use, /api/computer/tasks). Clicks on Buy/Send/Delete-like buttons wait for
/// the owner's OK (pendingApprovalId); sign-ins and CAPTCHAs wait for him to take over (WaitingOwner).
struct ComputerTask: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let instruction: String?
    let status: String
    let origin: String?
    var waitingFor: String? = nil
    var help: String? = nil
    var pendingApprovalId: String? = nil
    var result: String? = nil
    var error: String? = nil
    var costUsd: Double? = nil
    let createdAt: Date
    var updatedAt: Date? = nil
    var completedAt: Date? = nil

    var isOpen: Bool { ["Queued", "Running", "WaitingApproval", "WaitingOwner"].contains(status) }
    var statusLabel: String {
        switch status {
        case "Queued": "Queued"
        case "Running": "Working on his computer"
        case "WaitingApproval": "Needs your OK"
        case "WaitingOwner": "Needs you on his computer"
        case "Succeeded": "Done"
        case "Failed": "Couldn't finish"
        case "Cancelled": "Cancelled"
        default: status
        }
    }
}

struct ExternalAction: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let tool: String
    let action: String
    let recipient: String?
    let status: String
    let payloadJson: String
    let authorizationNote: String?
    let riskLevel: Risk?
    let isFixture: Bool
    let updatedAt: Date
    /// A letter leaves after this; until then he can take it back.
    let undoUntil: Date?

    /// The text he may rewrite before he approves: letters only.
    var letter: String? {
        guard tool == "gmail", let d = payloadJson.data(using: .utf8), let j = try? JSONDecoder().decode(JSONValue.self, from: d) else { return nil }
        return j["text"]?.string
    }

    var payloadText: String {
        guard let d = payloadJson.data(using: .utf8), let j = try? JSONDecoder().decode(JSONValue.self, from: d) else { return "" }
        return j["summary"]?.string ?? j["text"]?.string ?? j["subject"]?.string ?? ""
    }
}

struct Run: Codable, Sendable, Identifiable, Hashable {
    struct Check: Codable, Sendable, Hashable { let name: String; let passed: Bool; let detail: String }
    struct Link: Codable, Sendable, Hashable { let label: String; let ref: String }
    let id: String
    let createdAt: Date
    let trigger: String
    let whatHappened: String
    let whyConnected: String
    let actionChosen: String
    let whatItDid: String
    let whyContacted: String?
    let stillOpen: String?
    let isFixture: Bool
    let checks: [Check]
    let links: [Link]
}

struct Message: Codable, Sendable, Identifiable, Hashable, ChatRow {
    let id: String
    let clientMessageId: String
    let role: String
    let text: String
    let channel: String
    let createdAt: Date
    var linksJson: String? = nil          // [{"label":"photo.jpg","ref":"media:<id>"}, …]
    var newsKind: String? = nil           // set on news that needs nothing from him
    var knownAt: String? = nil
    var isOwner: Bool { role == "owner" }
    var canKnow: Bool { role == "jarvis" && newsKind != nil && knownAt == nil }
}

struct KnewBody: Encodable, Sendable { let clientMessageId: String }
struct KnewResult: Decodable, Sendable { let message: String }

struct ChatResult: Codable, Sendable {
    let owner: Message
    let jarvis: Message
    let intent: String
    let duplicate: Bool
}

struct Goal: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let status: String
    let importance: String?
    let isFixture: Bool?
}

struct Routine: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    let instruction: String
    let schedule: String
    let kind: String
    let status: String
    let nextRunAt: Date
    let lastRunAt: Date?
    let lastResult: String?
    var isActive: Bool { status == "Active" }
}

struct DecisionDetail: Codable, Sendable {
    struct D: Codable, Sendable {
        let id: String
        let question: String
        let context: String
        let whatJarvisDid: String
        let status: String
        let deadlineUtc: Date?
        let answerOption: String?
        let answerText: String?
        let answeredAt: Date?
        let isFixture: Bool
        let createdAt: Date
    }
    struct Option: Codable, Sendable, Identifiable, Hashable { let key: String; let label: String; let actionTool: String?; var id: String { key } }
    struct Artifact: Codable, Sendable, Identifiable, Hashable { let id: String; let kind: String; let title: String; let content: String }
    struct Why: Codable, Sendable { let whatHappened: String; let whyConnected: String; let actionChosen: String; let whatItDid: String; let whyContacted: String?; let stillOpen: String? }
    let decision: D
    let options: [Option]
    let artifacts: [Artifact]
    let why: Why?
}

struct AutonomySwitch: Codable, Sendable, Identifiable, Hashable {
    let key: String
    let label: String
    let group: String
    var enabled: Bool
    let risk: Int
    var id: String { key }
}

struct AutonomyState: Codable, Sendable {
    var switches: [AutonomySwitch]
    let alwaysAsks: [String]
}

/// Control → Email replies (GET/PUT /api/email-replies).
struct EmailReplySettings: Codable, Sendable, Equatable {
    var people: String
    var others: String
    var addresses: [String]
    var mutedMailboxes: [String]
    var facts: String
    var signOff: String
}

struct EmailReplyState: Codable, Sendable {
    struct Mailbox: Codable, Sendable, Identifiable { let address: String; let connected: Bool; var id: String { address } }
    let settings: EmailReplySettings
    let mailboxes: [Mailbox]
}

struct OwnerSettings: Codable, Sendable {
    var paused: Bool
    var quietStart: String
    var quietEnd: String
    var defaultChannelPreference: String
}

struct VoiceInfo: Codable, Sendable {
    struct Profile: Codable, Sendable { var engine: String?; var voice: String; var speed: Double?; var languagePolicy: String? }
    struct EngineVoice: Codable, Sendable, Identifiable, Hashable { let id: String; let name: String; let language: String?; let notes: String? }
    struct Engine: Codable, Sendable { let healthy: Bool?; let model: String?; let voices: [EngineVoice] }
    struct Line: Codable, Sendable, Identifiable, Hashable { let id: String; let text: String }
    let engine: Engine
    let profile: Profile
    let auditionLines: [Line]?
}

struct Memory: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let domain: String
    let kind: String
    let content: String
    let provenance: String
    let sensitivity: String
    let confidence: Double
    let observedAt: Date
    let validUntil: Date?
    let status: String
}

struct PersonaState: Codable, Sendable {
    struct Section: Codable, Sendable, Identifiable, Hashable { let key: String; let title: String; let text: String; let core: Bool; var id: String { key } }
    struct Change: Codable, Sendable, Identifiable, Hashable { let id: String; let section: String; let proposed: String; let reason: String; let evidence: String; let confidence: Double; let status: String; let decisionNote: String? }
    let foundation: String
    let version: Int
    let sections: [Section]
    let pending: [Change]
}

struct Mission: Codable, Sendable {
    struct Act: Codable, Sendable, Identifiable, Hashable { let id: String; let tool: String; let action: String; let recipient: String?; let riskLevel: Risk; let status: String; let authorizationNote: String? }
    struct AuditEntry: Codable, Sendable, Identifiable, Hashable { let id: Flex; let actor: String; let action: String; let target: String?; let detail: String; let occurredAt: Date }
    var paused: Bool
    var disabledTools: [String]
    let killSwitchOptions: [String]
    let pending: [Act]
    let recent: [Act]
    let audit: [AuditEntry]
    let spendTodayUsd: Double
}

struct Ok: Codable, Sendable {}
struct IdResult: Codable, Sendable { let id: String }

/// Server enums are strings ("High"); demo data and older payloads may use numbers. Both decode.
struct Risk: Codable, Sendable, Hashable {
    let level: Int
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int.self) { level = n; return }
        let s = (try? c.decode(String.self)) ?? ""
        level = ["ReadOnly": 0, "Low": 1, "Conditional": 2, "High": 3, "Forbidden": 4][s] ?? 0
    }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(level) }
    var isHigh: Bool { level >= 3 }
}

/// An id or value that may arrive as a string or a number.
struct Flex: Codable, Sendable, Hashable {
    let value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let n = try? c.decode(Int64.self) { value = String(n) }
        else if let d = try? c.decode(Double.self) { value = String(d) }
        else { value = "" }
    }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(value) }
}

/// Something Jarvis needs from the owner (attention broker, GET /api/asks). The Inbox shows the ones without a native card
/// of their own: Claude Code permissions and "waiting", sign-ins (opened on this device only), reconnects.
struct OwnerAsk: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let kind: String
    let status: String
    let priority: String
    let timeSensitive: Bool
    let requiredProof: String
    let title: String
    let say: String
    let detail: String?
    let options: [String]
    let url: String?
    let urlHost: String?
    let deadlineAt: Date?
    let createdAt: Date
    let nativeCard: Bool

    var isSignIn: Bool { ["cc_signin", "signin", "connector_reauth", "cc_auth"].contains(kind) }
    var isPermission: Bool { kind == "cc_permission" }
    var needsPasskey: Bool { requiredProof == "Passkey" }
}

extension OwnerAsk {
    /// Team-run asks link to /team/<run id>: the native run view opens instead of the web page.
    var teamRunId: String? {
        guard let s = url, let u = URL(string: s) else { return nil }
        let parts = u.pathComponents
        guard let i = parts.firstIndex(of: "team"), i + 1 < parts.count else { return nil }
        return parts[i + 1]
    }
}
