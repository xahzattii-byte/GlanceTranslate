import AppKit

@main
struct IconMaker {
    static func main() throws {
        let canvas: CGFloat = 1024
        let image = NSImage(size: NSSize(width: canvas, height: canvas))
        image.lockFocus()

        let bounds = NSRect(x: 0, y: 0, width: canvas, height: canvas)
        NSColor.clear.setFill()
        bounds.fill()

        let shape = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 72, dy: 72),
            xRadius: 220,
            yRadius: 220
        )
        let gradient = NSGradient(
            colors: [
                NSColor(calibratedRed: 0.26, green: 0.52, blue: 0.98, alpha: 1),
                NSColor(calibratedRed: 0.55, green: 0.36, blue: 0.94, alpha: 1)
            ],
            atLocations: [0, 1],
            colorSpace: .deviceRGB
        )
        gradient?.draw(in: shape, angle: -45)

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 460, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let text = NSAttributedString(string: "译", attributes: attributes)
        let textSize = text.size()
        text.draw(at: NSPoint(
            x: (canvas - textSize.width) / 2,
            y: (canvas - textSize.height) / 2 + 12
        ))

        image.unlockFocus()

        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "IconMaker", code: 1, userInfo: nil)
        }
        let output = CommandLine.arguments.count > 1
            ? CommandLine.arguments[1]
            : "/tmp/gt_icon_1024.png"
        try png.write(to: URL(fileURLWithPath: output))
        print("icon written: \(output)")
    }
}
