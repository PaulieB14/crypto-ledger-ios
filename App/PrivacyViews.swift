import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Dollar or token text that blurs and redacts when privacy mode is on.
struct PrivateFigure: View {
    let text: String
    var hidden: Bool
    var font: Font = .body
    var color: Color = Theme.ink

    var body: some View {
        Text(PrivacyMode.money(text, hidden: hidden))
            .font(font)
            .monospacedDigit()
            .foregroundStyle(color)
            .blur(radius: hidden ? 7 : 0)
            .accessibilityLabel(PrivacyMode.accessibilityMoney(text, hidden: hidden))
    }
}

#if os(iOS)
/// Shake the phone to hide or show balances, when the setting is on.
struct ShakeDetector: UIViewControllerRepresentable {
    var onShake: () -> Void

    func makeUIViewController(context: Context) -> ShakeController {
        let controller = ShakeController()
        controller.onShake = onShake
        return controller
    }

    func updateUIViewController(_ controller: ShakeController, context: Context) {
        controller.onShake = onShake
    }

    final class ShakeController: UIViewController {
        var onShake: (() -> Void)?

        override var canBecomeFirstResponder: Bool { true }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            becomeFirstResponder()
        }

        override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
            if motion == .motionShake { onShake?() }
            super.motionEnded(motion, with: event)
        }
    }
}
#endif
