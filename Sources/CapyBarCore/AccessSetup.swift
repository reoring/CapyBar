/// The grant comes from macOS. The phase belongs to the current panel, so removing
/// the last entry in Settings needn't change the instructions under the user's hand.
public struct AccessSetup {
    public enum Phase {
        case idle, waiting, clearing, failed
    }

    public enum Action {
        case none, prompt, openSettings, registerAndOpenSettings
    }

    public let manual: Bool
    public private(set) var grant: AccessibilityTrust.Grant
    public private(set) var phase: Phase = .idle
    private var didPrompt = false

    public init(manual: Bool, grant: AccessibilityTrust.Grant) {
        self.manual = manual
        self.grant = grant
    }

    public var needsPrompt: Bool { !manual && !didPrompt && grant == .none }
    public var isPinned: Bool { phase == .waiting || phase == .clearing }
    public var showsCleanup: Bool { grant == .someApps || phase == .clearing }

    public mutating func update(_ grant: AccessibilityTrust.Grant) {
        self.grant = grant
        if grant == .allApps {
            stop()
        } else if grant == .someApps && phase == .waiting {
            phase = .clearing
        }
    }

    /// The caller refreshes the grant before each click, including Set Up Again.
    /// Only a click can restart registration after the list has been cleared.
    public mutating func advance() -> Action {
        guard grant != .allApps else { return .none }
        if needsPrompt {
            didPrompt = true
            return .prompt
        }
        guard manual else {
            phase = .idle
            return .openSettings
        }
        if grant == .someApps {
            phase = .clearing
            return .openSettings
        }
        phase = .waiting
        return .registerAndOpenSettings
    }

    public mutating func openingFailed() {
        phase = .failed
    }

    public mutating func stop() {
        phase = .idle
    }
}
