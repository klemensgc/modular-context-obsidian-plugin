// Sygnet receptionOS (SVG) → Resources/StatusIcon.pdf: wektor 12×18 pt, pas kropki 3 pt z lewej, sygnet 9×18 pt
// z prawej, pogrubienie optyczne ±0,12 pt (WP-ONBOARDING2 §2.1). Użycie:
//   xcrun swiftc -O scripts/sygnet-ikona.swift -o /private/tmp/sygnet-ikona && \
//   /private/tmp/sygnet-ikona Resources/brand/rOS_sygnet_black.svg Resources/StatusIcon.pdf
import AppKit
let svg = URL(fileURLWithPath: CommandLine.arguments[1]), out = URL(fileURLWithPath: CommandLine.arguments[2])
guard let img = NSImage(contentsOf: svg) else { exit(1) }
let h: CGFloat = 18, zone: CGFloat = 3, bold: CGFloat = 0.12
let w = h * img.size.width / img.size.height
var box = CGRect(x: 0, y: 0, width: (zone + w).rounded(), height: h)
guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { exit(2) }
ctx.beginPDFPage(nil)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
let s = NSRect(x: zone, y: 0, width: w, height: h)
for (dx, dy) in [(0, 0), (bold, 0), (-bold, 0), (0, bold), (0, -bold)] as [(CGFloat, CGFloat)] {
  img.draw(in: s.offsetBy(dx: dx, dy: dy))
}
NSGraphicsContext.restoreGraphicsState()
ctx.endPDFPage()
ctx.closePDF()
