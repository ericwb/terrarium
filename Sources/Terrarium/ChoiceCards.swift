import AppKit
import SwiftUI

/// The picture on a choice card.
enum CardArt {
    /// A logo in Resources/Logos, tinted with its brand color.
    case logo(String, NSColor)
    case symbol(String)
    /// A shiny CD, for installing from a disc image.
    case disc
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
        case .disc: DiscIcon()
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).resizable().scaledToFit().fontWeight(.light)
            .foregroundStyle(.secondary).padding(2)
    }
}

/// A compact disc: silver with a rainbow sheen, a clear hub and a hole.
struct DiscIcon: View {
    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                ring(hole: 0.17 * d, of: d)
                    .fill(AngularGradient(colors: Self.sheen + Self.sheen + [Self.sheen[0]], center: .center),
                          style: FillStyle(eoFill: true))
                ring(hole: 0.17 * d, of: 0.40 * d)
                    .fill(Color(white: 0.93), style: FillStyle(eoFill: true))
                Circle().strokeBorder(.black.opacity(0.35), lineWidth: max(0.5, d / 50))
                Circle().stroke(.black.opacity(0.25), lineWidth: max(0.5, d / 70)).frame(width: 0.40 * d)
                Circle().stroke(.black.opacity(0.4), lineWidth: max(0.5, d / 70)).frame(width: 0.17 * d)
            }
            .frame(width: d, height: d)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .accessibilityHidden(true)
    }

    /// Half a turn of the sheen; it repeats on the opposite side.
    private static let sheen: [Color] = [
        Color(white: 0.97), Color(white: 0.80),
        Color(red: 0.62, green: 0.78, blue: 0.98), Color(red: 0.66, green: 0.93, blue: 0.80),
        Color(red: 0.99, green: 0.93, blue: 0.62), Color(red: 0.98, green: 0.70, blue: 0.80),
        Color(white: 0.78),
    ]

    private func ring(hole: CGFloat, of size: CGFloat) -> Ring { Ring(outer: size, hole: hole) }

    /// A centered circle with a hole (fill with the even-odd rule).
    private struct Ring: Shape {
        let outer: CGFloat, hole: CGFloat
        func path(in r: CGRect) -> Path {
            var p = Path()
            for d in [outer, hole] { p.addEllipse(in: CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)) }
            return p
        }
    }
}

extension NSColor {
    /// 0xRRGGBB
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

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
