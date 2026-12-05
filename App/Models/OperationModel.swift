import Foundation
import FCKit
import Observation

/// One running (or finished) device operation, shown as a step list with progress.
@MainActor @Observable
final class OperationModel: Identifiable {
    enum Kind: Equatable {
        case snapshot, restore, applySettings, enterDFU, exitDFU

        var title: String {
            switch self {
            case .snapshot: "Back Up"
            case .restore: "Restore Firmware + Settings"
            case .applySettings: "Restore Settings"
            case .enterDFU: "Enter DFU Mode"
            case .exitDFU: "Exit DFU Mode"
            }
        }

        var isCompact: Bool { self == .enterDFU || self == .exitDFU }
    }

    enum StepStatus: Equatable { case pending, running, done, skipped, failed }

    struct StepState: Identifiable, Equatable {
        let step: WorkflowStep
        var status: StepStatus = .pending
        var detail: String?
        var progress: Double?
        var id: WorkflowStep { step }
    }

    enum Phase {
        case configuring
        case running
        case succeeded(String)
        case failed(FCError, retryFromBootloader: Bool, manualCommand: String?)
        case cancelled
    }

    struct PendingPrompt: Identifiable {
        let id = UUID()
        let prompt: WorkflowPrompt
        let continuation: CheckedContinuation<Bool, Never>
    }

    let id = UUID()
    let kind: Kind
    var steps: [StepState]
    var phase: Phase
    var warnings: [String] = []
    var pendingPrompt: PendingPrompt?
    var manualGuide: ManualEntryKind?
    var manualGuideFamily: String?
    var writeInProgress = false
    var task: Task<Void, Never>?
    /// Called once when the operation succeeds, fails or is cancelled.
    var onFinish: (() -> Void)?
    var resultSnapshot: Snapshot?
    var rejectedSettings: [String] = []
    /// Snapshot being restored (for Retry).
    var snapshot: Snapshot?

    // Snapshot options entered before starting.
    var label = ""
    var notes = ""
    /// Snapshot taken in DFU mode: whole flash (firmware + settings). Otherwise settings only.
    var isFullSnapshot = false
    /// User folder the backup is saved into (nil = directly in the library).
    var group: String?
    /// Firmware-only restore: the board's own settings are put back after writing.
    var keepsSettings = false
    /// Safety backup checkbox in the restore confirmation (prefilled from Settings).
    var wantsSafetyBackup = false

    init(kind: Kind, steps: [WorkflowStep], startImmediately: Bool = true) {
        self.kind = kind
        self.steps = steps.map { StepState(step: $0) }
        self.phase = startImmediately ? .running : .configuring
    }

    var isFinished: Bool {
        switch phase {
        case .succeeded, .failed, .cancelled: true
        default: false
        }
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    var currentStep: StepState? { steps.first { $0.status == .running } }

    /// Event sink for workflows: forwards to the main queue in order.
    nonisolated func eventHandler() -> EventHandler {
        { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(event) }
            }
        }
    }

    nonisolated func promptHandler() -> PromptHandler {
        { [weak self] prompt in
            guard let self else { return false }
            return await self.ask(prompt)
        }
    }

    func ask(_ prompt: WorkflowPrompt) async -> Bool {
        await withCheckedContinuation { continuation in
            pendingPrompt = PendingPrompt(prompt: prompt, continuation: continuation)
        }
    }

    func answer(_ value: Bool) {
        guard let pending = pendingPrompt else { return }
        pendingPrompt = nil
        pending.continuation.resume(returning: value)
    }

    func handle(_ event: WorkflowEvent) {
        switch event {
        case .started(let step, let detail):
            ensureStep(step)
            update(step) { $0.status = .running; $0.detail = detail; $0.progress = nil }
        case .progress(let step, let value):
            update(step) { $0.progress = value }
        case .finished(let step, let detail):
            ensureStep(step)
            update(step) { $0.status = .done; if let detail { $0.detail = detail }; $0.progress = nil }
            if step == .detectBootloader { manualGuide = nil }
        case .skipped(let step, let reason):
            ensureStep(step)
            update(step) { $0.status = .skipped; $0.detail = reason; $0.progress = nil }
        case .warning(let text):
            warnings.append(text)
        case .waitingForManualBootloader(let kind, let family):
            manualGuide = kind
            manualGuideFamily = family
        case .bootloaderDetected:
            manualGuide = nil
        case .writeStarted:
            writeInProgress = true
        case .writeFinished:
            writeInProgress = false
        }
    }

    func fail(_ error: FCError, retryFromBootloader: Bool = false, manualCommand: String? = nil) {
        if let index = steps.firstIndex(where: { $0.status == .running }) {
            steps[index].status = .failed
            steps[index].progress = nil
        }
        manualGuide = nil
        answer(false)
        phase = error.kind == .cancelled ? .cancelled : .failed(error, retryFromBootloader: retryFromBootloader, manualCommand: manualCommand)
        onFinish?()
    }

    func succeed(_ message: String) {
        manualGuide = nil
        phase = .succeeded(message)
        onFinish?()
    }

    func cancel() {
        task?.cancel()
        answer(false)
    }

    private func ensureStep(_ step: WorkflowStep) {
        if !steps.contains(where: { $0.step == step }) { steps.append(StepState(step: step)) }
    }

    private func update(_ step: WorkflowStep, _ change: (inout StepState) -> Void) {
        guard let index = steps.firstIndex(where: { $0.step == step }) else { return }
        change(&steps[index])
    }
}
