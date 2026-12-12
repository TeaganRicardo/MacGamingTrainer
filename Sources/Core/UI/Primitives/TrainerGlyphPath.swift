import SwiftUI

/// Artwork uses a top-left origin on a 24-unit square. Cutouts stay transparent
/// under any foreground, background or inactive opacity.
struct TrainerGlyphPath {
    private(set) var path = Path()

    private mutating func paint(_ shape: Path, cut: Bool = false) {
        if cut {
            path = path.subtracting(shape)
        } else {
            path = path.isEmpty ? shape : path.union(shape)
        }
    }

    private mutating func rect(
        _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat = 0, cut: Bool = false
    ) {
        paint(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius), cut: cut)
    }
    private mutating func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, cut: Bool = false) {
        paint(Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h)), cut: cut)
    }
    private mutating func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, cut: Bool = false) {
        oval(x - r, y - r, 2 * r, 2 * r, cut: cut)
    }
    private mutating func poly(_ points: [(CGFloat, CGFloat)], cut: Bool = false) {
        var p = Path()
        p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        p.closeSubpath()
        paint(p, cut: cut)
    }
    private mutating func line(_ points: [(CGFloat, CGFloat)], _ width: CGFloat = 3, cut: Bool = false) {
        var p = Path()
        p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        paint(p.strokedPath(.init(lineWidth: width, lineCap: .round, lineJoin: .round)), cut: cut)
    }
    private mutating func arc(
        _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ start: Double, _ end: Double, _ width: CGFloat,
        cut: Bool = false
    ) {
        var p = Path()
        p.addArc(
            center: CGPoint(x: x, y: y), radius: r, startAngle: .degrees(start), endAngle: .degrees(end),
            clockwise: false)
        paint(p.strokedPath(.init(lineWidth: width, lineCap: .round)), cut: cut)
    }
    private mutating func star(
        _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ inner: CGFloat, _ count: Int, cut: Bool = false
    ) {
        var points: [(CGFloat, CGFloat)] = []
        for i in 0..<(2 * count) {
            let angle = CGFloat(i) * .pi / CGFloat(count) - .pi / 2
            let r = i.isMultiple(of: 2) ? radius : inner
            points.append((x + r * cos(angle), y + r * sin(angle)))
        }
        poly(points, cut: cut)
    }

    init(_ icon: TrainerSemanticIcon, small: Bool) {
        switch icon {
        // Health, defense and impact
        case .heart, .enemyHeart, .cappedHeart:
            var heart = Path()
            heart.move(to: CGPoint(x: 12, y: 21.1))
            heart.addCurve(
                to: CGPoint(x: 2.6, y: 9), control1: CGPoint(x: 10.8, y: 20.4), control2: CGPoint(x: 2.6, y: 14.2))
            heart.addCurve(
                to: CGPoint(x: 12, y: 5.35), control1: CGPoint(x: 2.6, y: 3.6), control2: CGPoint(x: 8.5, y: 1.45))
            heart.addCurve(
                to: CGPoint(x: 21.4, y: 9), control1: CGPoint(x: 15.5, y: 1.45), control2: CGPoint(x: 21.4, y: 3.6)
            )
            heart.addCurve(
                to: CGPoint(x: 12, y: 21.1), control1: CGPoint(x: 21.4, y: 14.2),
                control2: CGPoint(x: 13.2, y: 20.4))
            heart.closeSubpath()
            if icon == .cappedHeart {
                rect(4, 1.5, 16, 3, 1.5)
                paint(heart.applying(.init(translationX: 1.2, y: 3.8).scaledBy(x: 0.9, y: 0.85)))
            } else {
                paint(heart)
                if icon == .enemyHeart {
                    paint(heart.applying(.init(translationX: 4.08, y: 3.58).scaledBy(x: 0.66, y: 0.66)), cut: true)
                }
            }
        case .shield, .medicalShield, .leafShield, .inwardShield:
            var shield = Path()
            shield.move(to: CGPoint(x: 12, y: 2.2))
            shield.addLine(to: CGPoint(x: 20.1, y: 5.1))
            shield.addLine(to: CGPoint(x: 20.1, y: 11.3))
            shield.addQuadCurve(to: CGPoint(x: 12, y: 21.8), control: CGPoint(x: 20, y: 18.4))
            shield.addQuadCurve(to: CGPoint(x: 3.9, y: 11.3), control: CGPoint(x: 4, y: 18.4))
            shield.addLine(to: CGPoint(x: 3.9, y: 5.1))
            shield.closeSubpath()
            paint(shield)
            if icon == .medicalShield {
                rect(10.4, 6.6, 3.2, 9.6, cut: true)
                rect(7.2, 9.8, 9.6, 3.2, cut: true)
            } else if icon == .inwardShield {
                line([(12, 4), (12, 14)], 3, cut: true)
                line([(8, 11), (12, 15), (16, 11)], 3, cut: true)
            } else if icon == .leafShield {
                poly([(7.5, 15.8), (9, 9.5), (16.8, 6.2), (15.5, 13.1)], cut: true)
            }
        case .armor:
            poly([
                (2, 6), (7, 2), (10, 6), (14, 6), (17, 2), (22, 6), (21, 11), (18, 10), (18, 19), (12, 22),
                (6, 19), (6, 10), (3, 11),
            ])
        case .burst, .enemyBurst, .hit:
            star(12, 12, 10.8, 6.5, 7)
            if icon == .enemyBurst { dot(12, 12, 4.05, cut: true) }
            if icon == .hit { poly([(1, 6), (14, 12), (1, 13)], cut: true) }
        case .sharpStar:
            star(12, 12, 11, 5.3, 6)
            star(12, 12, 3.4, 2.4, 4, cut: true)
        case .sector:
            var wedge = Path()
            wedge.move(to: CGPoint(x: 12, y: 20.5))
            wedge.addLine(to: CGPoint(x: 1.5, y: 8.3))
            wedge.addQuadCurve(to: CGPoint(x: 22.5, y: 8.3), control: CGPoint(x: 12, y: -0.2))
            wedge.closeSubpath()
            paint(wedge)
        case .waves:
            for r in [6.25, 13.4] { arc(12, 19.8, r, 229, 311, 4.1) }
        case .bolt:
            poly([(13, 1.8), (20, 1.8), (14, 9.8), (20, 9.8), (6, 22.4), (9.7, 13.7), (3.9, 13.7)])
        case .dash:
            for x in [3.3, 12.5] { line([(x, 6.2), (x + 5.9, 12), (x, 17.8)], 3.8) }
        case .slashes:
            for x in [1.5, 10.5] { poly([(x, 20), (x + 4, 9), (x + 12, 3), (x + 6, 16)]) }
        case .trails:
            for y in [6.0, 12, 18] { line([(y == 12 ? 3 : 7, y), (y == 12 ? 17 : 21, y)], 3.4) }
        case .comet:
            dot(8, 15, 6.1)
            line([(9, 8), (15, 3)], 3)
            line([(16, 13), (21, 8)], 3)
        case .shoe, .wingedShoe:
            poly([(2, 10), (8, 9), (11, 12), (14, 11), (17, 14), (22, 15), (22, 19), (4, 19)])
            if icon == .wingedShoe {
                poly([(1, 2), (16, 3), (10, 8), (5, 8)])
            } else if !small {
                line([(3, 6), (8, 5)], 2.7)
            }
        case .stand:
            dot(12, 5, 3.1)
            line([(12, 10), (12, 14)], 5)
            line([(8, 18), (12, 12), (16, 18)], 3.7)
            rect(2, 20, 20, 2.5, 1)
        case .walk, .dodge:
            let offset: CGFloat = icon == .walk ? 0 : 3
            dot(13 + offset, 4.6, 3)
            line([(6 + offset, 12), (11 + offset, 9), (15 + offset, 12), (18 + offset, 11)], 3.1)
            line([(12 + offset, 9), (10 + offset, 14), (6 + offset, 20.5)], 3.8)
            line([(10 + offset, 14), (15 + offset, 16), (17 + offset, 20.5)], 3.6)
            if icon == .dodge {
                line([(3, 7), (8, 5)], 2.8)
                line([(2.5, 13), (5, 12)], 2.6)
            }
        case .jump:
            for y in [3.8, 12.8] { line([(5, y + 6), (12, y), (19, y + 6)], 4) }
        case .move:
            poly([
                (12, 1), (17, 6.5), (14, 6.5), (14, 10), (17.5, 10), (17.5, 7), (23, 12), (17.5, 17), (17.5, 14),
                (14, 14), (14, 17.5), (17, 17.5), (12, 23), (7, 17.5), (10, 17.5), (10, 14), (6.5, 14), (6.5, 17),
                (1, 12), (6.5, 7), (6.5, 10), (10, 10), (10, 6.5), (7, 6.5),
            ])
        case .eyeOff:
            var eye = Path()
            eye.move(to: CGPoint(x: 1, y: 12))
            eye.addQuadCurve(to: CGPoint(x: 23, y: 12), control: CGPoint(x: 12, y: -3))
            eye.addQuadCurve(to: CGPoint(x: 1, y: 12), control: CGPoint(x: 12, y: 27))
            paint(eye)
            dot(12, 12, 4, cut: true)
            line([(4, 4), (20, 20)], 6, cut: true)
            line([(4, 4), (20, 20)], 2.9)
        case .claws:
            for x in [1.5, 8.5, 15.5] { poly([(x, 21), (x + 2, 7), (x + 7, 3), (x + 4.5, 17)]) }
        case .fork:
            line([(5, 4), (5, 9), (12, 14), (19, 9), (19, 4)], 3.6)
            poly([(6, 16), (12, 10), (18, 16), (12, 22)])
        // Time and energy
        case .timer, .timerOff:
            dot(12, 13.5, 8.8)
            rect(8.6, 1.1, 6.8, 2.5, 0.7)
            if icon == .timer {
                line([(12, 13.5), (15.3, 10.2)], 2.65, cut: true)
            } else {
                line([(4, 21), (20, 6)], 3.4, cut: true)
            }
        case .pause:
            dot(12, 12, 9.6)
            for x in [7.5, 13.5] { rect(x, 7, 3, 10, 0.7, cut: true) }
        case .hourglass:
            poly([(4, 2), (20, 2), (20, 6), (14, 12), (20, 18), (20, 22), (4, 22), (4, 18), (10, 12), (4, 6)])
            poly([(7, 5), (17, 5), (12, 10)], cut: true)
        case .gauge, .fullGauge:
            arc(12, 12, 8.1, 135, icon == .gauge ? 266 : 405, 4)
            if icon == .gauge { arc(12, 12, 8.1, -54, 45, 2) }
            poly([(12, 7), (16, 7), (13, 12), (16, 12), (9, 19), (11, 14), (8, 14)])
        case .speedometer:
            arc(12, 14, 8.5, 150, 390, 3.6)
            dot(12, 15, 3)
            line([(12, 15), (16, 10)], 2.8)
        case .drop, .notchedDrop, .drops:
            var drop = Path()
            drop.move(to: CGPoint(x: 12, y: 1.5))
            drop.addCurve(
                to: CGPoint(x: 12, y: 22), control1: CGPoint(x: 8, y: 7), control2: CGPoint(x: -3, y: 21))
            drop.addCurve(
                to: CGPoint(x: 12, y: 1.5), control1: CGPoint(x: 27, y: 21), control2: CGPoint(x: 16, y: 7))
            if icon == .drops {
                paint(drop.applying(.init(translationX: 4, y: 0).scaledBy(x: 0.86, y: 0.86)))
                paint(drop.applying(.init(translationX: -0.5, y: 12).scaledBy(x: 0.44, y: 0.44)))
            } else {
                paint(drop)
                if icon == .notchedDrop { poly([(7, 23), (12, 15), (17, 23)], cut: true) }
            }
        case .field, .wideField:
            oval(1.2, 5.2, 21.6, 13.6)
            if icon == .field { oval(5, 8.7, 14, 6.6, cut: true) }
        case .moon, .moonCharge:
            dot(12, 12, 9.6)
            dot(16.8, 8, 8.5, cut: true)
            if icon == .moonCharge { arc(12, 12, 8.5, -66, 6, 3.2) }
        case .charges:
            for x in [4.5, 12.0, 19.5] { poly([(x - 3, 12), (x, 5), (x + 3, 12), (x, 19)]) }
        // Currency, resources and inventory
        case .coin:
            dot(12, 12, 9.6)
            dot(12, 12, 6.3, cut: true)
            dot(12, 12, small ? 3.6 : 4)
        case .coinStacks:
            for (x, n) in [(2.0, 2), (13.0, 3)] {
                for i in 0..<n { rect(x, 16 - CGFloat(i) * 6, 9, 4, 1.6) }
            }
        case .dice:
            rect(3, 3, 18, 18, 3.7)
            for x in [7.1, 12, 16.9] { dot(x, x, small ? 2.1 : 1.95, cut: true) }
        case .crystal, .addCrystal, .dropCrystal:
            let y: CGFloat = icon == .dropCrystal ? 10 : 12
            poly([(12, y - 9), (21, y), (12, y + 9), (3, y)])
            if icon == .addCrystal {
                rect(10.4, 7, 3.2, 10, cut: true)
                rect(7, 10.4, 10, 3.2, cut: true)
            } else if icon == .dropCrystal {
                rect(4, 20, 16, 3, 1)
            }
        case .crystals:
            poly([(2, 9), (6, 5), (10, 10), (10, 20), (3, 17)])
            poly([(12, 7), (18, 2), (22, 9), (19, 19), (12, 21)])
        case .shard:
            poly([(12, 1), (19, 8), (20, 14), (16, 21), (10, 23), (4, 16), (5, 9)])
        case .gem:
            poly([(2, 9), (7, 3), (17, 3), (22, 9), (12, 21)])
            rect(1, 8, 22, 2.4, cut: true)
        case .key:
            dot(8, 8, 6.5)
            dot(8, 8, 2.6, cut: true)
            line([(12, 12), (20, 20)], 4)
            line([(19, 19), (21, 17)], 3.8)
        case .flask, .bottle, .amphora, .vial:
            rect(7.4, 2.3, 9.2, 3.1, 0.8)
            rect(9, 4, 6, 7)
            if icon == .flask {
                var bulb = Path()
                bulb.move(to: CGPoint(x: 9, y: 9))
                bulb.addLine(to: CGPoint(x: 3.7, y: 17.7))
                bulb.addQuadCurve(to: CGPoint(x: 5.75, y: 21.4), control: CGPoint(x: 1.85, y: 21.4))
                bulb.addLine(to: CGPoint(x: 18.25, y: 21.4))
                bulb.addQuadCurve(to: CGPoint(x: 20.3, y: 17.7), control: CGPoint(x: 22.15, y: 21.4))
                bulb.addLine(to: CGPoint(x: 15, y: 9))
                bulb.closeSubpath()
                paint(bulb)
            } else if icon == .bottle {
                rect(5, 8, 14, 14, 3)
                rect(5, 12, 14, 3, cut: true)
            } else if icon == .amphora {
                oval(5, 7, 14, 14)
                rect(7, 19, 10, 3, 1)
                for x in [5.5, 18.5] { arc(x, 11, 3.2, 0, 360, 2.4) }
            } else {
                rect(7, 5, 10, 17, 4.5)
                rect(10, 6, 4, 6, 1, cut: true)
            }
        case .chest:
            dot(12, 8, 6.2)
            rect(2, 8, 20, 13, 2)
            rect(1, 10, 22, 2.4, cut: true)
            rect(10, 11, 4, 5, 0.8)
        case .gift:
            rect(2, 8, 20, 5, 1)
            rect(4, 12, 16, 9, 1)
            line([(12, 8), (7, 4)], 4)
            line([(12, 8), (17, 4)], 4)
            rect(10.6, 8, 2.8, 14, cut: true)
        case .box:
            poly([(2.1, 6.6), (12, 1.8), (21.9, 6.6), (12, 11.35)])
            poly([(2.1, 8.85), (10.95, 13.1), (10.95, 22.1), (2.1, 17.6)])
            poly([(21.9, 8.85), (13.05, 13.1), (13.05, 22.1), (21.9, 17.6)])
        case .fish:
            oval(6, 5, 16, 12)
            poly([(1.5, 5), (9, 11), (1.5, 17)])
            dot(17.5, 10, 1.6, cut: true)
            if !small { rect(5, 19, 14, 2.4, 1) }
        case .pool:
            oval(1.5, 6, 21, 9)
            poly([(1.5, 10), (22.5, 10), (18, 19), (6, 19)])
            oval(5, 8.5, 14, 3.5, cut: true)
        // Elements and gathering
        case .flame:
            var fire = Path()
            fire.move(to: CGPoint(x: 11, y: 1))
            fire.addCurve(to: CGPoint(x: 4, y: 13), control1: CGPoint(x: 11, y: 7), control2: CGPoint(x: 5, y: 8))
            fire.addCurve(
                to: CGPoint(x: 20, y: 13), control1: CGPoint(x: 3, y: 25), control2: CGPoint(x: 21, y: 25))
            fire.addLine(to: CGPoint(x: 18, y: 7))
            fire.addLine(to: CGPoint(x: 15, y: 11))
            fire.closeSubpath()
            paint(fire)
        case .water:
            for y in [8.0, 15.0] { line([(3, y), (7, y - 2), (16, y + 2), (21, y - 1)], 3.6) }
        case .mountain:
            poly([(1, 20), (9, 4), (14, 12), (18, 7), (23, 20)])
        case .wind:
            line([(2, 9), (13, 9)], 3.2)
            arc(13, 6, 3, -140, 90, 3.1)
            line([(6, 15), (18, 15)], 3.2)
            arc(18, 18, 3, -90, 143, 3.1)
        case .sprout:
            poly([(2, 6), (9, 7), (13, 15), (5, 14)])
            poly([(22, 2), (15, 4), (11, 14), (20, 11)])
            rect(10.5, 11, 3, 11, 1)
        case .flower:
            for i in 0..<5 {
                let angle = CGFloat(i) * 2 * CGFloat.pi / 5 - .pi / 2
                dot(12 + 6 * cos(angle), 12 + 6 * sin(angle), 4.6)
            }
            dot(12, 12, 3, cut: true)
        case .ore:
            poly([(1, 17), (4, 10), (9, 13), (9, 20), (4, 20)])
            poly([(6, 7), (13, 2), (18, 7), (11, 11)])
            poly([(12, 14), (20, 9), (23, 16), (19, 21), (12, 20)])
        case .shovel:
            line([(18, 6), (9, 15)], 3.5)
            line([(15, 3), (21, 9)], 3.8)
            poly([(2, 21), (3, 14), (7, 10), (14, 17), (10, 21)])
        case .ghost:
            dot(12, 10, 8)
            poly([(4, 10), (20, 10), (20, 22), (16, 19), (12, 22), (8, 19), (4, 22)])
            for x in [8.6, 15.4] { dot(x, 10.5, 1.7, cut: true) }
        // Selections, places and characters
        case .spark, .twinStars:
            if icon == .spark {
                star(12, 12, 11, 4.4, 4)
            } else {
                star(8, 14, 8, 3.4, 4)
                star(17, 7.5, 6.5, 2.8, 4)
            }
        case .starBase:
            star(12, 10, 9.5, 4.9, 5)
            rect(4, 19.5, 16, 2.7, 1)
        case .crown:
            poly([(1.5, 6), (8, 11), (12, 3), (16, 11), (22.5, 6), (19.5, 20), (4.5, 20)])
        case .focus:
            arc(12, 12, 7.6, 0, 360, 3)
            for x in [3.5, 20.5] {
                rect(x - 2.7, 10.5, 5.4, 3, 1)
                rect(10.5, x - 2.7, 3, 5.4, 1)
            }
        case .portal:
            arc(12, 12, 8.6, 0, 310, 3.7)
            arc(12, 12, 3.8, 152, 360, 3.1)
            line([(20.5, 12), (16, 12)], 3.2)
        case .splitCircle:
            dot(12, 12, 9.8)
            poly([(13, 1), (8, 13), (13, 13), (9, 23), (12, 23), (17, 10), (12, 10), (16, 1)], cut: true)
        case .profile, .head:
            dot(11, 10, 8)
            poly([(5, 11), (17, 7), (21, 15), (17.5, 15), (17, 19), (13, 19), (13, 22), (6, 22)])
            if icon == .profile { star(11, 10, 5.6, 2.4, 4, cut: true) } else { rect(2, 7, 19, 3, 0.7, cut: true) }
        case .controller:
            rect(2, 5, 20, 12, 5)
            line([(5, 12), (3.5, 18)], 5.5)
            line([(19, 12), (20.5, 18)], 5.5)
            line([(12, 11), (14.5, 13.5), (19, 8.5)], 2.4, cut: true)
            if !small { dot(7, 11, 1.7, cut: true) }
        case .person, .people:
            if icon == .person {
                dot(12, 7, 5)
                rect(3, 14, 18, 7, 3.5)
            } else {
                for x in [6.5, 17.5] {
                    dot(x, 8, 4)
                    rect(x - 4.6, 14, 9.2, 6, 3)
                }
            }
        case .paw:
            oval(5, 10, 14, 11)
            for (x, y) in [(3.8, 10.0), (9, 5), (15, 5), (20.2, 10)] { dot(x, y, 2.4) }
        case .pavilion:
            poly([(1, 9), (12, 2), (23, 9)])
            for x in [4.0, 16] { rect(x, 10, 4, 10) }
            rect(2, 19, 20, 3, 1)
        case .exit:
            line([(13, 3), (4, 3), (4, 21), (13, 21)], 3.4)
            line([(10, 12), (21, 12)], 3.6)
            line([(16.5, 7.5), (21, 12), (16.5, 16.5)], 3.4)
        case .skip:
            poly([(2, 4), (11, 12), (2, 20)])
            poly([(10, 4), (19, 12), (10, 20)])
            rect(20, 4, 3, 16, 1)
        case .flag:
            rect(4, 2, 3.5, 20, 1.5)
            poly([(6, 3), (21, 3), (17, 9), (21, 15), (6, 15)])
        case .map:
            for (x, y) in [(1.5, 5.0), (9.5, 2.0), (17.5, 5.0)] {
                let end = y == 5 ? 2.0 : 5.0
                poly([(x, y), (x + 5, end), (x + 5, end + 17), (x, y + 17)])
            }
        // Counters and modifiers
        case .cell, .diamondCell, .activeCell:
            let active = icon == .activeCell
            dot(12, 12, active ? 6.2 : 9.3)
            if icon == .cell {
                dot(10.5, 10.5, 3.7, cut: true)
            } else {
                let d: CGFloat = active ? 3.6 : 5.2
                poly([(12, 12 - d), (12 + d, 12), (12, 12 + d), (12 - d, 12)], cut: true)
            }
            if active {
                arc(12, 12, 10, 135, 225, 2.8)
                arc(12, 12, 10, -45, 45, 2.8)
            }
        case .cells:
            dot(16.5, 7.5, 5.5)
            dot(8.5, 15.5, 7)
            dot(8.5, 15.5, 2.8, cut: true)
            if !small { dot(16.5, 7.5, 1.9, cut: true) }
        case .microbe, .clean:
            dot(12, 12, 7.5)
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                dot(12 + 8.6 * cos(a), 12 + 8.6 * sin(a), 1.9)
            }
            if icon == .clean { line([(3, 21), (21, 3)], 3.7, cut: true) } else { dot(12, 12, 3.6, cut: true) }
        case .branches, .prune:
            line([(6, 7), (12, 16), (18, 7)], 3.8)
            dot(6, 7, 4.2)
            dot(12, 17.5, 4.5)
            if icon == .branches { dot(18, 7, 4.2) } else { rect(14, 5, 9, 3.6, 1) }
        case .mask, .brokenMask, .skull:
            if icon == .skull {
                oval(2.5, 2, 19, 16)
                rect(7, 14, 10, 8, 1.5)
                for x in [8.0, 16] { dot(x, 10.5, 2.4, cut: true) }
            } else {
                poly([(2, 2), (8, 7), (16, 7), (22, 2), (20, 16), (12, 22), (4, 16)])
                line([(6.5, 11), (9, 12.5)], 2.7, cut: true)
                line([(17.5, 11), (15, 12.5)], 2.7, cut: true)
                if icon == .brokenMask { line([(13, 6), (11, 14), (14, 20)], 2.8, cut: true) }
            }
        case .scroll, .addScroll:
            rect(3, 3, 16, 5, 2)
            rect(6, 6, 13, 14, 1)
            rect(6, 17, 16, 5, 2)
            if icon == .scroll {
                poly([(3, 21), (12, 13), (18, 17), (22, 11), (23, 23), (3, 23)], cut: true)
            } else {
                rect(11, 8, 3, 9, cut: true)
                rect(8, 11, 9, 3, cut: true)
            }
        case .hammer:
            line([(4, 20), (16, 8)], 4.5)
            poly([(7, 5), (11, 1), (23, 13), (19, 17)])
        case .anvil:
            poly([(1, 7), (23, 7), (19, 13), (15, 14), (15, 17), (20, 21), (5, 21), (9, 17), (9, 14), (4, 13)])
            dot(12, 3, 2.3)
        case .recycle:
            for i in 0..<3 {
                let angle = Double(i) * 120
                arc(12, 12, 8, angle - 81, angle - 17, 3.7)
                let radians = angle * .pi / 180
                let points: [(CGFloat, CGFloat)] = [(16, 9), (23, 8), (20, 15)]
                poly(
                    points.map { x, y in
                        let dx = x - 12
                        let dy = y - 12
                        return (
                            12 + dx * cos(radians) - dy * sin(radians), 12 + dx * sin(radians) + dy * cos(radians)
                        )
                    })
            }
        case .level, .settings:
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                dot(12 + 8.3 * cos(a), 12 + 8.3 * sin(a), 2.4)
            }
            dot(12, 12, 8)
            if icon == .settings {
                dot(12, 12, 4.2, cut: true)
            } else {
                line([(7.5, 14), (12, 9.5), (16.5, 14)], 3.2, cut: true)
            }
        case .hexStar:
            poly([(12, 1), (21, 6), (21, 18), (12, 23), (3, 18), (3, 6)])
            star(12, 12, 6.6, 2.9, 4, cut: true)
        case .exchange:
            poly([(2, 6), (15, 6), (15, 2), (22, 8), (15, 13), (15, 10), (2, 10)])
            poly([(22, 18), (9, 18), (9, 22), (2, 16), (9, 11), (9, 14), (22, 14)])
        case .outfit:
            poly([
                (1, 8), (7, 3), (9, 3), (12, 6), (15, 3), (17, 3), (23, 8), (20, 13), (18, 12), (18, 21), (6, 21),
                (6, 12), (4, 13),
            ])
        case .documentDrop, .documentCheck, .documentStar, .pattern, .log:
            poly([(4, 2), (15, 2), (21, 8), (21, 22), (4, 22)])
            if !small { poly([(14, 3), (14, 9), (20, 9)], cut: true) }
            if icon == .documentCheck {
                line([(8, 14), (11, 17), (17, 11)], 3, cut: true)
            } else if icon == .documentDrop {
                rect(11, 8, 3, 8, cut: true)
                poly([(7, 13), (18, 13), (12.5, 19)], cut: true)
            } else if icon == .documentStar {
                star(12, 14, 6, 2.5, 4, cut: true)
            } else if icon == .pattern {
                poly([(6, 13), (10, 10), (12.5, 12), (15, 10), (19, 13),
                      (17, 16), (16, 15), (16, 19), (9, 19), (9, 15), (8, 16)], cut: true)
            } else {
                rect(7, 11, 11, 2.4, cut: true)
                rect(7, 16, 8, 2.4, cut: true)
            }
        case .tablet:
            poly([(5, 2), (18, 2), (21, 6), (20, 19), (16, 22), (4, 21), (3, 8)])
            line([(9, 17), (9, 7), (16, 11), (9, 14)], 2.7, cut: true)
        // Host sections, tools and status
        case .chart:
            for (x, h) in [(2.0, 8.0), (9.5, 18), (17, 13)] { rect(x, 21 - h, 5, h, 1.2) }
        case .controls:
            for (x, y) in [(8.0, 5.0), (16, 12), (10, 19)] {
                rect(2, y - 1.2, 20, 2.4, 1)
                dot(x, y, 3.2)
            }
        case .layers:
            poly([(12, 2), (23, 8), (12, 14), (1, 8)])
            for y in [12.0, 17] { line([(3, y), (12, y + 4.5), (21, y)], 2.6) }
        case .checklist:
            rect(4, 4, 16, 18, 2)
            rect(8, 1, 8, 5, 1)
            line([(8, 13), (11, 16), (16, 10)], 3, cut: true)
        case .book:
            rect(2, 4, 20, 16, 2)
            rect(10.6, 3, 2.8, 18, cut: true)
        case .workshop:
            rect(4, 3, 16, 5, 1.5)
            rect(2, 10, 20, 4, 1)
            for x in [4.0, 16] { rect(x, 13, 4, 8, 1) }
        case .percent:
            line([(5, 20), (19, 4)], 3.4)
            dot(6, 6, 3.5)
            dot(18, 18, 3.5)
        case .signature:
            line([(3, 17), (10, 4), (8, 17), (14, 10), (15, 16), (21, 13)], 3.1)
        case .drive:
            poly([(5, 4), (19, 4), (22, 13), (2, 13)])
            rect(2, 14.7, 20, 5.6, 1.7)
            dot(17, 17.5, 1.45, cut: true)
        case .archive:
            rect(1.5, 3, 21, 5, 1.2)
            rect(3, 10, 18, 11, 1.5)
            rect(8, 12.5, 8, 2.8, 1, cut: true)
        case .folder:
            rect(2, 4, 9, 6, 1.8)
            rect(2, 7, 20, 13, 2)
        case .history:
            arc(12, 12, 8.4, -142, 150, 3)
            poly([(1, 3), (8, 10), (1, 10)])
            line([(12, 8), (12, 13), (15, 15)], 2.6)
        case .keyboard:
            rect(1.3, 4, 21.4, 16, 2.5)
            for x in [5.0, 9.7, 14.4, 19.1] {
                for y in [8.0, 12] { dot(x, y, 1.25, cut: true) }
            }
            rect(6, 15, 12, 2, 0.8, cut: true)
        case .diagnostics:
            line([(2, 12), (6, 12), (9, 4), (14, 20), (17, 12), (22, 12)], 3.3)
        case .export:
            line([(4, 13), (4, 20), (20, 20), (20, 13)], 3)
            line([(12, 14), (12, 3)], 3.5)
            line([(7, 8), (12, 3), (17, 8)], 3.2)
        case .power:
            arc(12, 13, 8.3, -50, 230, 3.5)
            line([(12, 2.5), (12, 12)], 3.6)
        case .refresh:
            arc(11.9, 12.7, 7.9, 0, 284, 3.8)
            poly([(12.5, 10.05), (21, 5.7), (13, 0.65)])
        case .undo:
            line([(5, 9), (15, 9)], 3.6)
            arc(15, 14, 5, -90, 90, 3.6)
            poly([(1, 9), (10, 2), (10, 16)])
            line([(10, 19), (15, 19)], 3.6)
        case .next:
            line([(3, 12), (20, 12)], 4)
            line([(13, 5), (20, 12), (13, 19)], 4)
        case .plus:
            rect(9, 3, 6, 18)
            rect(3, 9, 18, 6)
        case .edit:
            poly([(3, 21), (4, 15), (17, 2), (22, 7), (9, 20)])
            if !small { line([(13, 5), (19, 11)], 2.2, cut: true) }
        case .trash:
            rect(5, 8, 14, 14, 2)
            rect(2.5, 4, 19, 2.7, 1)
            rect(9, 1.5, 6, 4, 1)
            for x in [8.0, 13.5] { rect(x, 11, 2.4, 8, 1, cut: true) }
        case .lock, .unlock:
            rect(4, 10, 16, 12, 2)
            arc(12, 8, 5, 180, icon == .lock ? 360 : 330, 3.2)
            rect(5.4, 7, 3.2, 6)
            if icon == .lock { rect(15.4, 7, 3.2, 6) }
        case .close:
            line([(5, 5), (19, 19)], 3.5)
            line([(5, 19), (19, 5)], 3.5)
        case .success:
            dot(12, 12, 10)
            line([(6.5, 12), (10.5, 16), (17.5, 8.5)], 3, cut: true)
        case .failure:
            dot(12, 12, 10)
            line([(8, 8), (16, 16)], 3, cut: true)
            line([(8, 16), (16, 8)], 3, cut: true)
        case .alert, .warning, .info:
            if icon == .warning { poly([(12, 1), (23, 21), (1, 21)]) } else { dot(12, 12, 10) }
            let info = icon == .info
            rect(10.5, info ? 10 : 7, 3, info ? 8 : 7, 1, cut: true)
            dot(12, info ? 6.6 : 17.5, 1.6, cut: true)
        case .question:
            dot(12, 12, 10)
            arc(12, 9, 3, -165, 80, 2.8, cut: true)
            rect(10.7, 11, 2.7, 3.4, 1, cut: true)
            dot(12, 17.3, 1.6, cut: true)
        }
    }
}
