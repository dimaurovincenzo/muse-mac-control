import Foundation
import Testing
@testable import MuseMacControlCore

struct Phase12Tests {
    @Test func everyLocalizationKeyIsNonEmptyInEnglishAndItalian() {
        let english = AppLocalization.catalog(for: .english)
        let italian = AppLocalization.catalog(for: .italian)
        #expect(english.count == LocalizationKey.allCases.count)
        #expect(italian.count == LocalizationKey.allCases.count)
        let suite = "io.musemaccontrol.tests.catalog.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }
        let lookup = AppLocalization(defaults: defaults)
        for key in LocalizationKey.allCases {
            let en = english[key] ?? ""
            let it = italian[key] ?? ""
            #expect(!en.isEmpty)
            #expect(!it.isEmpty)
            #expect(lookup.string(key, language: .english) == en)
            #expect(lookup.string(key, language: .italian) == it)
            #expect(lookup.string(key, language: .english).isEmpty == false)
            #expect(lookup.string(key, language: .italian).isEmpty == false)
        }
        #expect(english[.welcome] != italian[.welcome])
        #expect(english[.connected] != italian[.connected])
        #expect(english[.openSystemSettings] != italian[.openSystemSettings])
    }

    @Test func autoDetectionMapsItalianPrefixAndFallsBackToEnglish() {
        #expect(AppLocalization.detect(from: ["it-IT"]) == .italian)
        #expect(AppLocalization.detect(from: ["it"]) == .italian)
        #expect(AppLocalization.detect(from: ["it-CH", "en-US"]) == .italian)
        #expect(AppLocalization.detect(from: ["en-US"]) == .english)
        #expect(AppLocalization.detect(from: ["fr-FR"]) == .english)
        #expect(AppLocalization.detect(from: []) == .english)
    }

    @Test func explicitOverridePersistsAndSwitchesStrings() {
        let suite = "io.musemaccontrol.tests.language.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            Issue.record("missing defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = AppLocalization(defaults: defaults, preferredLanguages: { ["en-US"] })
        #expect(first.language == .system)
        #expect(first.resolvedLanguage() == .english)
        #expect(first.string(.welcome) == "Welcome")

        first.setLanguage(.italian)
        #expect(first.language == .italian)
        #expect(first.resolvedLanguage() == .italian)
        #expect(first.string(.welcome) == "Benvenuto")
        #expect(defaults.string(forKey: AppLocalization.defaultsKey) == "italian")

        let second = AppLocalization(defaults: defaults, preferredLanguages: { ["en-US"] })
        #expect(second.language == .italian)
        #expect(second.string(.connected) == "Connesso")

        second.setLanguage(.english)
        #expect(second.string(.welcome) == "Welcome")
        #expect(defaults.string(forKey: AppLocalization.defaultsKey) == "english")

        second.setLanguage(.system)
        #expect(second.resolvedLanguage() == .english)
        let italianSystem = AppLocalization(defaults: defaults, preferredLanguages: { ["it-IT"] })
        italianSystem.setLanguage(.system)
        #expect(italianSystem.resolvedLanguage() == .italian)
        #expect(italianSystem.string(.welcome) == "Benvenuto")
    }

    @Test func previewLanguageFlagParsesWithPreviewUI() {
        #expect(parseCLI(["--preview-ui", "dashboard", "--preview-language", "it"])
            == .success(.preview(.dashboard, screenshot: nil, language: .italian)))
        #expect(parseCLI(["--preview-ui", "onboarding-welcome", "--screenshot-out", "docs/screenshots/onboarding-welcome.png", "--preview-language", "en"])
            == .success(.preview(.onboardingWelcome, screenshot: "docs/screenshots/onboarding-welcome.png", language: .english)))
        #expect(parseCLI(["--preview-language", "it"]) == .failure(.usage))
        #expect(parseCLI(["--preview-ui", "dashboard", "--preview-language", "de"]) == .failure(.usage))
    }
}
