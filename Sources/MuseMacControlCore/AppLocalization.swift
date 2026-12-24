import Foundation

public enum AppLanguage: String, Sendable, Equatable, CaseIterable {
    case system
    case english
    case italian
}

public enum ResolvedLanguage: String, Sendable, Equatable {
    case english
    case italian
}

public enum PreviewLanguage: String, Sendable, Equatable {
    case english = "en"
    case italian = "it"
    case system
}

/// User-facing copy. Every case must exist in both English and Italian tables.
public enum LocalizationKey: String, Sendable, Equatable, CaseIterable {
    case appName
    case setup
    case setupWindowTitle
    case language
    case languageAuto
    case languageEnglish
    case languageItalian
    case languageSystem
    case stepOf
    case welcome
    case signIn
    case permissions
    case ready
    case nativeControl
    case nativeControlBody
    case keychainOnly
    case keychainOnlyBody
    case instantKillSwitch
    case instantKillSwitchBody
    case alreadySignedIn
    case deviceTokenPresent
    case deviceTokenAbsent
    case sdkTokenPresent
    case sdkTokenAbsent
    case signInAnotherAccount
    case clearCredentials
    case emailOrPhone
    case emailPlaceholder
    case region
    case regionOptional
    case sendCode
    case confirmCode
    case confirm
    case verificationCode
    case sixDigitCode
    case gadgetSDKToken
    case nodeID
    case mintAndSave
    case importJSON
    case twoFactorCode
    case code
    case openSystemSettings
    case recheckPermissions
    case checkTokenThenConnect
    case testConnection
    case startAtLogin
    case back
    case continueAction
    case finishAndConnect
    case previewOnly
    case enterEmailOrPhone
    case verificationCodeSent
    case twoFactorCodeSent
    case signInBeforeMint
    case deviceTokenSaved
    case chooseJSON
    case importOptionalFields
    case importFailed
    case credentialsCleared
    case credentialsCouldNotClear
    case launchAtLoginFailed
    case signedInMint
    case chooseAccount
    case twoFactorRequired
    case checkpointRequired
    case registrationIncomplete
    case additionalStepRequired
    case signInFailed
    case credentialsMissing
    case tokenRejected
    case noVirtualMachines
    case foundVirtualMachines
    case screenRecording
    case accessibility
    case automation
    case requiredVisual
    case requiredInput
    case optionalAutomation
    case granted
    case missing
    case actionNeeded
    case onDemand
    case connected
    case connecting
    case reconnecting
    case disconnected
    case paused
    case credentialsMissingBadge
    case killSwitch
    case killSwitchActive
    case status
    case commands
    case ptySessions
    case capabilities
    case uptime
    case active
    case commandsExposed
    case telemetry
    case avgExec
    case avgGap
    case reconnect
    case connect
    case disconnect
    case pause
    case resume
    case signOut
    case signOutMessage
    case chooseFactor
    case accountActionFailed
    case connectionCheckFailed
    case tryAgain
    case closePanel
    case missingWhatsApp
    case forwardingHint
    case connectingAccount
    case telegramFailed
    case invalidCode
    case configError
    case recheck
    case openSetup
    case recentActivity
    case clear
    case noActivity
    case state
    case vm
    case none
    case openScreenRecordingSettings
    case openAccessibilitySettings
    case openAutomationSettings
    case importCredentials
    case launchAtLogin
    case openControlPanel
    case openSetupMenu
    case quit
    case closeWindow
    case editMenu
    case undoEdit
    case redoEdit
    case cutText
    case pasteText
    case selectAllText
    case adminReview
    case adminAuthenticate
    case pairFailed
    case ok
    case credentials
    case messaging
    case overview
    case enableMessaging
    case messagingDisabledHint
    case messagingKillSwitchNotice
    case runtimeHealth
    case installDependenciesHint
    case whatsappRuntime
    case telegramRuntime
    case mediaEngine
    case installed
    case notInstalled
    case messagingAccounts
    case addWhatsAppAccount
    case addTelegramAccount
    case messagingStart
    case messagingStop
    case messagingPair
    case messagingRemove
    case workerRunning
    case workerStarting
    case workerPairing
    case workerStopped
    case workerError
    case accountID
    case accountLabel
    case phoneNumber
    case phoneOptional
    case telegramAPIID
    case telegramAPIHash
    case pairingCode
    case scanWhatsAppQR
    case telegramSendCode
    case telegramEnterOTP
    case telegramPassword
    case telegramLoginComplete
    case noMessagingAccounts
    case messagingActiveAccounts
    case cancel
    case whatsapp
    case telegram
    case dependenciesMissing
    case connectWhatsApp
    case connectTelegram
    case messagingEmptyBody
    case accountName
    case whatsAppLinkMethod
    case whatsAppQRRecommended
    case whatsAppEightCharCode
    case phoneFormatHint
    case whatsAppLinkedDevicesNote
    case nextGenerateQR
    case nextGetEightCharCode
    case whatsAppLinkTitle
    case whatsAppInstrOpen
    case whatsAppInstrLinkedDevices
    case whatsAppInstrScanQR
    case whatsAppInstrEnterCode
    case waitingPhoneConfirm
    case retryRegenerate
    case copyCode
    case codeCopied
    case whatsAppConnectedTitle
    case whatsAppConnectedBody
    case done
    case telegramSetupTitle
    case telegramAPIStepOpen
    case telegramAPIStepSignIn
    case telegramAPIStepCopy
    case openMyTelegram
    case reuseSavedAPI
    case apiIDInvalid
    case apiHashInvalid
    case phoneMustStartPlus
    case accountNameRequired
    case sendVerificationCode
    case telegramOTPInstruction
    case verifyCode
    case telegramPasswordInstruction
    case telegramPasswordHint
    case verifyPassword
    case telegramConnectedTitle
    case telegramConnectedBody
    case messagingRelink
    case removeAccountTitle
    case removeAccountMessage
    case phoneRequired
    case museRoutingTitle
    case museRoutingMainChat
    case museRoutingMainChatHint
    case museRoutingAccountSubchat
    case museRoutingAccountSubchatHint
    case museRoutingContactSubchat
    case museRoutingContactSubchatHint
    case museSubchatName
    case museSubchatNameHint
    case museForwardToMuse
    case museForwardingOff
    case museRoutingBadgeMain
    case museRoutingBadgeAccount
    case museRoutingBadgeContact
    case museRoutingChange
    case checkForUpdates
    case updateAvailableMenu
    case updates
    case currentVersion
    case lastChecked
    case neverChecked
    case autoCheckUpdates
    case updateAvailableBanner
    case viewDetails
    case updateAction
    case updateAndRestart
    case openOnGitHub
    case newVersion
    case installedVersion
    case releaseNotes
    case downloadingUpdate
    case verifyingUpdate
    case installingUpdate
    case updateUpToDate
    case checkingForUpdates
    case adHocPermissionNote
    case updateProgress
    case updateLater
}

public final class AppLocalization: @unchecked Sendable {
    public static let shared = AppLocalization()
    public static let defaultsKey = "io.musemaccontrol.language"
    public static let didChangeNotification = Notification.Name("io.musemaccontrol.languageDidChange")

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let preferredLanguages: @Sendable () -> [String]
    private var languageValue: AppLanguage
    private var previewOverride: ResolvedLanguage?

    public init(
        defaults: UserDefaults = .standard,
        preferredLanguages: @escaping @Sendable () -> [String] = { Locale.preferredLanguages }
    ) {
        self.defaults = defaults
        self.preferredLanguages = preferredLanguages
        if let raw = defaults.string(forKey: Self.defaultsKey), let stored = AppLanguage(rawValue: raw) {
            languageValue = stored
        } else {
            languageValue = .system
        }
    }

    public var language: AppLanguage {
        lock.lock()
        defer { lock.unlock() }
        return languageValue
    }

    public func setLanguage(_ language: AppLanguage) {
        lock.lock()
        languageValue = language
        defaults.set(language.rawValue, forKey: Self.defaultsKey)
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func resolvedLanguage() -> ResolvedLanguage {
        lock.lock()
        let override = previewOverride
        let language = languageValue
        lock.unlock()
        if let override { return override }
        switch language {
        case .english: return .english
        case .italian: return .italian
        case .system: return Self.detect(from: preferredLanguages())
        }
    }

    public static func detect(from languages: [String]) -> ResolvedLanguage {
        let first = languages.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if first.hasPrefix("it") { return .italian }
        return .english
    }

    public func string(_ key: LocalizationKey) -> String {
        string(key, language: resolvedLanguage())
    }

    public func string(_ key: LocalizationKey, language: ResolvedLanguage) -> String {
        let table = language == .italian ? Self.italian : Self.english
        return table[key] ?? ""
    }

    public func format(_ key: LocalizationKey, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }

    /// Preview and screenshot runs override the resolved language without writing UserDefaults.
    public func applyPreviewLanguage(_ language: PreviewLanguage?) {
        guard let language else { return }
        lock.lock()
        switch language {
        case .english: previewOverride = .english
        case .italian: previewOverride = .italian
        case .system: previewOverride = nil
        }
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public static func catalog(for language: ResolvedLanguage) -> [LocalizationKey: String] {
        language == .italian ? italian : english
    }

    private static let english: [LocalizationKey: String] = [
        .appName: "MuseMacControl",
        .setup: "Setup",
        .setupWindowTitle: "MuseMacControl Setup",
        .language: "Language",
        .languageAuto: "Auto",
        .languageEnglish: "English",
        .languageItalian: "Italiano",
        .languageSystem: "System",
        .stepOf: "Step %d of %d",
        .welcome: "Welcome",
        .signIn: "Muse Sign-In",
        .permissions: "macOS Permissions",
        .ready: "Connect & Ready",
        .nativeControl: "Native control",
        .nativeControlBody: "ScreenCaptureKit, Accessibility, CGEvent, and persistent PTY sessions on this Mac.",
        .keychainOnly: "Keychain only",
        .keychainOnlyBody: "Device tokens stay in the Keychain. Logs and status show present or absent, never the secret.",
        .instantKillSwitch: "Instant kill switch",
        .instantKillSwitchBody: "One toggle disconnects the link and closes open terminal sessions.",
        .alreadySignedIn: "Already Signed In",
        .deviceTokenPresent: "Device token present",
        .deviceTokenAbsent: "Device token absent",
        .sdkTokenPresent: "SDK token present",
        .sdkTokenAbsent: "SDK token absent",
        .signInAnotherAccount: "Sign In with Another Account",
        .clearCredentials: "Clear Credentials",
        .emailOrPhone: "Email or phone",
        .emailPlaceholder: "name@example.com",
        .region: "Region",
        .regionOptional: "Region (optional)",
        .sendCode: "Send Code",
        .confirmCode: "Confirm Code",
        .confirm: "Confirm",
        .verificationCode: "Verification code",
        .sixDigitCode: "6-digit code",
        .gadgetSDKToken: "Gadget SDK token",
        .nodeID: "Node ID",
        .mintAndSave: "Mint & Save to Keychain",
        .importJSON: "Import from muse-auth JSON…",
        .twoFactorCode: "Two-factor code",
        .code: "Code",
        .openSystemSettings: "Open System Settings",
        .recheckPermissions: "Re-check Permissions",
        .checkTokenThenConnect: "Check the device token, then connect.",
        .testConnection: "Test Connection",
        .startAtLogin: "Start at Login",
        .back: "Back",
        .continueAction: "Continue",
        .finishAndConnect: "Finish & Connect",
        .previewOnly: "Preview only. No network and no Keychain.",
        .enterEmailOrPhone: "Enter an email address or phone number.",
        .verificationCodeSent: "Verification code sent.",
        .twoFactorCodeSent: "Two-factor code sent.",
        .signInBeforeMint: "Sign in before minting a device token.",
        .deviceTokenSaved: "Device token saved to the Keychain.",
        .chooseJSON: "Choose a muse-auth state JSON file",
        .importOptionalFields: "Imported. Optional fields missing — %@.",
        .importFailed: "Could not import credentials. Check the JSON file and device tokens.",
        .credentialsCleared: "Credentials cleared.",
        .credentialsCouldNotClear: "Credentials could not be cleared.",
        .launchAtLoginFailed: "Launch at login could not be updated.",
        .signedInMint: "Signed in. Mint a device token to finish.",
        .chooseAccount: "Choose an account.",
        .twoFactorRequired: "Two-factor authentication is required.",
        .checkpointRequired: "Checkpoint required. Finish that step in the Muse app. Nothing was saved.",
        .registrationIncomplete: "Registration is incomplete. Finish it in the Muse app. Nothing was saved.",
        .additionalStepRequired: "An additional sign-in step is required. Nothing was saved.",
        .signInFailed: "Sign-in failed.",
        .credentialsMissing: "Credentials are missing.",
        .tokenRejected: "The device token was rejected.",
        .noVirtualMachines: "No virtual machines were returned.",
        .foundVirtualMachines: "Found %d virtual machine(s).",
        .screenRecording: "Screen Recording",
        .accessibility: "Accessibility",
        .automation: "Automation",
        .requiredVisual: "Required for visual control",
        .requiredInput: "Required for input and UI inspection",
        .optionalAutomation: "Optional. macOS asks when needed.",
        .granted: "Granted",
        .missing: "missing",
        .actionNeeded: "Action Needed",
        .onDemand: "On Demand",
        .connected: "Connected",
        .connecting: "Connecting",
        .reconnecting: "Reconnecting",
        .disconnected: "Disconnected",
        .paused: "Paused",
        .credentialsMissingBadge: "Credentials Missing",
        .killSwitch: "Kill Switch",
        .killSwitchActive: "Kill switch",
        .status: "Status",
        .commands: "Commands",
        .ptySessions: "PTY Sessions",
        .capabilities: "Capabilities",
        .uptime: "Uptime",
        .active: "Active",
        .commandsExposed: "Commands exposed",
        .telemetry: "Telemetry",
        .avgExec: "Avg exec",
        .avgGap: "Avg gap",
        .reconnect: "Reconnect",
        .connect: "Connect",
        .disconnect: "Disconnect",
        .pause: "Pause",
        .resume: "Resume",
        .signOut: "Sign Out of Muse…",
        .signOutMessage: "This disconnects Muse and removes its saved sign-in credentials from this Mac. WhatsApp and Telegram accounts are unchanged.",
        .chooseFactor: "Verification method",
        .accountActionFailed: "Could not update the account. Check its settings and try again.",
        .connectionCheckFailed: "Connection check failed. Check your network and try again.",
        .tryAgain: "Try Again",
        .closePanel: "Close",
        .missingWhatsApp: "WhatsApp is unavailable. Use the complete MuseMacControl app with its WhatsApp helper.",
        .forwardingHint: "Enable forwarding to share incoming messages with Muse.",
        .connectingAccount: "Linking account…",
        .telegramFailed: "Could not complete Telegram sign-in. Check your details and try again.",
        .invalidCode: "Enter the verification code.",
        .configError: "Could not save your settings. Try again.",
        .recheck: "Refresh",
        .openSetup: "Open Setup",
        .recentActivity: "Recent Activity",
        .clear: "Clear",
        .noActivity: "No activity yet.",
        .state: "State",
        .vm: "VM",
        .none: "none",
        .openScreenRecordingSettings: "Open Screen Recording Settings",
        .openAccessibilitySettings: "Open Accessibility Settings",
        .openAutomationSettings: "Open Automation Settings",
        .importCredentials: "Import muse-auth credentials...",
        .launchAtLogin: "Launch at login",
        .openControlPanel: "Open Control Panel…",
        .openSetupMenu: "Open Setup / Onboarding…",
        .quit: "Quit MuseMacControl",
        .closeWindow: "Close Window",
        .editMenu: "Edit",
        .undoEdit: "Undo",
        .redoEdit: "Redo",
        .cutText: "Cut",
        .pasteText: "Paste",
        .selectAllText: "Select All",
        .adminReview: "Muse asks you to run this command as root on the Mac. Its output will be returned to Muse. Continue only if you understand the entire command.",
        .adminAuthenticate: "Review and authenticate",
        .pairFailed: "Link failed. Please try again.",
        .ok: "OK",
        .credentials: "Credentials",
        .messaging: "Messaging",
        .overview: "Overview",
        .enableMessaging: "Enable Messaging",
        .messagingDisabledHint: "Enable messaging to link and start accounts.",
        .messagingKillSwitchNotice: "The Kill Switch is on. Turn it off in Overview to start or link accounts.",
        .runtimeHealth: "Native engines",
        .installDependenciesHint: "Incoming messages are shared with Muse only for accounts with forwarding on.",
        .whatsappRuntime: "WhatsApp",
        .telegramRuntime: "Telegram",
        .mediaEngine: "Media AI",
        .installed: "Installed",
        .notInstalled: "Not installed",
        .messagingAccounts: "Accounts",
        .addWhatsAppAccount: "Add WhatsApp",
        .addTelegramAccount: "Add Telegram",
        .messagingStart: "Start",
        .messagingStop: "Stop",
        .messagingPair: "Re-link",
        .messagingRemove: "Remove",
        .workerRunning: "Running",
        .workerStarting: "Starting",
        .workerPairing: "Pairing",
        .workerStopped: "Stopped",
        .workerError: "Error",
        .accountID: "Account ID",
        .accountLabel: "Account name",
        .phoneNumber: "Phone number",
        .phoneOptional: "Phone number",
        .telegramAPIID: "API ID",
        .telegramAPIHash: "API Hash",
        .pairingCode: "Pairing code",
        .scanWhatsAppQR: "Scan this QR code with WhatsApp on your phone.",
        .telegramSendCode: "Send Verification Code",
        .telegramEnterOTP: "Verification code",
        .telegramPassword: "Two-step verification password",
        .telegramLoginComplete: "Telegram login complete.",
        .noMessagingAccounts: "No messaging accounts yet.",
        .messagingActiveAccounts: "Messaging accounts enabled: %d",
        .cancel: "Cancel",
        .whatsapp: "WhatsApp",
        .telegram: "Telegram",
        .dependenciesMissing: "A native messaging engine is not ready.",
        .connectWhatsApp: "+ Connect WhatsApp",
        .connectTelegram: "+ Connect Telegram",
        .messagingEmptyBody: "Link WhatsApp using a QR code or a pairing code. Telegram requires a phone number and API credentials.",
        .accountName: "Account name",
        .whatsAppLinkMethod: "How do you want to link this phone?",
        .whatsAppQRRecommended: "QR Code (Recommended)",
        .whatsAppEightCharCode: "8-Character Code",
        .phoneFormatHint: "Use the international format, for example +39 333 1234567.",
        .whatsAppLinkedDevicesNote: "Use Linked Devices in WhatsApp on your phone.",
        .nextGenerateQR: "Next: Generate QR",
        .nextGetEightCharCode: "Next: Get 8-Character Code",
        .whatsAppLinkTitle: "Link your phone",
        .whatsAppInstrOpen: "Open WhatsApp on your phone.",
        .whatsAppInstrLinkedDevices: "Go to Settings, then Linked Devices, then Link a Device.",
        .whatsAppInstrScanQR: "Scan this QR code.",
        .whatsAppInstrEnterCode: "Tap Link with phone number instead and enter the 8-character code.",
        .waitingPhoneConfirm: "Waiting for phone confirmation...",
        .retryRegenerate: "Retry / Regenerate",
        .copyCode: "Copy",
        .codeCopied: "Copied",
        .whatsAppConnectedTitle: "WhatsApp is connected",
        .whatsAppConnectedBody: "%@ is linked and ready on this Mac.",
        .done: "Done",
        .telegramSetupTitle: "Account and Telegram API credentials",
        .telegramAPIStepOpen: "Click Open my.telegram.org.",
        .telegramAPIStepSignIn: "Sign in with your Telegram phone number and open API development tools.",
        .telegramAPIStepCopy: "Copy App api_id (numbers only) and App api_hash (32 hex characters) below. They are stored only in your macOS Keychain.",
        .openMyTelegram: "Open my.telegram.org",
        .reuseSavedAPI: "Reuse saved API credentials",
        .apiIDInvalid: "API ID must be numbers only.",
        .apiHashInvalid: "API Hash must be 32 hexadecimal characters.",
        .phoneMustStartPlus: "Phone number must start with + and the country code.",
        .accountNameRequired: "Enter an account name.",
        .sendVerificationCode: "Send Verification Code",
        .telegramOTPInstruction: "Enter the code sent to your Telegram app from the official Telegram chat.",
        .verifyCode: "Verify Code",
        .telegramPasswordInstruction: "This account has two-step verification. Enter the password.",
        .telegramPasswordHint: "Hint: %@",
        .verifyPassword: "Verify Password",
        .telegramConnectedTitle: "Telegram is connected",
        .telegramConnectedBody: "%@ is linked and ready on this Mac.",
        .messagingRelink: "Re-link",
        .removeAccountTitle: "Remove this account?",
        .removeAccountMessage: "Remove “%@” from MuseMacControl? The local archive stays on this Mac.",
        .phoneRequired: "Enter the phone number for this WhatsApp account.",
        .museRoutingTitle: "Where to route messages in Muse",
        .museRoutingMainChat: "Main chat",
        .museRoutingMainChatHint: "Incoming messages go to your main Muse conversation.",
        .museRoutingAccountSubchat: "One chat per account",
        .museRoutingAccountSubchatHint: "All messages from this account go to one Muse sub-chat.",
        .museRoutingContactSubchat: "One chat per contact or group",
        .museRoutingContactSubchatHint: "Each WhatsApp or Telegram chat gets its own Muse sub-chat.",
        .museSubchatName: "Sub-chat name (optional)",
        .museSubchatNameHint: "Leave empty to use a name based on this account.",
        .museForwardToMuse: "Forward incoming messages to Muse",
        .museForwardingOff: "Forwarding off",
        .museRoutingBadgeMain: "Main chat",
        .museRoutingBadgeAccount: "Sub-chat: %@",
        .museRoutingBadgeContact: "Per-contact sub-chat",
        .museRoutingChange: "Route in Muse",
        .checkForUpdates: "Check for Updates…",
        .updateAvailableMenu: "Update Available (v%@)…",
        .updates: "Updates",
        .currentVersion: "Current version",
        .lastChecked: "Last check",
        .neverChecked: "Never",
        .autoCheckUpdates: "Check automatically",
        .updateAvailableBanner: "Update available: v%@",
        .viewDetails: "View Details",
        .updateAction: "Update",
        .updateAndRestart: "Update and Restart",
        .openOnGitHub: "Open on GitHub",
        .newVersion: "New version",
        .installedVersion: "Installed version",
        .releaseNotes: "Release notes",
        .downloadingUpdate: "Downloading update…",
        .verifyingUpdate: "Verifying update…",
        .installingUpdate: "Installing update…",
        .updateUpToDate: "MuseMacControl is up to date.",
        .checkingForUpdates: "Checking for updates…",
        .adHocPermissionNote: "Ad-hoc signed public builds may ask macOS to re-confirm Screen Recording and Accessibility after updating.",
        .updateProgress: "Progress",
        .updateLater: "Later",
    ]

    private static let italian: [LocalizationKey: String] = [
        .appName: "MuseMacControl",
        .setup: "Configurazione",
        .setupWindowTitle: "Configurazione MuseMacControl",
        .language: "Lingua",
        .languageAuto: "Auto",
        .languageEnglish: "English",
        .languageItalian: "Italiano",
        .languageSystem: "Sistema",
        .stepOf: "Passo %d di %d",
        .welcome: "Benvenuto",
        .signIn: "Accesso a Muse",
        .permissions: "Autorizzazioni macOS",
        .ready: "Connessione e avvio",
        .nativeControl: "Controllo nativo",
        .nativeControlBody: "ScreenCaptureKit, Accessibilità, CGEvent e sessioni PTY persistenti su questo Mac.",
        .keychainOnly: "Solo Portachiavi",
        .keychainOnlyBody: "I token del dispositivo restano nel Portachiavi. Log e stato mostrano presente o assente, mai il segreto.",
        .instantKillSwitch: "Blocco immediato",
        .instantKillSwitchBody: "Un interruttore disconnette il collegamento e chiude le sessioni terminale aperte.",
        .alreadySignedIn: "Accesso già effettuato",
        .deviceTokenPresent: "Token dispositivo presente",
        .deviceTokenAbsent: "Token dispositivo assente",
        .sdkTokenPresent: "Token SDK presente",
        .sdkTokenAbsent: "Token SDK assente",
        .signInAnotherAccount: "Accedi con un altro account",
        .clearCredentials: "Cancella credenziali",
        .emailOrPhone: "Email o telefono",
        .emailPlaceholder: "nome@example.com",
        .region: "Regione",
        .regionOptional: "Regione (facoltativa)",
        .sendCode: "Invia codice",
        .confirmCode: "Conferma codice",
        .confirm: "Conferma",
        .verificationCode: "Codice di verifica",
        .sixDigitCode: "Codice a 6 cifre",
        .gadgetSDKToken: "Token SDK gadget",
        .nodeID: "ID nodo",
        .mintAndSave: "Crea e salva nel Portachiavi",
        .importJSON: "Importa da JSON muse-auth…",
        .twoFactorCode: "Codice a due fattori",
        .code: "Codice",
        .openSystemSettings: "Apri Impostazioni di Sistema",
        .recheckPermissions: "Ricontrolla autorizzazioni",
        .checkTokenThenConnect: "Controlla il token del dispositivo, poi connettiti.",
        .testConnection: "Prova connessione",
        .startAtLogin: "Avvia al login",
        .back: "Indietro",
        .continueAction: "Continua",
        .finishAndConnect: "Termina e connetti",
        .previewOnly: "Solo anteprima. Nessuna rete e nessun Portachiavi.",
        .enterEmailOrPhone: "Inserisci un indirizzo email o un numero di telefono.",
        .verificationCodeSent: "Codice di verifica inviato.",
        .twoFactorCodeSent: "Codice a due fattori inviato.",
        .signInBeforeMint: "Accedi prima di creare un token dispositivo.",
        .deviceTokenSaved: "Token dispositivo salvato nel Portachiavi.",
        .chooseJSON: "Scegli un file JSON di stato muse-auth",
        .importOptionalFields: "Importazione riuscita. Campi facoltativi mancanti — %@.",
        .importFailed: "Importazione non riuscita. Controlla il file JSON e i token del dispositivo.",
        .credentialsCleared: "Credenziali cancellate.",
        .credentialsCouldNotClear: "Impossibile cancellare le credenziali.",
        .launchAtLoginFailed: "Impossibile aggiornare l'avvio al login.",
        .signedInMint: "Accesso effettuato. Crea un token dispositivo per terminare.",
        .chooseAccount: "Scegli un account.",
        .twoFactorRequired: "È richiesta l'autenticazione a due fattori.",
        .checkpointRequired: "Checkpoint richiesto. Completa quel passaggio nell'app Muse. Non è stato salvato nulla.",
        .registrationIncomplete: "La registrazione è incompleta. Completala nell'app Muse. Non è stato salvato nulla.",
        .additionalStepRequired: "È richiesto un ulteriore passaggio di accesso. Non è stato salvato nulla.",
        .signInFailed: "Accesso non riuscito.",
        .credentialsMissing: "Credenziali mancanti.",
        .tokenRejected: "Il token del dispositivo è stato rifiutato.",
        .noVirtualMachines: "Nessuna macchina virtuale restituita.",
        .foundVirtualMachines: "Macchine virtuali trovate: %d.",
        .screenRecording: "Registrazione schermo",
        .accessibility: "Accessibilità",
        .automation: "Automazione",
        .requiredVisual: "Necessaria per il controllo visivo",
        .requiredInput: "Necessaria per input e ispezione dell'interfaccia",
        .optionalAutomation: "Facoltativa. macOS la richiede quando serve.",
        .granted: "Concessa",
        .missing: "mancante",
        .actionNeeded: "Azione richiesta",
        .onDemand: "Su richiesta",
        .connected: "Connesso",
        .connecting: "Connessione",
        .reconnecting: "Riconnessione",
        .disconnected: "Disconnesso",
        .paused: "In pausa",
        .credentialsMissingBadge: "Credenziali mancanti",
        .killSwitch: "Blocco di emergenza",
        .killSwitchActive: "Blocco di emergenza",
        .status: "Stato",
        .commands: "Comandi",
        .ptySessions: "Sessioni PTY",
        .capabilities: "Funzionalità",
        .uptime: "Tempo di attività",
        .active: "Attive",
        .commandsExposed: "Comandi esposti",
        .telemetry: "Telemetria",
        .avgExec: "Esec. media",
        .avgGap: "Intervallo medio",
        .reconnect: "Riconnetti",
        .connect: "Connetti",
        .disconnect: "Disconnetti",
        .pause: "Pausa",
        .resume: "Riprendi",
        .signOut: "Esci dall’account Muse…",
        .signOutMessage: "Muse verrà disconnessa e le sue credenziali verranno rimosse da questo Mac. Gli account WhatsApp e Telegram resteranno invariati.",
        .chooseFactor: "Metodo di verifica",
        .accountActionFailed: "Impossibile aggiornare l’account. Verifica le impostazioni e riprova.",
        .connectionCheckFailed: "Verifica della connessione non riuscita. Controlla la rete e riprova.",
        .tryAgain: "Riprova",
        .closePanel: "Chiudi",
        .missingWhatsApp: "WhatsApp non disponibile. Usa la versione completa di MuseMacControl con il componente WhatsApp.",
        .forwardingHint: "Attiva l’inoltro per condividere i messaggi in arrivo con Muse.",
        .connectingAccount: "Collegamento in corso…",
        .telegramFailed: "Accesso a Telegram non riuscito. Verifica i dati e riprova.",
        .invalidCode: "Inserisci il codice di verifica.",
        .configError: "Impossibile salvare le impostazioni. Riprova.",
        .recheck: "Aggiorna",
        .openSetup: "Apri configurazione",
        .recentActivity: "Attività recente",
        .clear: "Svuota",
        .noActivity: "Nessuna attività.",
        .state: "Stato",
        .vm: "VM",
        .none: "nessuna",
        .openScreenRecordingSettings: "Apri impostazioni Registrazione schermo",
        .openAccessibilitySettings: "Apri impostazioni Accessibilità",
        .openAutomationSettings: "Apri impostazioni Automazione",
        .importCredentials: "Importa credenziali muse-auth...",
        .launchAtLogin: "Avvia al login",
        .openControlPanel: "Apri pannello di controllo…",
        .openSetupMenu: "Apri configurazione…",
        .quit: "Esci da MuseMacControl",
        .closeWindow: "Chiudi finestra",
        .editMenu: "Modifica",
        .undoEdit: "Annulla",
        .redoEdit: "Ripristina",
        .cutText: "Taglia",
        .pasteText: "Incolla",
        .selectAllText: "Seleziona tutto",
        .adminReview: "Muse ti chiede di eseguire questo comando come root sul Mac. Muse riceverà il risultato. Continua solo se comprendi tutto il comando.",
        .adminAuthenticate: "Procedi con autenticazione",
        .pairFailed: "Collegamento non riuscito. Riprova.",
        .ok: "OK",
        .credentials: "Credenziali",
        .messaging: "Messaggi",
        .overview: "Panoramica",
        .enableMessaging: "Abilita messaggi",
        .messagingDisabledHint: "Attiva Messaggi per collegare e avviare gli account.",
        .messagingKillSwitchNotice: "Il blocco di emergenza è attivo. Disattivalo in Panoramica per avviare o collegare gli account.",
        .runtimeHealth: "Motori nativi",
        .installDependenciesHint: "Solo gli account con inoltro attivo condividono i messaggi in arrivo con Muse.",
        .whatsappRuntime: "WhatsApp",
        .telegramRuntime: "Telegram",
        .mediaEngine: "Media AI",
        .installed: "Installato",
        .notInstalled: "Non installato",
        .messagingAccounts: "Account",
        .addWhatsAppAccount: "Aggiungi WhatsApp",
        .addTelegramAccount: "Aggiungi Telegram",
        .messagingStart: "Avvia",
        .messagingStop: "Ferma",
        .messagingPair: "Ricollega",
        .messagingRemove: "Rimuovi",
        .workerRunning: "In esecuzione",
        .workerStarting: "Avvio",
        .workerPairing: "Associazione",
        .workerStopped: "Fermo",
        .workerError: "Errore",
        .accountID: "ID account",
        .accountLabel: "Nome account",
        .phoneNumber: "Numero di telefono",
        .phoneOptional: "Numero di telefono",
        .telegramAPIID: "API ID",
        .telegramAPIHash: "API Hash",
        .pairingCode: "Codice di associazione",
        .scanWhatsAppQR: "Scansiona questo codice QR con WhatsApp sul telefono.",
        .telegramSendCode: "Invia codice di verifica",
        .telegramEnterOTP: "Codice di verifica",
        .telegramPassword: "Password di verifica in due passaggi",
        .telegramLoginComplete: "Accesso Telegram completato.",
        .noMessagingAccounts: "Nessun account di messaggistica.",
        .messagingActiveAccounts: "Account di messaggistica abilitati: %d",
        .cancel: "Annulla",
        .whatsapp: "WhatsApp",
        .telegram: "Telegram",
        .dependenciesMissing: "Un motore di messaggistica nativo non è pronto.",
        .connectWhatsApp: "+ Collega WhatsApp",
        .connectTelegram: "+ Collega Telegram",
        .messagingEmptyBody: "Collega WhatsApp con un QR o un codice di associazione. Per Telegram servono numero di telefono e credenziali API.",
        .accountName: "Nome account",
        .whatsAppLinkMethod: "Come vuoi collegare questo telefono?",
        .whatsAppQRRecommended: "Codice QR (consigliato)",
        .whatsAppEightCharCode: "Codice di 8 caratteri",
        .phoneFormatHint: "Usa il formato internazionale, ad esempio +39 333 1234567.",
        .whatsAppLinkedDevicesNote: "Apri Dispositivi collegati in WhatsApp sul telefono.",
        .nextGenerateQR: "Avanti: genera QR",
        .nextGetEightCharCode: "Avanti: ottieni codice di 8 caratteri",
        .whatsAppLinkTitle: "Collega il telefono",
        .whatsAppInstrOpen: "Apri WhatsApp sul telefono.",
        .whatsAppInstrLinkedDevices: "Vai su Impostazioni → Dispositivi collegati → Collega un dispositivo.",
        .whatsAppInstrScanQR: "Scansiona questo codice QR.",
        .whatsAppInstrEnterCode: "Tocca “Collega con numero di telefono” e inserisci il codice di 8 caratteri.",
        .waitingPhoneConfirm: "In attesa della conferma sul telefono…",
        .retryRegenerate: "Riprova / Rigenera",
        .copyCode: "Copia",
        .codeCopied: "Copiato",
        .whatsAppConnectedTitle: "WhatsApp è collegato",
        .whatsAppConnectedBody: "%@ è collegato e pronto su questo Mac.",
        .done: "Fine",
        .telegramSetupTitle: "Account e credenziali API di Telegram",
        .telegramAPIStepOpen: "Fai clic su Apri my.telegram.org.",
        .telegramAPIStepSignIn: "Accedi con il numero Telegram e apri API development tools.",
        .telegramAPIStepCopy: "Copia App api_id (solo numeri) e App api_hash (32 caratteri esadecimali) qui sotto. Restano solo nel Portachiavi di macOS.",
        .openMyTelegram: "Apri my.telegram.org",
        .reuseSavedAPI: "Riusa le credenziali API salvate",
        .apiIDInvalid: "L'API ID deve contenere solo numeri.",
        .apiHashInvalid: "L'API Hash deve essere di 32 caratteri esadecimali.",
        .phoneMustStartPlus: "Il numero deve iniziare con + e il prefisso internazionale.",
        .accountNameRequired: "Inserisci un nome account.",
        .sendVerificationCode: "Invia codice di verifica",
        .telegramOTPInstruction: "Inserisci il codice inviato all'app Telegram dalla chat ufficiale di Telegram.",
        .verifyCode: "Verifica codice",
        .telegramPasswordInstruction: "Questo account ha la verifica in due passaggi. Inserisci la password.",
        .telegramPasswordHint: "Suggerimento: %@",
        .verifyPassword: "Verifica password",
        .telegramConnectedTitle: "Telegram è collegato",
        .telegramConnectedBody: "%@ è collegato e pronto su questo Mac.",
        .messagingRelink: "Ricollega",
        .removeAccountTitle: "Rimuovere questo account?",
        .removeAccountMessage: "Vuoi rimuovere “%@” da MuseMacControl? L’archivio locale resterà sul Mac.",
        .phoneRequired: "Inserisci il numero di telefono di questo account WhatsApp.",
        .museRoutingTitle: "Dove inviare i messaggi in Muse",
        .museRoutingMainChat: "Chat principale",
        .museRoutingMainChatHint: "I messaggi in arrivo vanno nella conversazione principale di Muse.",
        .museRoutingAccountSubchat: "Una chat per account",
        .museRoutingAccountSubchatHint: "Tutti i messaggi di questo account vanno in una sola sotto-chat di Muse.",
        .museRoutingContactSubchat: "Una chat per contatto o gruppo",
        .museRoutingContactSubchatHint: "Ogni chat WhatsApp o Telegram ha la propria sotto-chat in Muse.",
        .museSubchatName: "Nome sotto-chat (opzionale)",
        .museSubchatNameHint: "Lascia vuoto per usare un nome basato su questo account.",
        .museForwardToMuse: "Inoltra i messaggi in arrivo a Muse",
        .museForwardingOff: "Inoltro disattivato",
        .museRoutingBadgeMain: "Chat principale",
        .museRoutingBadgeAccount: "Sotto-chat: %@",
        .museRoutingBadgeContact: "Sotto-chat per contatto",
        .museRoutingChange: "Invia a Muse",
        .checkForUpdates: "Controlla aggiornamenti…",
        .updateAvailableMenu: "Aggiornamento disponibile (v%@)…",
        .updates: "Aggiornamenti",
        .currentVersion: "Versione attuale",
        .lastChecked: "Ultimo controllo",
        .neverChecked: "Mai",
        .autoCheckUpdates: "Controlla automaticamente",
        .updateAvailableBanner: "Aggiornamento disponibile: v%@",
        .viewDetails: "Vedi dettagli",
        .updateAction: "Aggiorna",
        .updateAndRestart: "Aggiorna e riavvia",
        .openOnGitHub: "Apri su GitHub",
        .newVersion: "Nuova versione",
        .installedVersion: "Versione installata",
        .releaseNotes: "Note di rilascio",
        .downloadingUpdate: "Download dell'aggiornamento…",
        .verifyingUpdate: "Verifica dell'aggiornamento…",
        .installingUpdate: "Installazione dell'aggiornamento…",
        .updateUpToDate: "MuseMacControl è aggiornato.",
        .checkingForUpdates: "Controllo aggiornamenti…",
        .adHocPermissionNote: "Le build pubbliche con firma ad-hoc possono chiedere a macOS di riconfermare Registrazione schermo e Accessibilità dopo l'aggiornamento.",
        .updateProgress: "Avanzamento",
        .updateLater: "Più tardi",
    ]
}

public func localizedImportSummary(_ report: AuthImportReport) -> String {
    let loc = AppLocalization.shared
    guard !report.missing.isEmpty else { return loc.string(.deviceTokenSaved) }
    return loc.format(.importOptionalFields, report.missing.joined(separator: ", "))
}

public func localizedConnectionSummary(hasCredentials: Bool, status: Int?, virtualMachines: Int) -> String {
    let loc = AppLocalization.shared
    guard hasCredentials else { return loc.string(.credentialsMissing) }
    if status == 401 { return loc.string(.tokenRejected) }
    guard let status, (200..<300).contains(status) else { return loc.string(.connectionCheckFailed) }
    if virtualMachines <= 0 { return loc.string(.noVirtualMachines) }
    return loc.format(.foundVirtualMachines, virtualMachines)
}
