import Foundation
import MuseMacControlPlatform

public enum OnboardingStep: Int, Sendable, Equatable, CaseIterable {
    case welcome = 1
    case signIn
    case permissions
    case ready
}

public struct OnboardingStateMachine: Sendable, Equatable {
    public var step: OnboardingStep
    public var hasCredentials: Bool
    public var replacingAccount: Bool

    public init(hasCredentials: Bool, screenRecording: Bool, accessibility: Bool) {
        self.hasCredentials = hasCredentials
        self.replacingAccount = false
        if !hasCredentials {
            step = .welcome
        } else if !screenRecording || !accessibility {
            step = .permissions
        } else {
            step = .ready
        }
    }

    public static func shouldAutoOpen(hasCredentials: Bool, screenRecording: Bool, accessibility: Bool) -> Bool {
        !hasCredentials || !screenRecording || !accessibility
    }

    public var showsSignedInBanner: Bool {
        hasCredentials && !replacingAccount && step == .signIn
    }

    public mutating func advance() {
        switch step {
        case .welcome:
            step = .signIn
        case .signIn:
            step = .permissions
        case .permissions:
            step = .ready
        case .ready:
            break
        }
    }

    public mutating func back() {
        switch step {
        case .welcome:
            break
        case .signIn:
            step = .welcome
        case .permissions:
            step = .signIn
        case .ready:
            step = .permissions
        }
    }

    public mutating func showAnotherAccount() {
        replacingAccount = true
        step = .signIn
    }

    public mutating func continueSignedIn() {
        replacingAccount = false
        step = .permissions
    }

    public mutating func noteClearedCredentials() {
        hasCredentials = false
        replacingAccount = true
        step = .signIn
    }

    public mutating func noteCredentialsSaved() {
        hasCredentials = true
        replacingAccount = false
    }
}

public enum ConnectionCheck {
    public static func summary(hasCredentials: Bool, status: Int?, virtualMachines: Int) -> String {
        guard hasCredentials else { return "Credentials are missing." }
        if status == 401 { return "The device token was rejected." }
        if virtualMachines <= 0 { return "No virtual machines were returned." }
        return "Found \(virtualMachines) virtual machine(s)."
    }
}
