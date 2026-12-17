import SwiftUI

/// The tinkerglass mark (docs/images/mark.svg) without its square: two lenses, the left one carrying the dot.
/// Drawn as vectors so it is sharp at any size. It fills a 380 by 248 box, so give it a height and it keeps
/// that shape.
public struct TinkerglassMark: View {
    public init() {}

    private static let teal = Color(red: 0x5f / 255, green: 0xd4 / 255, blue: 0xc4 / 255)
    private static let blue = Color(red: 0x5a / 255, green: 0xb4 / 255, blue: 0xf0 / 255)

    public var body: some View {
        Canvas { ctx, size in
            // the mark's drawing spans x 66...446 and y 132...380 (rings of radius 104 with a 40 wide stroke)
            let s = min(size.width / 380, size.height / 248)
            ctx.translateBy(x: (size.width - 380 * s) / 2, y: (size.height - 248 * s) / 2)
            ctx.scaleBy(x: s, y: s)
            ctx.translateBy(x: -66, y: -132)

            func ring(_ cx: CGFloat, opacity: Double) {
                let box = CGRect(x: cx - 104, y: 152, width: 208, height: 208)
                var layer = ctx
                layer.opacity = opacity
                layer.stroke(Path(ellipseIn: box),
                             with: .linearGradient(Gradient(colors: [Self.teal, Self.blue]),
                                                   startPoint: CGPoint(x: box.minX, y: box.minY),
                                                   endPoint: CGPoint(x: box.maxX, y: box.maxY)),
                             lineWidth: 40)
            }
            ring(190, opacity: 1)
            ctx.fill(Path(ellipseIn: CGRect(x: 152, y: 218, width: 76, height: 76)), with: .color(Self.teal))
            ring(322, opacity: 0.45)
        }
        .aspectRatio(380.0 / 248.0, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The mark followed by the name, as in docs/images/logo-dark.svg.
public struct TinkerglassLogo: View {
    public var height: CGFloat
    public init(height: CGFloat = 34) { self.height = height }

    public var body: some View {
        HStack(spacing: height * 0.3) {
            TinkerglassMark().frame(height: height)
            Text("tinkerglass")
                .font(.system(size: height * 1.05, weight: .bold))
                .tracking(-0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("tinkerglass")
        .accessibilityAddTraits(.isHeader)
    }
}
