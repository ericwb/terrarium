import AppKit
import SwiftUI

/// The picture on a choice card.
enum CardArt {
    /// A logo in Resources/Logos, tinted with its brand color.
    case logo(String, NSColor)
    case symbol(String)
}

/// A clickable card: a logo over a title and a detail line, outlined when chosen.
struct ChoiceCard: View {
    enum Layout { case stacked, wide }

    let art: CardArt
    let title: String
    let detail: String
    let selected: Bool
    var layout: Layout = .stacked
    let choose: () -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: choose) {
            Group {
                switch layout {
                case .stacked:
                    VStack(spacing: 6) {
                        picture.frame(width: 34, height: 34).padding(.bottom, 2)
                        labels(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 84)
                case .wide:
                    HStack(spacing: 12) {
                        picture.frame(width: 26, height: 26)
                        labels(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 42)
                }
            }
            .padding(6)
            .background(shape.fill(Color.primary.opacity(hovering ? 0.08 : 0.04)))
            .overlay(shape.strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12),
                                        lineWidth: selected ? 2.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }

    private func labels(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(title).font(.system(size: 12, weight: .medium))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
    }

    @ViewBuilder private var picture: some View {
        switch art {
        case .logo(let name, let color):
            if let img = DistroBrand.logoImage(named: name) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
                    .foregroundStyle(Color(nsColor: scheme == .dark ? color.readableOnDark : color))
            } else {
                symbol("shippingbox")
            }
        case .symbol(let name): symbol(name)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).resizable().scaledToFit().fontWeight(.light)
            .foregroundStyle(.secondary).padding(2)
    }
}

extension NSColor {
    /// Perceived brightness, 0 (black) to 1 (white).
    var brightnessSeen: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 1 }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
    }

    /// The color mixed with just enough white to show on a dark card. Some
    /// brands (AlmaLinux, CentOS, Rust) are nearly black.
    var readableOnDark: NSColor {
        let floor: CGFloat = 0.5, seen = brightnessSeen
        guard seen < floor else { return self }
        return blended(withFraction: (floor - seen) / (1 - seen), of: .white) ?? self
    }
}
