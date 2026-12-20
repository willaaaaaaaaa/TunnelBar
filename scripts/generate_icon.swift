import CoreGraphics
import Foundation
import ImageIO

let args = Array(CommandLine.arguments.dropFirst())
var outputPath = "assets/AppIcon.png"
var index = 0
while index < args.count {
    switch args[index] {
    case "--output", "-o":
        guard index + 1 < args.count else {
            fputs("Missing value for \(args[index])\n", stderr)
            exit(2)
        }
        outputPath = args[index + 1]
        index += 2
    case "--help", "-h":
        print("Usage: swift scripts/generate_icon.swift [--output <path>]")
        exit(0)
    default:
        fputs("Unknown argument: \(args[index])\n", stderr)
        exit(2)
    }
}

let size: CGFloat = 1024
let centerX: CGFloat = size * 0.5
let baselineY: CGFloat = 308
let colorSpace = CGColorSpaceCreateDeviceRGB()

guard let ctx = CGContext(
    data: nil,
    width: Int(size),
    height: Int(size),
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
) else {
    fatalError("Failed to create graphics context")
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

let inset: CGFloat = 44
let bgRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let cornerRadius: CGFloat = 212
let bgPath = CGPath(roundedRect: bgRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

ctx.saveGState()
ctx.addPath(bgPath)
ctx.clip()

let bgGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.055, green: 0.098, blue: 0.188, alpha: 1.0),
        CGColor(red: 0.036, green: 0.068, blue: 0.138, alpha: 1.0),
        CGColor(red: 0.018, green: 0.032, blue: 0.072, alpha: 1.0),
    ] as CFArray,
    locations: [0.0, 0.52, 1.0]
)!
ctx.drawLinearGradient(
    bgGradient,
    start: CGPoint(x: centerX, y: bgRect.maxY),
    end: CGPoint(x: centerX, y: bgRect.minY),
    options: []
)

let sheenCenter = CGPoint(x: centerX, y: size * 0.89)
let sheenGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.36, green: 0.64, blue: 0.96, alpha: 0.24),
        CGColor(red: 0.22, green: 0.44, blue: 0.78, alpha: 0.08),
        CGColor(red: 0.10, green: 0.20, blue: 0.40, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawRadialGradient(
    sheenGradient,
    startCenter: sheenCenter,
    startRadius: 0,
    endCenter: sheenCenter,
    endRadius: size * 0.56,
    options: [.drawsBeforeStartLocation]
)

let portalGlowCenter = CGPoint(x: centerX, y: 452)
let depthGlow = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.16, green: 0.92, blue: 0.78, alpha: 0.42),
        CGColor(red: 0.08, green: 0.66, blue: 0.88, alpha: 0.22),
        CGColor(red: 0.04, green: 0.28, blue: 0.48, alpha: 0.06),
        CGColor(red: 0.02, green: 0.08, blue: 0.18, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.32, 0.68, 1.0]
)!
ctx.drawRadialGradient(
    depthGlow,
    startCenter: portalGlowCenter,
    startRadius: 24,
    endCenter: portalGlowCenter,
    endRadius: 440,
    options: [.drawsBeforeStartLocation]
)

let floorRect = CGRect(x: bgRect.minX, y: bgRect.minY, width: bgRect.width, height: baselineY - bgRect.minY)
let floorGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.07, green: 0.13, blue: 0.23, alpha: 0.88),
        CGColor(red: 0.02, green: 0.04, blue: 0.09, alpha: 0.96),
    ] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.saveGState()
ctx.clip(to: floorRect)
ctx.drawLinearGradient(
    floorGradient,
    start: CGPoint(x: centerX, y: baselineY),
    end: CGPoint(x: centerX, y: bgRect.minY),
    options: []
)
ctx.restoreGState()

let beamTopHalf: CGFloat = 132
let beamBottomHalf: CGFloat = 256
let beamBottomY: CGFloat = 104
let beamPath = CGMutablePath()
beamPath.move(to: CGPoint(x: centerX - beamTopHalf, y: baselineY))
beamPath.addLine(to: CGPoint(x: centerX + beamTopHalf, y: baselineY))
beamPath.addLine(to: CGPoint(x: centerX + beamBottomHalf, y: beamBottomY))
beamPath.addLine(to: CGPoint(x: centerX - beamBottomHalf, y: beamBottomY))
beamPath.closeSubpath()

ctx.saveGState()
ctx.addPath(beamPath)
ctx.clip()
let floorBeamGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.28, green: 0.96, blue: 0.84, alpha: 0.48),
        CGColor(red: 0.14, green: 0.80, blue: 0.88, alpha: 0.22),
        CGColor(red: 0.06, green: 0.44, blue: 0.64, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.52, 1.0]
)!
ctx.drawLinearGradient(
    floorBeamGradient,
    start: CGPoint(x: centerX, y: baselineY),
    end: CGPoint(x: centerX, y: beamBottomY),
    options: []
)

let floorCoreGlow = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.66, green: 1.0, blue: 0.94, alpha: 0.54),
        CGColor(red: 0.22, green: 0.92, blue: 0.82, alpha: 0.18),
        CGColor(red: 0.10, green: 0.64, blue: 0.78, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.48, 1.0]
)!
ctx.drawRadialGradient(
    floorCoreGlow,
    startCenter: CGPoint(x: centerX, y: baselineY),
    startRadius: 0,
    endCenter: CGPoint(x: centerX, y: baselineY - 76),
    endRadius: 170,
    options: [.drawsBeforeStartLocation]
)
ctx.restoreGState()

let innerCoreRadius: CGFloat = 126
let innerCoreSpringY: CGFloat = 486
let innerCorePath = makeArchPath(
    centerX: centerX,
    baselineY: baselineY,
    springY: innerCoreSpringY,
    radius: innerCoreRadius
)

ctx.saveGState()
ctx.addPath(innerCorePath)
ctx.clip()
let innerCoreGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.08, green: 0.58, blue: 0.86, alpha: 1.0),
        CGColor(red: 0.14, green: 0.84, blue: 0.76, alpha: 1.0),
        CGColor(red: 0.46, green: 0.98, blue: 0.88, alpha: 1.0),
        CGColor(red: 0.88, green: 1.0, blue: 0.97, alpha: 1.0),
    ] as CFArray,
    locations: [0.0, 0.36, 0.72, 1.0]
)!
ctx.drawLinearGradient(
    innerCoreGradient,
    start: CGPoint(x: centerX, y: innerCoreSpringY + innerCoreRadius),
    end: CGPoint(x: centerX, y: baselineY),
    options: []
)

let deepArchPath = makeArchPath(
    centerX: centerX,
    baselineY: baselineY,
    springY: 454,
    radius: 76
)
ctx.addPath(deepArchPath)
ctx.setFillColor(CGColor(red: 0.88, green: 1.0, blue: 0.98, alpha: 0.36))
ctx.fillPath()
ctx.restoreGState()

let innerBloomCenter = CGPoint(x: centerX, y: 392)
let innerBloom = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.55, green: 1.0, blue: 0.92, alpha: 0.42),
        CGColor(red: 0.16, green: 0.88, blue: 0.78, alpha: 0.14),
        CGColor(red: 0.10, green: 0.60, blue: 0.82, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawRadialGradient(
    innerBloom,
    startCenter: innerBloomCenter,
    startRadius: 10,
    endCenter: innerBloomCenter,
    endRadius: 215,
    options: []
)

let midOuterRadius: CGFloat = 212
let midOuterSpringY: CGFloat = 516
let midInnerRadius: CGFloat = innerCoreRadius
let midInnerSpringY: CGFloat = innerCoreSpringY
let midRingPath = makeArchRingPath(
    centerX: centerX,
    baselineY: baselineY,
    outerSpringY: midOuterSpringY,
    outerRadius: midOuterRadius,
    innerSpringY: midInnerSpringY,
    innerRadius: midInnerRadius
)

ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -10),
    blur: 26,
    color: CGColor(red: 0.0, green: 0.04, blue: 0.10, alpha: 0.62)
)
ctx.addPath(midRingPath)
ctx.setFillColor(CGColor(red: 0.10, green: 0.24, blue: 0.36, alpha: 1.0))
ctx.fillPath(using: .evenOdd)
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(midRingPath)
ctx.clip(using: .evenOdd)
let midArchGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.30, green: 0.58, blue: 0.72, alpha: 1.0),
        CGColor(red: 0.14, green: 0.32, blue: 0.46, alpha: 1.0),
        CGColor(red: 0.07, green: 0.16, blue: 0.27, alpha: 1.0),
    ] as CFArray,
    locations: [0.0, 0.48, 1.0]
)!
ctx.drawLinearGradient(
    midArchGradient,
    start: CGPoint(x: centerX, y: midOuterSpringY + midOuterRadius),
    end: CGPoint(x: centerX, y: baselineY),
    options: []
)
ctx.restoreGState()

let innerRimPath = makeArchStrokePath(
    centerX: centerX,
    baselineY: baselineY,
    springY: midInnerSpringY,
    radius: midInnerRadius
)
ctx.saveGState()
ctx.addPath(innerRimPath)
ctx.setStrokeColor(CGColor(red: 0.56, green: 1.0, blue: 0.92, alpha: 0.90))
ctx.setLineWidth(5.5)
ctx.setLineCap(.butt)
ctx.strokePath()
ctx.restoreGState()

let midOuterRimPath = makeArchStrokePath(
    centerX: centerX,
    baselineY: baselineY,
    springY: midOuterSpringY,
    radius: midOuterRadius
)
ctx.saveGState()
ctx.addPath(midOuterRimPath)
ctx.setStrokeColor(CGColor(red: 0.52, green: 0.86, blue: 0.98, alpha: 0.42))
ctx.setLineWidth(4.0)
ctx.setLineCap(.butt)
ctx.strokePath()
ctx.restoreGState()

let outerRadius: CGFloat = 310
let outerSpringY: CGFloat = 546
let outerInnerRadius: CGFloat = 232
let outerInnerSpringY: CGFloat = 528
let outerRingPath = makeArchRingPath(
    centerX: centerX,
    baselineY: baselineY,
    outerSpringY: outerSpringY,
    outerRadius: outerRadius,
    innerSpringY: outerInnerSpringY,
    innerRadius: outerInnerRadius
)

ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -14),
    blur: 36,
    color: CGColor(red: 0.0, green: 0.02, blue: 0.06, alpha: 0.68)
)
ctx.addPath(outerRingPath)
ctx.setFillColor(CGColor(red: 0.16, green: 0.24, blue: 0.36, alpha: 1.0))
ctx.fillPath(using: .evenOdd)
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(outerRingPath)
ctx.clip(using: .evenOdd)
let outerArchGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.78, green: 0.86, blue: 0.96, alpha: 1.0),
        CGColor(red: 0.44, green: 0.56, blue: 0.72, alpha: 1.0),
        CGColor(red: 0.22, green: 0.32, blue: 0.46, alpha: 1.0),
        CGColor(red: 0.12, green: 0.20, blue: 0.32, alpha: 1.0),
    ] as CFArray,
    locations: [0.0, 0.34, 0.72, 1.0]
)!
ctx.drawLinearGradient(
    outerArchGradient,
    start: CGPoint(x: centerX, y: outerSpringY + outerRadius),
    end: CGPoint(x: centerX, y: baselineY),
    options: []
)

let bounceGlow = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.24, green: 0.92, blue: 0.82, alpha: 0.28),
        CGColor(red: 0.24, green: 0.92, blue: 0.82, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawRadialGradient(
    bounceGlow,
    startCenter: CGPoint(x: centerX, y: 470),
    startRadius: 190,
    endCenter: CGPoint(x: centerX, y: 470),
    endRadius: 290,
    options: []
)
ctx.restoreGState()

let outerTopRimPath = makeArchStrokePath(
    centerX: centerX,
    baselineY: baselineY,
    springY: outerSpringY,
    radius: outerRadius - 2.5
)
ctx.saveGState()
ctx.addPath(outerTopRimPath)
ctx.setStrokeColor(CGColor(red: 0.95, green: 0.98, blue: 1.0, alpha: 0.52))
ctx.setLineWidth(5.5)
ctx.setLineCap(.butt)
ctx.strokePath()
ctx.restoreGState()

let outerInnerRimPath = makeArchStrokePath(
    centerX: centerX,
    baselineY: baselineY,
    springY: outerInnerSpringY,
    radius: outerInnerRadius + 1.5
)
ctx.saveGState()
ctx.addPath(outerInnerRimPath)
ctx.setStrokeColor(CGColor(red: 0.32, green: 0.86, blue: 0.96, alpha: 0.68))
ctx.setLineWidth(4.5)
ctx.setLineCap(.butt)
ctx.strokePath()
ctx.restoreGState()

let railPath = CGMutablePath()
railPath.move(to: CGPoint(x: 152, y: baselineY))
railPath.addLine(to: CGPoint(x: 872, y: baselineY))
ctx.saveGState()
ctx.addPath(railPath)
ctx.setLineWidth(11)
ctx.setLineCap(.round)
ctx.replacePathWithStrokedPath()
ctx.clip()
let railGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.26, green: 0.36, blue: 0.50, alpha: 0.42),
        CGColor(red: 0.42, green: 0.86, blue: 0.92, alpha: 0.92),
        CGColor(red: 0.82, green: 1.0, blue: 0.96, alpha: 1.0),
        CGColor(red: 0.42, green: 0.86, blue: 0.92, alpha: 0.92),
        CGColor(red: 0.26, green: 0.36, blue: 0.50, alpha: 0.42),
    ] as CFArray,
    locations: [0.0, 0.32, 0.50, 0.68, 1.0]
)!
ctx.drawLinearGradient(
    railGradient,
    start: CGPoint(x: 152, y: baselineY),
    end: CGPoint(x: 872, y: baselineY),
    options: []
)
ctx.restoreGState()

let beaconCenter = CGPoint(x: centerX, y: 196)
let beaconHalo = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.24, green: 0.98, blue: 0.84, alpha: 0.72),
        CGColor(red: 0.12, green: 0.76, blue: 0.88, alpha: 0.26),
        CGColor(red: 0.08, green: 0.50, blue: 0.74, alpha: 0.0),
    ] as CFArray,
    locations: [0.0, 0.42, 1.0]
)!
ctx.drawRadialGradient(
    beaconHalo,
    startCenter: beaconCenter,
    startRadius: 8,
    endCenter: beaconCenter,
    endRadius: 112,
    options: []
)

let ringRadius: CGFloat = 46
ctx.addPath(CGPath(
    ellipseIn: CGRect(x: beaconCenter.x - ringRadius, y: beaconCenter.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2),
    transform: nil
))
ctx.setStrokeColor(CGColor(red: 0.48, green: 0.98, blue: 0.90, alpha: 0.52))
ctx.setLineWidth(4.5)
ctx.strokePath()

let orbRadius: CGFloat = 28
let orbRect = CGRect(x: beaconCenter.x - orbRadius, y: beaconCenter.y - orbRadius, width: orbRadius * 2, height: orbRadius * 2)
ctx.saveGState()
ctx.addPath(CGPath(ellipseIn: orbRect, transform: nil))
ctx.clip()
let orbGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.86, green: 1.0, blue: 0.97, alpha: 1.0),
        CGColor(red: 0.24, green: 0.94, blue: 0.82, alpha: 1.0),
        CGColor(red: 0.08, green: 0.66, blue: 0.76, alpha: 1.0),
    ] as CFArray,
    locations: [0.0, 0.55, 1.0]
)!
ctx.drawRadialGradient(
    orbGradient,
    startCenter: CGPoint(x: beaconCenter.x, y: beaconCenter.y + 7),
    startRadius: 2,
    endCenter: beaconCenter,
    endRadius: orbRadius,
    options: [.drawsAfterEndLocation]
)
ctx.restoreGState()

let coreDotRadius: CGFloat = 11
ctx.addPath(CGPath(
    ellipseIn: CGRect(x: beaconCenter.x - coreDotRadius, y: beaconCenter.y - coreDotRadius, width: coreDotRadius * 2, height: coreDotRadius * 2),
    transform: nil
))
ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.96))
ctx.fillPath()

ctx.restoreGState()

let borderRect = bgRect.insetBy(dx: 3, dy: 3)
let borderPath = CGPath(roundedRect: borderRect, cornerWidth: cornerRadius - 3, cornerHeight: cornerRadius - 3, transform: nil)
ctx.saveGState()
ctx.addPath(borderPath)
ctx.setLineWidth(5)
ctx.replacePathWithStrokedPath()
ctx.clip()
let borderGradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.84, green: 0.94, blue: 1.0, alpha: 0.28),
        CGColor(red: 0.52, green: 0.76, blue: 0.94, alpha: 0.14),
        CGColor(red: 0.30, green: 0.74, blue: 0.82, alpha: 0.20),
    ] as CFArray,
    locations: [0.0, 0.55, 1.0]
)!
ctx.drawLinearGradient(
    borderGradient,
    start: CGPoint(x: centerX, y: borderRect.maxY),
    end: CGPoint(x: centerX, y: borderRect.minY),
    options: []
)
ctx.restoreGState()

guard let cgImage = ctx.makeImage() else {
    fatalError("Failed to render icon image")
}

let outputURL: URL = if outputPath.hasPrefix("/") {
    URL(fileURLWithPath: outputPath)
} else {
    URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(outputPath)
}

try FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, "public.png" as CFString, 1, nil) else {
    fatalError("Failed to create PNG destination at \(outputURL.path)")
}
CGImageDestinationAddImage(dest, cgImage, nil)
guard CGImageDestinationFinalize(dest) else {
    fatalError("Failed to write PNG to \(outputURL.path)")
}
print("Generated icon: \(outputURL.path)")

func makeArchPath(centerX: CGFloat, baselineY: CGFloat, springY: CGFloat, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: centerX - radius, y: baselineY))
    path.addLine(to: CGPoint(x: centerX - radius, y: springY))
    path.addArc(
        center: CGPoint(x: centerX, y: springY),
        radius: radius,
        startAngle: .pi,
        endAngle: 0,
        clockwise: true
    )
    path.addLine(to: CGPoint(x: centerX + radius, y: baselineY))
    path.closeSubpath()
    return path
}

func makeArchStrokePath(centerX: CGFloat, baselineY: CGFloat, springY: CGFloat, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: centerX - radius, y: baselineY))
    path.addLine(to: CGPoint(x: centerX - radius, y: springY))
    path.addArc(
        center: CGPoint(x: centerX, y: springY),
        radius: radius,
        startAngle: .pi,
        endAngle: 0,
        clockwise: true
    )
    path.addLine(to: CGPoint(x: centerX + radius, y: baselineY))
    return path
}

func makeArchRingPath(
    centerX: CGFloat,
    baselineY: CGFloat,
    outerSpringY: CGFloat,
    outerRadius: CGFloat,
    innerSpringY: CGFloat,
    innerRadius: CGFloat
) -> CGPath {
    let combined = CGMutablePath()
    combined.addPath(makeArchPath(centerX: centerX, baselineY: baselineY, springY: outerSpringY, radius: outerRadius))
    combined.addPath(makeArchPath(centerX: centerX, baselineY: baselineY, springY: innerSpringY, radius: innerRadius))
    return combined
}
