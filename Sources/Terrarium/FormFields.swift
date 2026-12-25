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
