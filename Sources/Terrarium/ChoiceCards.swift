import AppKit
import SwiftUI

/// The picture on a choice card.
enum CardArt {
    /// A logo in Resources/Logos, tinted with its brand color.
    case logo(String, NSColor)
    case symbol(String)
    /// A shiny CD, for installing from a disc image.
    case disc
    /// A screenshot of the desktop as this distribution ships it.
    case desktop(Desktop, on: CloudImage)
    /// A drawn terminal greeting you to this distribution.
    case shell(CloudImage)
}

/// A clickable card: a picture over a title and a detail line, outlined when chosen.
struct ChoiceCard: View {
    enum Layout { case stacked, wide, preview }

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
                    VStack(spacing: 5) {
                        picture.frame(width: 30, height: 30)
                        labels(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 66)
                case .wide:
                    HStack(spacing: 12) {
                        picture.frame(width: 26, height: 26)
                        labels(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 42)
                case .preview:
                    VStack(alignment: .leading, spacing: 6) {
                        Color.clear.frame(height: 124)
                            .overlay(alignment: cropAnchor) { picture }
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        labels(.leading).padding(.horizontal, 2)
                    }
                    .frame(maxWidth: .infinity)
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

    /// Screenshots are taller than the card: keep the edge with the desktop's bar.
    private var cropAnchor: Alignment {
        if case .desktop(.gnome, _) = art { return .top }
        return .bottom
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
        case .logo(let name, let color): logo(name, color)
        case .symbol(let name): symbol(name)
        case .disc: DiscIcon()
        case .desktop(let desktop, let image):
            if let shot = desktop.preview(on: image) {
                Image(nsImage: shot).resizable().interpolation(.high).scaledToFill()
            } else {
                logo(desktop.logo, NSColor(rgb: desktop.rgb)).frame(height: 48)
            }
        case .shell(let image): ShellPreview(image: image)
        }
    }

    @ViewBuilder private func logo(_ name: String, _ color: NSColor) -> some View {
        if let img = DistroBrand.logoImage(named: name) {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
                .foregroundStyle(Color(nsColor: scheme == .dark ? color.readableOnDark : color))
        } else {
            symbol("shippingbox")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).resizable().scaledToFit().fontWeight(.light)
            .foregroundStyle(.secondary).padding(2)
    }
}

/// A terminal window with a prompt, for machines without a desktop.
struct ShellPreview: View {
    let image: CloudImage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "terminal").font(.system(size: 8))
                Text(image.title.lowercased()).font(.system(size: 9))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 10).frame(height: 18)
            .background(.white.opacity(0.08))
            VStack(alignment: .leading, spacing: 3) {
                Text("Welcome to \(image.title)").fontWeight(.semibold).foregroundStyle(.white)
                Text("Linux · \(Host.guestArchitecture)").foregroundStyle(.white.opacity(0.55))
                HStack(spacing: 6) {
                    Text("~").foregroundStyle(.cyan)
                    Text("❯").foregroundStyle(.green)
                    Rectangle().fill(.white.opacity(0.85)).frame(width: 5, height: 11)
                }
                .padding(.top, 5)
            }
            .font(.system(size: 10, design: .monospaced))
            .lineLimit(1)
            .padding(.horizontal, 12).padding(.top, 12)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.07, green: 0.08, blue: 0.10))
        .accessibilityHidden(true)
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
