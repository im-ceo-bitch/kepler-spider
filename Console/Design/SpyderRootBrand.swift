import SwiftUI
import NativeSplashKit

private struct SpyderMenuActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}
extension EnvironmentValues {
    var spyderOpenMenu: (() -> Void)? {
        get { self[SpyderMenuActionKey.self] }
        set { self[SpyderMenuActionKey.self] = newValue }
    }
}

struct SpyderRootMark: View {
    @Environment(\.spyderOpenMenu) private var openMenu
    var dockTarget = false
    var body: some View {
        if let openMenu {
            Button(action: openMenu) { mark }
                .buttonStyle(.plain)
                .accessibilityLabel("Открыть меню")
        } else { mark.accessibilityLabel("Spyder") }
    }
    private var mark: some View {
        Group {
            if dockTarget { SpyderSpiderLogo().frame(width: 32, height: 32).signatureHeaderDockTarget() }
            else { SpyderSpiderLogo().frame(width: 32, height: 32) }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// One horizontal heading for every root tab. Never combine a separate
/// leading mark with the system large-title row (that produces two lines).
struct SpyderRootHeader: View {
    let title: String
    var dockTarget = false
    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            SpyderRootMark(dockTarget: dockTarget)
            Text(verbatim: title)
                .font(.largeTitle.bold())
                .foregroundStyle(WalletTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .accessibilityAddTraits(.isHeader)
        }
        .accessibilityElement(children: .contain)
    }
}

struct SpyderSpiderLogo: View {
    var body: some View {
        Image("SpyderLaunchLogo").resizable().renderingMode(.template).scaledToFit()
            .foregroundStyle(WalletTheme.accent)
            .accessibilityHidden(true)
    }
}
