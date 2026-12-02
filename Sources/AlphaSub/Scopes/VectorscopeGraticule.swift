import Foundation
import CoreGraphics

// MARK: - Where the vectorscope's graticule goes
//
// The marks of a vectorscope crowd each other. A 75 % box, its name, the 100 %
// cross of the same colour, the two axes, the skin line and the ring numbers
// all want the same few points of a panel 145 pt across: the name used to sit
// 14 pt out from its box, which is exactly where the 100 % cross is, and at ×2
// "Yl" and "B" sat on the horizontal axis and read as "Y̶l" and "B-".
//
// So the places are worked out here, as plain geometry the view only draws —
// which is also what lets a test say "no name touches a cross" for every panel
// size instead of someone noticing it on screen.

struct VectorscopeGraticule {

    struct Target: Equatable {
        var name: String
        /// Centre of the 75 % box; nil when the zoom has pushed it off the panel.
        var box: CGPoint?
        /// Centre of the 100 % cross; nil when it is off the panel.
        var cross: CGPoint?
        /// Centre of the name.
        var label: CGPoint
    }

    struct Ring: Equatable {
        /// Saturation, as a fraction of the way to the red 100 % target.
        var fraction: Double
        var radius: CGFloat
        /// Where the ring's number goes; nil when the ring is too near the
        /// edge to carry one.
        var label: CGPoint?
    }

    static let boxHalf: CGFloat = 5
    static let crossHalf: CGFloat = 3
    /// Clear space kept around a name.
    static let clearance: CGFloat = 1.5

    let size: CGSize
    let zoom: Double
    let centre: CGPoint
    let half: CGFloat
    /// The raster's side in points: the trace is plotted in fractions of it.
    let unit: CGFloat
    /// Centre to the red 100 % target, in fractions of the raster.
    let reach: Double
    let rings: [Ring]
    /// The far end of the skin-tone line.
    let skinEnd: CGPoint
    let targets: [Target]

    init(size: CGSize, zoom: Double) {
        self.size = size
        self.zoom = zoom
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let half = min(size.width, size.height) / 2
        let unit = min(size.width, size.height) * zoom
        self.centre = centre
        self.half = half
        self.unit = unit

        let full = ScopeVectorscope.targets(saturation: 1)
        let reach = full.first.map { hypot(Double($0.x) - 0.5, Double($0.y) - 0.5) } ?? 0.5
        self.reach = reach

        var rings: [Ring] = []
        for fraction in [0.25, 0.5, 0.75, 1.0] {
            let r = reach * fraction * unit
            guard r < half * 1.42 else { continue }
            // Each ring says how far out it is — the only reference left when
            // the zoom has pushed the colour boxes off the panel.
            let label = r < half - 8
                ? CGPoint(x: centre.x + r * 0.7071 + 5, y: centre.y + r * 0.7071 + 4)
                : nil
            rings.append(Ring(fraction: fraction, radius: r, label: label))
        }
        self.rings = rings

        let skin = ScopeVectorscope.skinToneDirection
        let skinEnd = CGPoint(x: centre.x + Double(skin.x) * reach * unit,
                              y: centre.y + Double(skin.y) * reach * unit)
        self.skinEnd = skinEnd

        func point(_ target: (name: String, x: Float, y: Float)) -> CGPoint {
            CGPoint(x: centre.x + (Double(target.x) - 0.5) * unit,
                    y: centre.y + (Double(target.y) - 0.5) * unit)
        }
        func onPanel(_ p: CGPoint, margin: CGFloat) -> Bool {
            p.x > margin && p.x < size.width - margin && p.y > margin && p.y < size.height - margin
        }

        let boxes = ScopeVectorscope.targets(saturation: 0.75).map(point)
        let crosses = full.map(point)
        let names = full.map(\.name)

        // Everything a name must stay off: every box and cross that is drawn,
        // not only its own — at some sizes a neighbour's is the nearer one.
        var obstacles: [CGRect] = []
        for p in boxes where onPanel(p, margin: 2) {
            obstacles.append(CGRect(x: p.x - Self.boxHalf, y: p.y - Self.boxHalf,
                                    width: Self.boxHalf * 2, height: Self.boxHalf * 2))
        }
        for p in crosses where onPanel(p, margin: 2) {
            obstacles.append(CGRect(x: p.x - Self.crossHalf, y: p.y - Self.crossHalf,
                                    width: Self.crossHalf * 2, height: Self.crossHalf * 2))
        }
        for ring in rings {
            if let p = ring.label {
                obstacles.append(CGRect(x: p.x - 7, y: p.y - 4, width: 14, height: 8))
            }
        }
        // The two axes, as rectangles with no thickness.
        obstacles.append(CGRect(x: centre.x, y: 0, width: 0, height: size.height))
        obstacles.append(CGRect(x: 0, y: centre.y, width: size.width, height: 0))

        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)

        func isClear(_ rect: CGRect) -> Bool {
            guard bounds.contains(rect) else { return false }
            let padded = rect.insetBy(dx: -Self.clearance, dy: -Self.clearance)
            for obstacle in obstacles where padded.intersects(obstacle) { return false }
            // The skin line, walked two points at a time.
            let length = hypot(skinEnd.x - centre.x, skinEnd.y - centre.y)
            var travelled: CGFloat = 0
            while travelled <= length {
                let t = length > 0 ? travelled / length : 0
                if padded.contains(CGPoint(x: centre.x + (skinEnd.x - centre.x) * t,
                                           y: centre.y + (skinEnd.y - centre.y) * t)) { return false }
                travelled += 2
            }
            return true
        }

        var targets: [Target] = []
        for index in names.indices {
            let name = names[index]
            let box = boxes[index]
            let extent = Self.labelHalfSize(name)
            let dx = box.x - centre.x, dy = box.y - centre.y
            let outward = atan2(dy, dx)
            let cross: CGPoint? = onPanel(crosses[index], margin: 2) ? crosses[index] : nil

            func rect(at p: CGPoint) -> CGRect {
                CGRect(x: p.x - extent.width, y: p.y - extent.height,
                       width: extent.width * 2, height: extent.height * 2)
            }

            guard onPanel(box, margin: 2) else {
                // Off the panel (zoomed in): the name stays, at the edge, in
                // the direction its box lies in — so the hue of a trace can
                // still be read. Turned a few degrees when that direction
                // puts it on an axis, away from the axis.
                let radius = half - 9
                var label = CGPoint(x: centre.x + cos(outward) * radius,
                                    y: centre.y + sin(outward) * radius)
                search: for step in 0...12 {
                    for sign in Self.turnOrder(from: outward) {
                        let angle = outward + sign * Double(step) * 2 * .pi / 180
                        let p = CGPoint(x: centre.x + cos(angle) * radius,
                                        y: centre.y + sin(angle) * radius)
                        if isClear(rect(at: p)) { label = p; break search }
                        if step == 0 { break }
                    }
                }
                targets.append(Target(name: name, box: nil, cross: cross, label: label))
                continue
            }

            // On the panel: the name goes against its box, on whichever side
            // is free — straight out when there is room (a large panel, where
            // the 100 % cross is well clear), otherwise round the box, turning
            // away from the nearer axis first.
            var label: CGPoint?
            search: for gap in [CGFloat(2), 4, 6] {
                for step in 0...6 {
                    for sign in Self.turnOrder(from: outward) {
                        let angle = outward + sign * Double(step) * 30 * .pi / 180
                        let ux = CGFloat(cos(angle)), uy = CGFloat(sin(angle))
                        // The shortest way out in this direction that leaves
                        // `gap` between the name and the box.
                        let alongX = abs(ux) > 1e-6 ? (Self.boxHalf + extent.width + gap) / abs(ux) : .infinity
                        let alongY = abs(uy) > 1e-6 ? (Self.boxHalf + extent.height + gap) / abs(uy) : .infinity
                        let distance = min(alongX, alongY)
                        let p = CGPoint(x: box.x + ux * distance, y: box.y + uy * distance)
                        if isClear(rect(at: p)) { label = p; break search }
                        if step == 0 || step == 6 { break }
                    }
                }
            }
            let length = max(1, hypot(dx, dy))
            targets.append(Target(name: name, box: box, cross: cross,
                                  label: label ?? CGPoint(x: box.x + dx / length * 14,
                                                          y: box.y + dy / length * 14)))
        }
        self.targets = targets
    }

    /// Half the width and height a name takes at the graticule's 9 pt.
    static func labelHalfSize(_ name: String) -> CGSize {
        CGSize(width: name.count > 1 ? 7.5 : 4.5, height: 5)
    }

    /// Which way to turn first from `angle` (radians, y down): away from the
    /// nearer axis, so a name beside an axis moves off it rather than across.
    private static func turnOrder(from angle: Double) -> [Double] {
        let quarter = Double.pi / 2
        let nearest = (angle / quarter).rounded() * quarter
        return angle >= nearest ? [1, -1] : [-1, 1]
    }
}
