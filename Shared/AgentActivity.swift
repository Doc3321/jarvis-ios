import ActivityKit
import Foundation

/// Live Activity for an agent task: lock screen + Dynamic Island while Jarvis's agent works.
struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String        // Queued | Running | WaitingApproval | WaitingOwner | Succeeded | Failed | Cancelled
        var detail: String        // latest line: what it's doing, what it needs, or the result
        var updatedAt: Date
    }
    var taskId: String
    var title: String
}

extension AgentActivityAttributes.ContentState {
    var label: String {
        switch status {
        case "Queued": "Queued"
        case "Running": "Working"
        case "WaitingApproval": "Needs your OK"
        case "WaitingOwner": "Needs you"
        case "Succeeded": "Done"
        case "Failed": "Couldn't finish"
        case "Cancelled": "Cancelled"
        default: status
        }
    }
    var symbol: String {
        switch status {
        case "Running", "Queued": "sparkles"
        case "WaitingApproval", "WaitingOwner": "hand.raised.fill"
        case "Succeeded": "checkmark.circle.fill"
        default: "xmark.circle.fill"
        }
    }
    var isFinal: Bool { ["Succeeded", "Failed", "Cancelled"].contains(status) }
}
