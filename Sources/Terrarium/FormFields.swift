import SwiftUI

extension View {
    /// A text or password field as a labeled form row. Grouped forms align text
    /// to the right, so it would slide left as you type; a box with left-aligned
    /// text fills the way fields usually do.
    func boxedField(_ label: String, width: CGFloat = 200) -> some View {
        LabeledContent(label) {
            self.labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(width: width)
        }
    }
}

/// A pop-up menu of sizes, as a form row.
struct SizePicker: View {
    let title: String
    @Binding var value: Int
    let choices: [Int]
    var label: (Int) -> String = SizeChoices.label

    var body: some View {
        Picker(title, selection: $value) {
            ForEach(choices, id: \.self) { Text(label($0)).tag($0) }
        }
    }
}

/// A slider that stops at each of `choices`, evenly spaced however far apart they are.
struct SizeSlider: View {
    let title: String
    @Binding var value: Int
    let choices: [Int]

    /// The nearest choice, for a slider position.
    static func choice(at position: Double, in choices: [Int]) -> Int {
        choices[min(max(Int(position.rounded()), 0), choices.count - 1)]
    }

    var body: some View {
        let index = choices.lastIndex { $0 <= value } ?? 0
        // Without `step`, which would draw a tick mark for every choice.
        Slider(value: Binding(get: { Double(index) }, set: { value = Self.choice(at: $0, in: choices) }),
               in: 0...Double(max(1, choices.count - 1))) { Text(title) }
            .labelsHidden()
            .disabled(choices.count < 2)
            .accessibilityValue(SizeChoices.label(value))
            .accessibilityAdjustableAction { direction in
                let next = index + (direction == .increment ? 1 : -1)
                if choices.indices.contains(next) { value = choices[next] }
            }
    }
}
