import SwiftUI
import UIKit

/// Subtle native SwiftUI entrance transitions; never repeat purely for scrolling.
struct SpyderReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible || reduceMotion ? 0 : 9)
            .onAppear {
                guard !isVisible else { return }
                if reduceMotion {
                    isVisible = true
                } else {
                    withAnimation(.easeOut(duration: 0.42).delay(delay)) {
                        isVisible = true
                    }
                }
            }
    }
}

extension View {
    func spyderReveal(_ delay: Double = 0) -> some View {
        modifier(SpyderReveal(delay: delay))
    }
}

/// Only compact navigation controls receive native Liquid Glass on iOS 26+.
/// CTA buttons deliberately use normal monochrome backgrounds.
struct SpyderNavigationButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            coreButton
                .buttonStyle(.glass)
        } else {
            coreButton
                .buttonStyle(.plain)
                .background(WalletTheme.surface, in: Circle())
                .overlay(Circle().stroke(WalletTheme.divider, lineWidth: 1))
        }
    }

    private var coreButton: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(WalletTheme.ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .accessibilityLabel(label)
    }
}

/// Shared by the existing welcome, unlock and root marks. Claiming a mark
/// affects only its appearance, never the content or authorization beneath it.
@MainActor final class SpyderLaunchMark {
    private var policy = SpyderLaunchMarkPolicy()

    func claim(reduceMotion: Bool, voiceOver: Bool) -> SpyderLaunchMotion? {
        let defaults = UserDefaults.standard
        let choice = SpyderLaunchMotion(rawValue: defaults.string(forKey: SpyderMotionKeys.launch) ?? "") ?? .signature
        let enabled = defaults.object(forKey: SpyderMotionKeys.enabled) as? Bool ?? true
        let everyTime = defaults.object(forKey: SpyderMotionKeys.launchEveryTime) as? Bool ?? false
        let seenKey = choice == .signature ? SpyderMotionKeys.nativeSplashSeen : SpyderMotionKeys.introSeen
        guard policy.claim(active: true, enabled: enabled, simple: choice == .simple, seen: defaults.bool(forKey: seenKey),
                           repeatOnLaunch: everyTime, reduceMotion: reduceMotion, voiceOver: voiceOver,
                           lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) else { return nil }
        defaults.set(true, forKey: seenKey)
        return choice
    }

    func end() { policy.end() }
}

private struct SpyderLaunchMarkKey: EnvironmentKey {
    static let defaultValue: SpyderLaunchMark? = nil
}

extension EnvironmentValues {
    var spyderLaunchMark: SpyderLaunchMark? {
        get { self[SpyderLaunchMarkKey.self] }
        set { self[SpyderLaunchMarkKey.self] = newValue }
    }
}

/// Animate inside the existing fixed-size logo. The native controls stay
/// visible, hittable and in the accessibility tree from the first frame.
@MainActor struct SpyderBrandHandoff: ViewModifier {
    @Environment(\.spyderLaunchMark) private var launch
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase
    @State private var motion: SpyderLaunchMotion?
    @AppStorage(SpyderMotionKeys.accent) private var accentValue = SpyderSignalAccent.red.rawValue
    var onAccent = false

    func body(content: Content) -> some View {
        let active = phase == .active && !reduceMotion && !voiceOver
        let style = active ? motion : nil
        let tint = onAccent ? SpyderSignalAccent.white : (SpyderSignalAccent(rawValue: accentValue) ?? .red)
        return content
            .scaleEffect(style == .signature ? 0.92 : 1)
            .opacity(style == .eye || style == .particles ? 0 : 1)
            .overlay {
                Group {
                    if style == .particles {
                        SpyderParticleLogoView(accent: tint, duration: SpyderLaunchMotion.particles.duration)
                    } else if style == .eye {
                        NativeEyeAnimationView(duration: SpyderLaunchMotion.eye.duration, repeats: false, accent: tint)
                    }
                }
                .clipped()
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
            .task(id: active) {
                guard phase == .active, let launch else { motion = nil; return }
                guard let choice = launch.claim(reduceMotion: reduceMotion, voiceOver: voiceOver), active else {
                    motion = nil
                    return
                }
                if choice == .signature {
                    withAnimation(.easeOut(duration: 0.10)) { motion = choice }
                } else {
                    motion = choice
                }
                do {
                    try await Task.sleep(for: .seconds(choice == .signature ? 0.10 : choice.duration))
                    try Task.checkCancellation()
                    withAnimation(.easeOut(duration: 0.18)) { motion = nil }
                } catch { motion = nil }
            }
    }
}
