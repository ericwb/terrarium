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
    var icon: RowIcon?
    @Binding var value: Int
    let choices: [Int]
    var label: (Int) -> String = SizeChoices.label

    var body: some View {
        Picker(selection: $value) {
            ForEach(choices, id: \.self) { Text(label($0)).tag($0) }
        } label: {
            if let icon { icon.label(title) } else { Text(title) }
        }
    }
}

/// A white symbol on a colored tile, like the rows of System Settings.
struct RowIcon: View {
    let symbol: String
    let color: Color

    static let cpus = RowIcon(symbol: "cpu", color: .blue)
    static let memory = RowIcon(symbol: "memorychip", color: .green)
    static let disk = RowIcon(symbol: "internaldrive", color: .gray)
    static let home = RowIcon(symbol: "house.fill", color: .cyan)

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(color.gradient)
            .frame(width: 28, height: 28)
            .overlay {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }

    func label(_ title: String) -> some View {
        HStack(spacing: 10) { self; Text(title) }
    }
}
