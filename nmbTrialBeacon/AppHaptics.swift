//
//  AppHaptics.swift
//  nmbTrialBeacon
//
//  One Settings switch for vibration. On until the person turns it off.
//

import SwiftUI
import UIKit

enum AppHaptics {
    static let enabledKey = "hapticsEnabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }

    static func selection() {
        guard isEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
        notify(.success)
    }
}

extension View {
    func appHaptic<T: Equatable>(_ feedback: SensoryFeedback, trigger: T) -> some View {
        modifier(AppHapticModifier(feedback: feedback, trigger: trigger, condition: nil))
    }

    func appHaptic<T: Equatable>(
        _ feedback: SensoryFeedback,
        trigger: T,
        condition: @escaping (T, T) -> Bool
    ) -> some View {
        modifier(AppHapticModifier(feedback: feedback, trigger: trigger, condition: condition))
    }
}

private struct AppHapticModifier<T: Equatable>: ViewModifier {
    @AppStorage(AppHaptics.enabledKey) private var enabled = true
    var feedback: SensoryFeedback
    var trigger: T
    var condition: ((T, T) -> Bool)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if !enabled {
            content
        } else if let condition {
            content.sensoryFeedback(feedback, trigger: trigger, condition: condition)
        } else {
            content.sensoryFeedback(feedback, trigger: trigger)
        }
    }
}
