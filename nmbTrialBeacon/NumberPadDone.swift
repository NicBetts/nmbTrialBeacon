//
//  NumberPadDone.swift
//  nmbTrialBeacon
//
//  SwiftUI's keyboard toolbar does not appear on the system number pad.
//  The age field uses its own keypad so Done is part of that popup, and a
//  tap anywhere else on the screen dismisses it.
//

import SwiftUI
import UIKit

// MARK: - Tap outside dismisses the keyboard

enum NumberPadDoneButton {
    static func install() {
        ScreenTapDismissesKeyboard.shared.install()
    }
}

final class ScreenTapDismissesKeyboard: NSObject, UIGestureRecognizerDelegate {
    static let shared = ScreenTapDismissesKeyboard()

    private var windows = NSHashTable<UIWindow>.weakObjects()

    func install() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowReady(_:)),
            name: UIWindow.didBecomeKeyNotification,
            object: nil
        )
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                attach(to: window)
            }
        }
    }

    @objc private func windowReady(_ note: Notification) {
        guard let window = note.object as? UIWindow else { return }
        attach(to: window)
    }

    private func attach(to window: UIWindow) {
        let name = NSStringFromClass(type(of: window))
        if name.contains("Keyboard") || name.contains("TextEffects") { return }
        guard !windows.contains(window) else { return }
        windows.add(window)
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismiss(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
    }

    @objc private func dismiss(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil
        )
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view: UIView? = touch.view
        while let current = view {
            if current is UITextField || current is UITextView { return false }
            view = current.superview
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

// MARK: - Age field

struct AgeNumberField: UIViewRepresentable {
    @Binding var years: Int?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = "Age in years"
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.tintColor = .tintColor
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.keyboardType = .numberPad
        field.inputAssistantItem.allowsHidingShortcuts = true
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.field = field
        context.coordinator.attachPad(to: field)
        field.text = Self.display(years)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attachPad(to: field)
        guard !field.isFirstResponder else { return }
        let display = Self.display(years)
        if field.text != display {
            field.text = display
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 160, height: max(proposal.height ?? 36, 32))
    }

    private static func display(_ years: Int?) -> String {
        guard let years else { return "" }
        return String(years)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AgeNumberField
        weak var field: UITextField?
        let pad = NumberPadInputView()

        init(_ parent: AgeNumberField) {
            self.parent = parent
            super.init()
            pad.onInsert = { [weak self] digit in self?.insert(digit) }
            pad.onDelete = { [weak self] in self?.deleteOne() }
            pad.onDone = { [weak self] in
                self?.field?.resignFirstResponder()
            }
        }

        func attachPad(to field: UITextField) {
            guard field.inputView !== pad else { return }
            field.inputView = pad
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            attachPad(to: textField)
            textField.reloadInputViews()
        }

        func textField(
            _ textField: UITextField,
            shouldChangeCharactersIn range: NSRange,
            replacementString string: String
        ) -> Bool {
            if string.isEmpty { return true }
            guard string.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) else { return false }
            let current = textField.text ?? ""
            guard let swiftRange = Range(range, in: current) else { return false }
            return current.replacingCharacters(in: swiftRange, with: string).count <= 3
        }

        @objc func editingChanged(_ textField: UITextField) {
            publish(textField.text)
        }

        private func insert(_ digit: String) {
            guard let field else { return }
            let next = (field.text ?? "") + digit
            guard next.count <= 3, Int(next) != nil else { return }
            field.text = next
            publish(next)
        }

        private func deleteOne() {
            guard let field else { return }
            var text = field.text ?? ""
            if !text.isEmpty { text.removeLast() }
            field.text = text
            publish(text)
        }

        private func publish(_ raw: String?) {
            let digits = raw ?? ""
            parent.years = digits.isEmpty ? nil : Int(digits)
        }
    }
}

// MARK: - Keypad with Done

final class NumberPadInputView: UIInputView {
    var onInsert: (String) -> Void = { _ in }
    var onDelete: () -> Void = {}
    var onDone: () -> Void = {}

    override init(frame: CGRect, inputViewStyle: UIInputView.Style) {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 300), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        buildKeys()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 300)
    }

    private func buildKeys() {
        let done = UIButton(type: .system)
        done.setTitle("Done", for: .normal)
        done.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        done.contentHorizontalAlignment = .trailing
        done.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        done.accessibilityLabel = "Done"

        let doneRow = UIView()
        done.translatesAutoresizingMaskIntoConstraints = false
        doneRow.addSubview(done)
        NSLayoutConstraint.activate([
            done.leadingAnchor.constraint(equalTo: doneRow.leadingAnchor, constant: 8),
            done.trailingAnchor.constraint(equalTo: doneRow.trailingAnchor, constant: -8),
            done.topAnchor.constraint(equalTo: doneRow.topAnchor),
            done.bottomAnchor.constraint(equalTo: doneRow.bottomAnchor),
            doneRow.heightAnchor.constraint(equalToConstant: 44)
        ])

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 8
        grid.distribution = .fillEqually
        for titles in [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["", "0", "⌫"]] {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 8
            row.distribution = .fillEqually
            for title in titles {
                row.addArrangedSubview(title.isEmpty ? UIView() : key(title))
            }
            grid.addArrangedSubview(row)
        }

        let stack = UIStackView(arrangedSubviews: [doneRow, grid])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -6)
        ])
    }

    private func key(_ title: String) -> UIButton {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.36, alpha: 1)
                : .white
        }
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: title == "⌫" ? 20 : 25, weight: .regular)
            return outgoing
        }
        button.configuration = config
        button.accessibilityLabel = title == "⌫" ? "Delete" : title
        if title == "⌫" {
            button.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
        } else if !title.isEmpty {
            button.addTarget(self, action: #selector(digitTapped(_:)), for: .touchUpInside)
        }
        return button
    }

    @objc private func digitTapped(_ sender: UIButton) {
        guard let title = sender.configuration?.title, !title.isEmpty else { return }
        onInsert(title)
    }

    @objc private func deleteTapped() {
        onDelete()
    }

    @objc private func doneTapped() {
        onDone()
    }
}
