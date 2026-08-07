import AppKit

/// A built vessel path plus the geometry callers need to compute the
/// waterline and clip the fill. Coordinates are in a top-left-origin,
/// y-down box of the given size (the view drawing this must be `isFlipped`).
struct VesselGeometry {
    let path: NSBezierPath
    let top: CGFloat
    let bottom: CGFloat
    let left: CGFloat
    let right: CGFloat
    let rule: NSBezierPath.WindingRule
}

/// Builds the glass/jug glyph paths. Ported (proportions and all) from
/// `vessel(shape, w, h)` in icon-studio.html. The studio uses Canvas2D's
/// `quadraticCurveTo`; NSBezierPath only has cubic `curve(to:controlPoint1
/// :controlPoint2:)`, so each quadratic control point is converted to the
/// equivalent cubic pair (standard C1 = P0 + 2/3(Q-P0), C2 = P1 + 2/3(Q-P1)
/// conversion) rather than approximated.
enum VesselPath {
    static func build(shape: ConcreteVesselShape, size: CGSize) -> VesselGeometry {
        switch shape {
        case .glass: return glass(size: size)
        case .jug: return jug(size: size)
        }
    }

    private static func addQuadCurve(_ path: NSBezierPath, from p0: NSPoint, control q: NSPoint, to p1: NSPoint) {
        let c1 = NSPoint(x: p0.x + (2.0 / 3.0) * (q.x - p0.x), y: p0.y + (2.0 / 3.0) * (q.y - p0.y))
        let c2 = NSPoint(x: p1.x + (2.0 / 3.0) * (q.x - p1.x), y: p1.y + (2.0 / 3.0) * (q.y - p1.y))
        path.curve(to: p1, controlPoint1: c1, controlPoint2: c2)
    }

    /// Nonzero (default) winding rule — a plain closed outline.
    private static func glass(size: CGSize) -> VesselGeometry {
        let w = size.width, h = size.height
        let rimL = w * 0.19, rimR = w * 0.81
        let baseL = w * 0.29, baseR = w * 0.71
        let y0 = h * 0.08, y1 = h * 0.95, r = w * 0.07

        let p = NSBezierPath()
        p.move(to: NSPoint(x: rimL, y: y0))

        let afterLeftCorner = NSPoint(x: baseL + r * 0.4, y: y1 - r)
        p.line(to: afterLeftCorner)
        addQuadCurve(p, from: afterLeftCorner, control: NSPoint(x: baseL, y: y1), to: NSPoint(x: baseL + r, y: y1))

        let beforeRightCorner = NSPoint(x: baseR - r, y: y1)
        p.line(to: beforeRightCorner)
        addQuadCurve(p, from: beforeRightCorner, control: NSPoint(x: baseR, y: y1), to: NSPoint(x: baseR - r * 0.4, y: y1 - r))

        p.line(to: NSPoint(x: rimR, y: y0))
        // The clip/fill would implicitly close this, but a stroke only
        // follows the segments it was given — without an explicit close,
        // the glass fills correctly but is missing its top rim when stroked.
        p.close()

        return VesselGeometry(path: p, top: y0, bottom: y1, left: baseL, right: baseR, rule: .nonZero)
    }

    /// Even-odd winding rule — required so the handle's inner loop punches
    /// a hole instead of filling in solid. This is the only jug variant; an
    /// open-notch alternative was tried and dropped, per the reference.
    private static func jug(size: CGSize) -> VesselGeometry {
        let w = size.width, h = size.height
        let capL = w * 0.30, capR = w * 0.53
        let capTop = h * 0.04, capBot = h * 0.16
        let shBot = h * 0.31
        let bodyL = w * 0.17, bodyR = w * 0.84
        let yBase = h * 0.95, rb = w * 0.08

        let p = NSBezierPath()
        p.windingRule = .evenOdd

        p.move(to: NSPoint(x: capL, y: capTop))
        p.line(to: NSPoint(x: capR, y: capTop))
        p.line(to: NSPoint(x: capR, y: capBot))
        p.line(to: NSPoint(x: w * 0.64, y: capBot))
        p.line(to: NSPoint(x: bodyR, y: shBot))

        let afterRightEdge = NSPoint(x: bodyR, y: yBase - rb)
        p.line(to: afterRightEdge)
        addQuadCurve(p, from: afterRightEdge, control: NSPoint(x: bodyR, y: yBase), to: NSPoint(x: bodyR - rb, y: yBase))

        let beforeLeftCorner = NSPoint(x: bodyL + rb, y: yBase)
        p.line(to: beforeLeftCorner)
        addQuadCurve(p, from: beforeLeftCorner, control: NSPoint(x: bodyL, y: yBase), to: NSPoint(x: bodyL, y: yBase - rb))

        p.line(to: NSPoint(x: bodyL, y: shBot))
        p.line(to: NSPoint(x: capL, y: capBot))
        p.close()

        // Handle void — even-odd punches this out of the body.
        let hL = w * 0.63, hR = w * 0.775, hT = h * 0.38, hB = h * 0.58
        p.move(to: NSPoint(x: hL, y: hT))
        p.line(to: NSPoint(x: hL, y: hB))
        p.line(to: NSPoint(x: hR, y: hB))
        p.line(to: NSPoint(x: hR, y: hT))
        p.close()

        return VesselGeometry(path: p, top: capTop, bottom: yBase, left: bodyL, right: bodyR, rule: .evenOdd)
    }
}
