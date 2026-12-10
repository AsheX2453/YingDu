import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

@main struct MakeAssets {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func rgb(_ value: Int) -> CGColor {
            CGColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        func image(_ w: Int, _ h: Int, _ filename: String, _ drawing: (CGContext) -> Void) {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            drawing(c)
            let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent(filename) as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, c.makeImage()!, nil)
            precondition(CGImageDestinationFinalize(dest))
        }
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ font: String, _ color: Int, _ c: CGContext) {
            let string = NSAttributedString(string: s, attributes: [.font: NSFont(name: font, size: size) ?? .systemFont(ofSize: size),
                                                                      .foregroundColor: NSColor(cgColor: rgb(color))!])
            c.textMatrix = .identity; c.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(string), c)
        }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Int, _ c: CGContext, radius: CGFloat = 0) {
            c.setFillColor(rgb(color))
            c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius, transform: nil))
            c.fillPath()
        }
        image(1024, 1024, "Icon.png") { c in
            rect(94, 72, 836, 854, 0x123E38, c, radius: 190)
            rect(100, 94, 824, 830, 0x1D5C51, c, radius: 185)
            c.setStrokeColor(rgb(0x9DD8AE)); c.setLineWidth(25); c.setLineCap(.round); c.setLineJoin(.round)
            for (x, y, dx, dy) in [(239, 752, 1, -1),(785, 752,-1,-1),(239,258,1,1),(785,258,-1,1)] {
                c.move(to: CGPoint(x: x+66*dx, y:y)); c.addLine(to: CGPoint(x:x,y:y))
                c.addLine(to: CGPoint(x:x,y:y+66*dy)); c.strokePath()
            }
            text("文", 329, 385, 353, "PingFangSC-Medium", 0xFAF9EA, c)
            rect(400, 321, 226, 15, 0xE9CB81, c, radius: 7)
        }
        image(1440, 900, "Lesson.png") { c in
            let paper = 0xFAF9F4, ink = 0x202F2D, green = 0x225F50, gray = 0x58655F
            rect(0, 0, 1440, 900, paper, c)
            text("MECHANICS", 85, 820, 18, "HelveticaNeue-Bold", green, c)
            text("Force and motion", 82, 731, 69, "Georgia", ink, c)
            text("From a measured force to a prediction of velocity", 86, 675, 27, "Georgia-Italic", gray, c)
            rect(86, 635, 1268, 2, 0xA3B3A6, c)
            text("Known quantities", 86, 571, 32, "Georgia-Bold", ink, c)
            text("A cart has a mass of 2 kg. A constant", 86, 518, 24, "HelveticaNeue", ink, c)
            text("net force of 6 N acts along a straight track.", 86, 483, 24, "HelveticaNeue", ink, c)
            text("Apply Newton's second law to find the", 86, 421, 24, "HelveticaNeue", ink, c)
            text("acceleration of the cart.", 86, 386, 24, "HelveticaNeue", ink, c)
            text("F = ma", 88, 312, 34, "Georgia-Italic", green, c)
            text("a = F / m = 3 m/s²", 88, 255, 34, "Georgia-Italic", green, c)
            text("What the result tells us", 746, 571, 32, "Georgia-Bold", ink, c)
            text("The acceleration is 3 m/s². Each second,", 746, 518, 24, "HelveticaNeue", ink, c)
            text("the velocity increases by 3 m/s.", 746, 483, 24, "HelveticaNeue", ink, c)
            text("The cart starts from rest. Use this acceleration", 746, 421, 24, "HelveticaNeue", ink, c)
            text("to predict its velocity after 4 s.", 746, 386, 24, "HelveticaNeue", ink, c)
            text("v = at = 12 m/s", 746, 312, 34, "Georgia-Italic", green, c)
            // Force diagram and velocity table have fixed positions for rendering checks.
            rect(88, 159, 493, 3, gray, c)
            rect(196, 184, 126, 52, 0xADCDB7, c, radius: 7)
            c.setFillColor(rgb(ink))
            for x in [210, 281] { c.fillEllipse(in: CGRect(x: x, y: 161, width: 25, height: 25)) }
            rect(323, 204, 128, 4, green, c)
            c.setFillColor(rgb(green)); c.move(to: CGPoint(x:460,y:206)); c.addLine(to: CGPoint(x:438,y:216))
            c.addLine(to: CGPoint(x:438,y:196)); c.fillPath()
            text("6 N", 370, 221, 20, "HelveticaNeue-Medium", green, c)
            text("Time (s)", 748, 229, 19, "HelveticaNeue-Medium", gray, c)
            text("Velocity (m/s)", 1025, 229, 19, "HelveticaNeue-Medium", gray, c)
            rect(746, 211, 551, 1, gray, c)
            for (i, v) in [("0","0"),("2","6"),("4","12")].enumerated() {
                let y = CGFloat(179 - i * 36)
                text(v.0, 748, y, 22, "HelveticaNeue", ink, c); text(v.1, 1026, y, 22, "HelveticaNeue", ink, c)
                rect(746, y - 12, 551, 1, 0xD0D6CE, c)
            }
        }
    }
}
