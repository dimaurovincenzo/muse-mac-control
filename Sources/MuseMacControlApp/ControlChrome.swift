import SwiftUI
import MuseMacControlCore
import MuseMacControlPlatform

enum PillTone: Equatable {
    case good
    case warn
    case neutral
}

struct PermissionCardModel: Equatable, Identifiable {
    var id: String
    var title: String
    var detail: String
    var pill: String
    var tone: PillTone
}

struct ActivityLineModel: Equatable, Identifiable {
    var id: Int
    var time: String
    var level: String
    var category: String
    var message: String
}

func permissionCards(from snapshot: PermissionSnapshot) -> [PermissionCardModel] {
    let loc = AppLocalization.shared
    return [
        PermissionCardModel(
            id: "screen",
            title: loc.string(.screenRecording),
            detail: loc.string(.requiredVisual),
            pill: snapshot.screenRecording ? loc.string(.granted) : loc.string(.actionNeeded),
            tone: snapshot.screenRecording ? .good : .warn
        ),
        PermissionCardModel(
            id: "accessibility",
            title: loc.string(.accessibility),
            detail: loc.string(.requiredInput),
            pill: snapshot.accessibility ? loc.string(.granted) : loc.string(.actionNeeded),
            tone: snapshot.accessibility ? .good : .warn
        ),
        PermissionCardModel(
            id: "automation",
            title: loc.string(.automation),
            detail: loc.string(.optionalAutomation),
            pill: automationPill(snapshot.automation),
            tone: automationTone(snapshot.automation)
        ),
    ]
}

func automationPill(_ state: AutomationPermissionState) -> String {
    let loc = AppLocalization.shared
    switch state {
    case .granted: return loc.string(.granted)
    case .missing: return loc.string(.actionNeeded)
    case .unknown: return loc.string(.onDemand)
    }
}

func automationTone(_ state: AutomationPermissionState) -> PillTone {
    switch state {
    case .granted: return .good
    case .missing: return .warn
    case .unknown: return .neutral
    }
}

func connectionTitle(_ state: ConnectionState, killSwitch: Bool = false) -> String {
    let loc = AppLocalization.shared
    if killSwitch || state == .killSwitchActive { return loc.string(.paused) }
    switch state {
    case .connected: return loc.string(.connected)
    case .connecting: return loc.string(.connecting)
    case .reconnecting: return loc.string(.reconnecting)
    case .disconnected: return loc.string(.disconnected)
    case .killSwitchActive: return loc.string(.paused)
    case .missingCredentials: return loc.string(.credentialsMissingBadge)
    }
}

func connectionColor(_ state: ConnectionState) -> Color {
    switch state {
    case .connected: return Color(red: 0.16, green: 0.62, blue: 0.28)
    case .connecting, .reconnecting: return Color(red: 0.86, green: 0.48, blue: 0.12)
    case .killSwitchActive: return Color(red: 0.78, green: 0.18, blue: 0.18)
    case .missingCredentials: return Color(red: 0.72, green: 0.52, blue: 0.08)
    case .disconnected: return Color(red: 0.42, green: 0.45, blue: 0.50)
    }
}

func pillColor(_ tone: PillTone) -> Color {
    switch tone {
    case .good: return Color(red: 0.16, green: 0.62, blue: 0.28)
    case .warn: return Color(red: 0.78, green: 0.42, blue: 0.10)
    case .neutral: return Color(red: 0.28, green: 0.40, blue: 0.62)
    }
}

func formatUptime(_ interval: TimeInterval) -> String {
    let total = max(0, Int(interval))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let seconds = total % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%02d:%02d", minutes, seconds)
}

struct StatusPill: View {
    var title: String
    var color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.system(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.14), in: Capsule())
    }
}

struct TonePill: View {
    var title: String
    var tone: PillTone

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(pillColor(tone))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(pillColor(tone).opacity(0.14), in: Capsule())
    }
}

struct MetricCard: View {
    var title: String
    var value: String
    var caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 18, weight: .semibold))
                .lineLimit(1)
            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(cardBackground)
    }
}

struct CardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
    }
}

var cardBackground: some View { CardBackground() }

struct PreviewChrome<Content: View>: View {
    var title: String
    var size: CGSize
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    traffic(Color(red: 1.0, green: 0.37, blue: 0.34))
                    traffic(Color(red: 0.98, green: 0.74, blue: 0.18))
                    traffic(Color(red: 0.16, green: 0.78, blue: 0.27))
                }
                Spacer()
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Color.clear.frame(width: 54, height: 12)
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            .overlay(alignment: .bottom) { Divider() }
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func traffic(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 12, height: 12)
    }
}
