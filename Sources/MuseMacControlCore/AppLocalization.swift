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
        .stepOf: "Step %d of 4",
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
        .importFailed: "Import failed.",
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
        .optionalAutomation: "Optional. Requested on demand by macOS",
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
        .signOut: "Sign Out",
        .recheck: "Re-check",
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
        .ok: "OK",
        .credentials: "Credentials",
        .messaging: "Messaging",
        .overview: "Overview",
        .enableMessaging: "Enable Messaging",
        .messagingDisabledHint: "Messaging is off. No WhatsApp or Telegram listeners run until you turn it on.",
        .messagingKillSwitchNotice: "Kill Switch is on. Messaging listeners stay stopped until you resume.",
        .runtimeHealth: "Native engines",
        .installDependenciesHint: "WhatsApp uses the bundled muse-wa-bridge helper. Telegram runs in-process with TDLib. Media uses PDFKit and AVFoundation.",
        .whatsappRuntime: "WhatsApp bridge",
        .telegramRuntime: "Telegram TDLib",
        .mediaEngine: "Media AI",
        .installed: "Installed",
        .notInstalled: "Not installed",
        .messagingAccounts: "Accounts",
        .addWhatsAppAccount: "Add WhatsApp",
        .addTelegramAccount: "Add Telegram",
        .messagingStart: "Start",
        .messagingStop: "Stop",
        .messagingPair: "Pair / Re-authenticate",
        .messagingRemove: "Remove",
        .workerRunning: "Running",
        .workerStarting: "Starting",
        .workerPairing: "Pairing",
        .workerStopped: "Stopped",
        .workerError: "Error",
        .accountID: "Account ID",
        .accountLabel: "Display label",
        .phoneNumber: "Phone number",
        .phoneOptional: "Phone number (optional, 8-character pairing code)",
        .telegramAPIID: "API ID",
        .telegramAPIHash: "API Hash",
        .pairingCode: "Pairing code",
        .scanWhatsAppQR: "Scan this QR code in WhatsApp → Linked devices.",
        .telegramSendCode: "Send Code",
        .telegramEnterOTP: "Enter the Telegram code",
        .telegramPassword: "Two-factor password",
        .telegramLoginComplete: "Telegram login complete.",
        .noMessagingAccounts: "No messaging accounts yet.",
        .messagingActiveAccounts: "Messaging: %d account(s)",
        .cancel: "Cancel",
        .whatsapp: "WhatsApp",
        .telegram: "Telegram",
        .dependenciesMissing: "A native messaging engine is not ready.",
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
        .stepOf: "Passo %d di 4",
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
        .finishAndConnect: "Fine e connessione",
        .previewOnly: "Solo anteprima. Nessuna rete e nessun Portachiavi.",
        .enterEmailOrPhone: "Inserisci un indirizzo email o un numero di telefono.",
        .verificationCodeSent: "Codice di verifica inviato.",
        .twoFactorCodeSent: "Codice a due fattori inviato.",
        .signInBeforeMint: "Accedi prima di creare un token dispositivo.",
        .deviceTokenSaved: "Token dispositivo salvato nel Portachiavi.",
        .chooseJSON: "Scegli un file JSON di stato muse-auth",
        .importFailed: "Importazione non riuscita.",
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
        .optionalAutomation: "Facoltativa. Richiesta da macOS su necessità",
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
        .signOut: "Esci",
        .recheck: "Ricontrolla",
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
        .ok: "OK",
        .credentials: "Credenziali",
        .messaging: "Messaggi",
        .overview: "Panoramica",
        .enableMessaging: "Abilita messaggi",
        .messagingDisabledHint: "I messaggi sono disattivati. Nessun listener WhatsApp o Telegram parte finché non li attivi.",
        .messagingKillSwitchNotice: "Il blocco di emergenza è attivo. I listener dei messaggi restano fermi finché non riprendi.",
        .runtimeHealth: "Motori nativi",
        .installDependenciesHint: "WhatsApp usa l'helper muse-wa-bridge incluso nell'app. Telegram gira in-process con TDLib. I media usano PDFKit e AVFoundation.",
        .whatsappRuntime: "Bridge WhatsApp",
        .telegramRuntime: "Telegram TDLib",
        .mediaEngine: "Media AI",
        .installed: "Installato",
        .notInstalled: "Non installato",
        .messagingAccounts: "Account",
        .addWhatsAppAccount: "Aggiungi WhatsApp",
        .addTelegramAccount: "Aggiungi Telegram",
        .messagingStart: "Avvia",
        .messagingStop: "Ferma",
        .messagingPair: "Associa / Riautentica",
        .messagingRemove: "Rimuovi",
        .workerRunning: "In esecuzione",
        .workerStarting: "Avvio",
        .workerPairing: "Associazione",
        .workerStopped: "Fermo",
        .workerError: "Errore",
        .accountID: "ID account",
        .accountLabel: "Etichetta",
        .phoneNumber: "Numero di telefono",
        .phoneOptional: "Numero di telefono (facoltativo, codice di 8 caratteri)",
        .telegramAPIID: "API ID",
        .telegramAPIHash: "API Hash",
        .pairingCode: "Codice di associazione",
        .scanWhatsAppQR: "Scansiona questo codice QR in WhatsApp → Dispositivi collegati.",
        .telegramSendCode: "Invia codice",
        .telegramEnterOTP: "Inserisci il codice Telegram",
        .telegramPassword: "Password a due fattori",
        .telegramLoginComplete: "Accesso Telegram completato.",
        .noMessagingAccounts: "Nessun account di messaggistica.",
        .messagingActiveAccounts: "Messaggi: %d account",
        .cancel: "Annulla",
        .whatsapp: "WhatsApp",
        .telegram: "Telegram",
        .dependenciesMissing: "Un motore di messaggistica nativo non è pronto.",
    ]
}

public func localizedConnectionSummary(hasCredentials: Bool, status: Int?, virtualMachines: Int) -> String {
    let loc = AppLocalization.shared
    guard hasCredentials else { return loc.string(.credentialsMissing) }
    if status == 401 { return loc.string(.tokenRejected) }
    if virtualMachines <= 0 { return loc.string(.noVirtualMachines) }
    return loc.format(.foundVirtualMachines, virtualMachines)
}
