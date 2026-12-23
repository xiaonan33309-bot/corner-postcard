import Foundation

/// Lets one piece of heavy model work run at a time: a drawing, or one step of preparing a downloaded model. Both
/// together would need more memory than iOS allows an app. Whoever waits goes in the order they came.
actor ModelGate {
    static let shared = ModelGate()

    private var isTaken = false
    private var waiting: [(id: UUID, turn: CheckedContinuation<Bool, Never>)] = []

    /// Runs `work` once nothing else is running; throws `CancellationError` when cancelled while it waits.
    func run<Result: Sendable>(_ work: @Sendable () async throws -> Result) async throws -> Result {
        try await enter()
        defer { leave() }
        return try await work()
    }

    private func enter() async throws {
        try Task.checkCancellation()
        guard isTaken else {
            isTaken = true
            return
        }
        let id = UUID()
        let hasTurn = await withTaskCancellationHandler {
            await withCheckedContinuation { turn in
                if Task.isCancelled { turn.resume(returning: false) } else { waiting.append((id, turn)) }
            }
        } onCancel: {
            Task { await self.giveUp(id) }
        }
        guard hasTurn else { throw CancellationError() }
    }

    private func leave() {
        if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().turn.resume(returning: true) }
    }

    private func giveUp(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(returning: false)
    }
}
