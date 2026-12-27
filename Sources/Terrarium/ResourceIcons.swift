import AppKit
import SwiftUI

/// Pictures of a machine's parts, drawn to look like the real thing. The drive and
/// home folder are the Mac's own icons.
enum ResourceIcon: View {
    case cpus, memory, disk, home

    var body: some View {
        Group {
            switch self {
            case .cpus: ProcessorIcon()
            case .memory: MemoryIcon()
            case .disk: Image(nsImage: NSWorkspace.shared.icon(forFile: "/")).resizable().interpolation(.high)
            case .home: Image(nsImage: NSWorkspace.shared.icon(forFile: NSHomeDirectory())).resizable().interpolation(.high)
            }
        }
        .frame(width: 60, height: 60)
        .accessibilityHidden(true)
    }
}

/// A picture, its title and a control, stacked: one cell of the Resources grid.
struct ResourceCell<Control: View, Detail: View>: View {
    let icon: ResourceIcon
    let title: String
    /// Beside the title.
    @ViewBuilder var detail: Detail
    @ViewBuilder let control: Control

    var body: some View {
        VStack(spacing: 4) {
            icon
            HStack(spacing: 6) {
                Text(title).lineLimit(1).minimumScaleFactor(0.85)
                detail
            }
            .frame(height: 20)
            control.labelsHidden().fixedSize().frame(height: 24)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

extension ResourceCell where Detail == EmptyView {
    init(icon: ResourceIcon, title: String, @ViewBuilder control: () -> Control) {
        self.init(icon: icon, title: title, detail: { EmptyView() }, control: control)
    }
}

private let board = LinearGradient(colors: [Color(red: 0.36, green: 0.66, blue: 0.36), Color(red: 0.13, green: 0.42, blue: 0.20)],
                                   startPoint: .top, endPoint: .bottom)
private let gold = LinearGradient(colors: [Color(red: 0.98, green: 0.86, blue: 0.48), Color(red: 0.80, green: 0.58, blue: 0.20)],
                                  startPoint: .top, endPoint: .bottom)

private extension GraphicsContext {
    func fill(_ r: CGRect, radius: CGFloat = 0, _ g: LinearGradient) {
        fill(Path(roundedRect: r, cornerRadius: radius), with: .style(g))
    }
    func edge(_ r: CGRect, radius: CGFloat, _ color: Color, width: CGFloat = 0.75) {
        stroke(Path(roundedRect: r.insetBy(dx: width / 2, dy: width / 2), cornerRadius: radius), with: .color(color), lineWidth: width)
    }
}

/// A processor: a metal lid on a green board with gold contacts. Drawn on 64 × 64.
struct ProcessorIcon: View {
    var body: some View {
        Canvas { c, size in
            c.scaleBy(x: size.width / 64, y: size.height / 64)
            var shadowed = c
            shadowed.addFilter(.shadow(color: .black.opacity(0.35), radius: 1.5, y: 1.5))
            let base = CGRect(x: 6, y: 5, width: 52, height: 52)
            shadowed.fill(base, radius: 4, board)
            c.edge(base, radius: 4, .black.opacity(0.35))
            c.edge(base.insetBy(dx: 1, dy: 1), radius: 3, .white.opacity(0.25))
            for i in 0..<7 {   // contacts along all four sides
                let p = 15.7 + Double(i) * 5
                for r in [CGRect(x: p, y: 7.5, width: 2.6, height: 4), CGRect(x: p, y: 50.5, width: 2.6, height: 4),
                          CGRect(x: 8.5, y: p - 1, width: 4, height: 2.6), CGRect(x: 51.5, y: p - 1, width: 4, height: 2.6)] {
                    c.fill(r, radius: 0.6, gold)
                }
            }
            let lid = CGRect(x: 15, y: 14, width: 34, height: 34)
            shadowed.fill(lid, radius: 4, LinearGradient(colors: [Color(white: 0.80), Color(white: 0.56)], startPoint: .top, endPoint: .bottom))
            c.edge(lid, radius: 4, .black.opacity(0.4))
            let top = lid.insetBy(dx: 3.5, dy: 3.5)
            c.fill(Path(roundedRect: top, cornerRadius: 2.5),
                   with: .linearGradient(Gradient(colors: [Color(white: 0.98), Color(white: 0.76), Color(white: 0.90), Color(white: 0.70)]),
                                         startPoint: CGPoint(x: top.minX, y: top.minY), endPoint: CGPoint(x: top.maxX, y: top.maxY)))
            c.edge(top, radius: 2.5, .white.opacity(0.7))
            for (y, w) in [(26.0, 14.0), (30.0, 18.0), (34.0, 10.0)] {   // engraved lettering
                c.fill(Path(roundedRect: CGRect(x: 23, y: y, width: w, height: 1.5), cornerRadius: 0.7), with: .color(.black.opacity(0.28)))
            }
            var corner = Path()   // marks the first contact
            corner.addLines([CGPoint(x: 9, y: 54), CGPoint(x: 9, y: 50), CGPoint(x: 13, y: 54)])
            c.fill(corner, with: .style(gold))
        }
    }
}

/// Two memory sticks, one behind the other. Drawn on 64 × 64.
struct MemoryIcon: View {
    var body: some View {
        Canvas { c, size in
            c.scaleBy(x: size.width / 64, y: size.height / 64)
            stick(c, x: 7, y: 11)
            stick(c, x: 2, y: 25)
        }
    }

    private func stick(_ context: GraphicsContext, x: CGFloat, y: CGFloat) {
        var c = context
        c.translateBy(x: x, y: y)
        var shadowed = c
        shadowed.addFilter(.shadow(color: .black.opacity(0.4), radius: 1.5, y: 1.5))
        let r = CGRect(x: 0, y: 0, width: 55, height: 29)
        // A notch in each side and one between the contacts, as on the real thing.
        var shape = Path(roundedRect: r, cornerRadius: 1.8)
        for hole in [CGRect(x: -2, y: 10, width: 4, height: 4), CGRect(x: 53, y: 10, width: 4, height: 4)] {
            shape = shape.subtracting(Path(ellipseIn: hole))
        }
        shape = shape.subtracting(Path(roundedRect: CGRect(x: 30, y: 25, width: 2.4, height: 6), cornerRadius: 1))
        shadowed.fill(shape, with: .style(board))
        c.stroke(shape, with: .color(.black.opacity(0.4)), lineWidth: 0.75)
        c.fill(Path(CGRect(x: 2, y: 0.9, width: 51, height: 0.8)), with: .color(.white.opacity(0.35)))
        for i in 0..<5 {
            let chip = CGRect(x: 4 + CGFloat(i) * 9.7, y: 4.5, width: 8.2, height: 14.5)
            c.fill(chip, radius: 0.9, LinearGradient(colors: [Color(white: 0.36), Color(white: 0.10)], startPoint: .top, endPoint: .bottom))
            c.edge(chip, radius: 0.9, .black.opacity(0.6), width: 0.6)
            c.fill(Path(ellipseIn: CGRect(x: chip.minX + 1.2, y: chip.minY + 1.4, width: 1.3, height: 1.3)), with: .color(.white.opacity(0.45)))
        }
        for i in 0..<18 {
            let p = 2.6 + CGFloat(i) * 2.83
            if p > 28.2, p < 32.6 { continue }   // the notch
            c.fill(CGRect(x: p, y: 22.8, width: 1.9, height: 5.4), radius: 0.4, gold)
        }
    }
}
