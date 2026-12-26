import SwiftUI
import OpenMotraDomain

/// Canonical identifiers for the 17 anatomical muscle regions (8 front, 9 rear).
enum AnatomicalRegionID: String, CaseIterable, Hashable, Sendable {
 // Front (8)
    case frontChest
    case frontShoulders
    case frontBiceps
    case frontForearms
    case frontAbs
    case frontObliques
    case frontQuads
    case frontCalves

 // Rear (9)
    case rearTraps
    case rearShoulders
    case rearTriceps
    case rearForearms
    case rearLats
    case rearLowerBack
    case rearGlutes
    case rearHamstrings
    case rearCalves

    var isFront: Bool {
        switch self {
        case .frontChest, .frontShoulders, .frontBiceps, .frontForearms,
             .frontAbs, .frontObliques, .frontQuads, .frontCalves:
            return true
        case .rearTraps, .rearShoulders, .rearTriceps, .rearForearms,
             .rearLats, .rearLowerBack, .rearGlutes, .rearHamstrings, .rearCalves:
            return false
        }
    }

    var primaryMuscleGroup: MuscleGroup {
        switch self {
        case .frontChest: return .chest
        case .frontShoulders: return .frontDelts
        case .frontBiceps: return .biceps
        case .frontForearms, .rearForearms: return .forearms
        case .frontAbs, .frontObliques: return .core
        case .frontQuads: return .quads
        case .frontCalves, .rearCalves: return .calves
        case .rearTraps: return .upperBack
        case .rearShoulders: return .rearDelts
        case .rearTriceps: return .triceps
        case .rearLats: return .lats
        case .rearLowerBack: return .core
        case .rearGlutes: return .glutes
        case .rearHamstrings: return .hamstrings
        }
    }

    enum HighlightRole: Sendable, Equatable {
        case none
        case primary
        case secondary
    }

    func highlightRole(primary: Set<MuscleGroup>, secondary: Set<MuscleGroup>) -> HighlightRole {
        let relevant: Set<MuscleGroup>
        switch self {
        case .frontChest: relevant = [.chest]
        case .frontShoulders: relevant = [.frontDelts, .sideDelts]
        case .frontBiceps: relevant = [.biceps]
        case .frontForearms, .rearForearms: relevant = [.forearms]
        case .frontAbs, .frontObliques: relevant = [.core]
        case .frontQuads: relevant = [.quads]
        case .frontCalves, .rearCalves: relevant = [.calves]
        case .rearTraps: relevant = [.upperBack]
        case .rearShoulders: relevant = [.rearDelts, .sideDelts]
        case .rearTriceps: relevant = [.triceps]
        case .rearLats: relevant = [.lats]
        case .rearGlutes: relevant = [.glutes]
        case .rearHamstrings: relevant = [.hamstrings]
        case .rearLowerBack:
            let involved = primary.union(secondary)
            let posterior: Set<MuscleGroup> = [.glutes, .hamstrings, .lats, .upperBack]
            guard involved.contains(.core) && !involved.isDisjoint(with: posterior) else {
                return .none
            }
            if primary.contains(.core) { return .primary }
            return .secondary
        }
        if !primary.isDisjoint(with: relevant) { return .primary }
        if !secondary.isDisjoint(with: relevant) { return .secondary }
        return .none
    }

    func recoveryStatus(from map: [MuscleGroup: MuscleRecoveryStatus]) -> MuscleRecoveryStatus? {
        let groups: [MuscleGroup]
        switch self {
        case .frontChest: groups = [.chest]
        case .frontShoulders: groups = [.frontDelts, .sideDelts]
        case .frontBiceps: groups = [.biceps]
        case .frontForearms, .rearForearms: groups = [.forearms]
        case .frontAbs, .frontObliques: groups = [.core]
        case .frontQuads: groups = [.quads]
        case .frontCalves, .rearCalves: groups = [.calves]
        case .rearTraps: groups = [.upperBack]
        case .rearShoulders: groups = [.rearDelts, .sideDelts]
        case .rearTriceps: groups = [.triceps]
        case .rearLats: groups = [.lats]
        case .rearLowerBack: groups = [.upperBack, .core]
        case .rearGlutes: groups = [.glutes]
        case .rearHamstrings: groups = [.hamstrings]
        }
        return groups.compactMap { map[$0] }.min(by: { $0.readinessPercent < $1.readinessPercent })
    }

 /// Returns the specific muscle group that drove this region's readiness color (e.g., `.sideDelts` or `.upperBack`).
    func resolvedRecoveryMuscle(in map: [MuscleGroup: MuscleRecoveryStatus]) -> MuscleGroup {
        recoveryStatus(from: map)?.muscle ?? primaryMuscleGroup
    }
}

struct AnatomicalMuscleRegion: Identifiable {
    let id: AnatomicalRegionID
    let path: Path
}

/// Clean-room bilaterally symmetrical athletic vector anatomy on a 128×328 canonical artboard.
enum AnatomicalBodyGeometry {
    static let artboardSize = CGSize(width: 128, height: 328)
    static let aspectRatio: CGFloat = 128.0 / 328.0
    private static let cx: CGFloat = 64.0

    private static func scaleTransform(for size: CGSize) -> CGAffineTransform {
        CGAffineTransform(
            scaleX: size.width / artboardSize.width,
            y: size.height / artboardSize.height
        )
    }

    private static func scaled(_ path: Path, in size: CGSize) -> Path {
        path.applying(scaleTransform(for: size))
    }

    private static func mirrorX(_ path: Path) -> Path {
        let t = CGAffineTransform(translationX: cx * 2.0, y: 0).scaledBy(x: -1, y: 1)
        return path.applying(t)
    }

    private static func mirrored(_ buildLeft: () -> Path) -> Path {
        let left = buildLeft()
        var both = left
        both.addPath(mirrorX(left))
        return both
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x, y: y)
    }

 // MARK: - Public Scaled Entry Points

    static func silhouettePath(isFront: Bool, in size: CGSize) -> Path {
        scaled(isFront ? canonicalFrontSilhouette() : canonicalRearSilhouette(), in: size)
    }

    static func internalLineworkPath(isFront: Bool, in size: CGSize) -> Path {
        scaled(isFront ? canonicalFrontInternalLines() : canonicalRearInternalLines(), in: size)
    }

    static func muscleRegions(isFront: Bool, in size: CGSize) -> [AnatomicalMuscleRegion] {
        let t = scaleTransform(for: size)
        let items: [(AnatomicalRegionID, Path)] = isFront ? [
            (.frontChest, canonicalFrontChest()),
            (.frontShoulders, canonicalFrontShoulders()),
            (.frontBiceps, canonicalFrontBiceps()),
            (.frontForearms, canonicalFrontForearms()),
            (.frontAbs, canonicalFrontAbs()),
            (.frontObliques, canonicalFrontObliques()),
            (.frontQuads, canonicalFrontQuads()),
            (.frontCalves, canonicalFrontCalves()),
        ] : [
            (.rearTraps, canonicalRearTraps()),
            (.rearShoulders, canonicalRearShoulders()),
            (.rearTriceps, canonicalRearTriceps()),
            (.rearForearms, canonicalRearForearms()),
            (.rearLats, canonicalRearLats()),
            (.rearLowerBack, canonicalRearLowerBack()),
            (.rearGlutes, canonicalRearGlutes()),
            (.rearHamstrings, canonicalRearHamstrings()),
            (.rearCalves, canonicalRearCalves()),
        ]
        return items.map { AnatomicalMuscleRegion(id: $0.0, path: $0.1.applying(t)) }
    }

 // MARK: - Shared Outer Silhouette (Athletic Proportions, Smooth Open Hands)

    private static func canonicalSilhouette(rear: Bool) -> Path {
        var left = Path()
 // Crown -> temple
        left.move(to: p(64.0, 4.5))
        left.addCurve(to: p(49.2, 22.0), control1: p(54.2, 4.5), control2: p(49.0, 11.6))
 // Subtle anatomical ear
        left.addCurve(to: p(46.8, 25.0), control1: p(47.2, 21.8), control2: p(46.6, 23.0))
        left.addCurve(to: p(49.8, 31.6), control1: p(47.0, 27.8), control2: p(48.0, 31.2))
 // Jawline -> muscular neck
        if rear {
            left.addCurve(to: p(53.4, 41.0), control1: p(50.6, 35.4), control2: p(52.0, 38.6))
            left.addCurve(to: p(53.6, 48.0), control1: p(54.2, 43.4), control2: p(54.0, 45.8))
        } else {
            left.addCurve(to: p(54.4, 43.6), control1: p(50.4, 36.8), control2: p(51.8, 41.4))
            left.addCurve(to: p(53.8, 51.8), control1: p(55.0, 46.8), control2: p(54.8, 49.4))
        }

 // Broad athletic trap slope -> rounded deltoid cap
        left.addCurve(to: p(32.5, 62.5), control1: p(50.2, 54.5), control2: p(40.8, 57.6))
        left.addCurve(to: p(19.8, 78.0), control1: p(24.6, 64.2), control2: p(20.2, 70.6))
        left.addCurve(to: p(19.6, 91.2), control1: p(19.2, 82.8), control2: p(19.4, 87.2))

 // Upper arm outer contour (biceps/triceps fullness)
        left.addCurve(to: p(16.6, 116.0), control1: p(17.8, 99.6), control2: p(17.0, 108.0))
 // Forearm outer contour (brachioradialis taper)
        left.addCurve(to: p(9.2, 141.0), control1: p(13.0, 123.2), control2: p(10.6, 132.0))
        left.addCurve(to: p(8.4, 160.2), control1: p(8.2, 148.2), control2: p(8.4, 154.6))

 // Natural relaxed open hand (anatomical stance: thumb outside, fingers curving smoothly inside)
        left.addCurve(to: p(2.8, 174.2), control1: p(6.2, 164.6), control2: p(3.4, 169.8))
        left.addCurve(to: p(5.6, 176.2), control1: p(2.4, 176.0), control2: p(4.2, 177.2))
        left.addCurve(to: p(8.2, 171.0), control1: p(6.8, 174.8), control2: p(7.6, 173.0))
 // Smooth unified index-to-pinky curved silhouette descending cleanly back to inner wrist
        left.addCurve(to: p(10.0, 185.0), control1: p(8.0, 176.8), control2: p(8.6, 182.6))
        left.addCurve(to: p(13.8, 186.2), control1: p(10.8, 186.8), control2: p(12.6, 187.0))
        left.addCurve(to: p(17.8, 176.6), control1: p(15.6, 184.4), control2: p(17.0, 180.6))
        left.addCurve(to: p(18.4, 162.0), control1: p(19.0, 171.8), control2: p(19.2, 166.6))

 // Forearm inner contour -> elbow -> upper arm inner contour -> armpit
        left.addCurve(to: p(25.6, 134.8), control1: p(21.4, 153.2), control2: p(23.8, 143.8))
        left.addCurve(to: p(28.6, 115.6), control1: p(27.2, 128.0), control2: p(28.2, 121.2))
        left.addCurve(to: p(35.0, 86.2), control1: p(30.4, 106.0), control2: p(32.8, 95.8))

 // Torso taper (lats/obliques) down to waist & athletic hip sweep
        left.addCurve(to: p(40.8, 130.5), control1: p(36.8, 101.0), control2: p(40.6, 116.5))
        left.addCurve(to: p(35.0, 155.8), control1: p(39.8, 139.2), control2: p(36.2, 147.2))

 // Athletic outer thigh -> knee -> muscular calf -> ankle
        left.addCurve(to: p(33.8, 188.5), control1: p(33.4, 167.2), control2: p(33.0, 178.5))
        left.addCurve(to: p(38.6, 226.0), control1: p(34.8, 201.8), control2: p(36.6, 214.2))
        left.addCurve(to: p(35.8, 253.5), control1: p(36.8, 235.2), control2: p(35.2, 244.8))
        left.addCurve(to: p(41.6, 295.5), control1: p(36.8, 267.8), control2: p(40.2, 282.5))

 // Clean bare foot slightly turned out
        if rear {
            left.addCurve(to: p(35.8, 310.8), control1: p(39.8, 300.6), control2: p(36.4, 306.4))
            left.addCurve(to: p(44.2, 315.4), control1: p(35.6, 313.6), control2: p(39.2, 315.4))
            left.addCurve(to: p(52.8, 313.0), control1: p(48.2, 315.4), control2: p(51.8, 314.6))
            left.addCurve(to: p(50.8, 295.5), control1: p(53.4, 307.2), control2: p(51.8, 301.2))
        } else {
            left.addCurve(to: p(35.4, 311.5), control1: p(39.8, 301.0), control2: p(36.0, 307.2))
            left.addCurve(to: p(45.8, 316.8), control1: p(35.2, 314.8), control2: p(39.8, 316.8))
            left.addCurve(to: p(54.8, 314.0), control1: p(50.4, 316.8), control2: p(54.0, 315.6))
            left.addCurve(to: p(50.8, 295.5), control1: p(55.4, 308.0), control2: p(52.4, 301.8))
        }

 // Inner leg -> calf -> knee -> inner thigh -> crotch
        left.addCurve(to: p(56.0, 252.5), control1: p(52.6, 281.2), control2: p(56.0, 266.8))
        left.addCurve(to: p(52.4, 225.8), control1: p(56.0, 243.0), control2: p(54.2, 234.0))
        left.addCurve(to: p(59.0, 187.5), control1: p(54.8, 213.8), control2: p(57.4, 200.5))
        left.addCurve(to: p(62.2, 166.8), control1: p(60.4, 178.0), control2: p(61.4, 171.6))
        left.addCurve(to: p(64.0, 165.4), control1: p(62.8, 165.8), control2: p(63.4, 165.4))

        return mirrored { left }
    }

    private static func canonicalFrontSilhouette() -> Path {
        canonicalSilhouette(rear: false)
    }

    private static func canonicalRearSilhouette() -> Path {
        canonicalSilhouette(rear: true)
    }

 // MARK: - Front Muscle Regions (Closed Exact Anatomical Paths)

    private static func canonicalFrontShoulders() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(32.5, 62.5))
            pth.addCurve(to: p(19.8, 78.0), control1: p(24.6, 64.2), control2: p(20.2, 70.6))
            pth.addCurve(to: p(19.6, 89.2), control1: p(19.4, 82.0), control2: p(19.4, 85.8))
 // Rounded anterior delt cap
            pth.addCurve(to: p(27.6, 82.8), control1: p(22.6, 86.6), control2: p(25.2, 84.2))
            pth.addCurve(to: p(35.0, 86.2), control1: p(30.8, 81.4), control2: p(33.4, 83.2))
 // Anterior deltoid / pec seam
            pth.addCurve(to: p(38.8, 67.2), control1: p(36.6, 79.4), control2: p(38.0, 72.8))
            pth.addCurve(to: p(32.5, 62.5), control1: p(37.6, 64.8), control2: p(35.2, 63.0))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalFrontChest() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(62.8, 64.5))
 // Broad collarbone upper pec border
            pth.addCurve(to: p(39.4, 67.8), control1: p(55.2, 63.8), control2: p(46.2, 65.2))
 // Lateral pec edge descending to armpit
            pth.addCurve(to: p(35.4, 84.8), control1: p(38.0, 73.2), control2: p(36.4, 79.2))
 // Full sculpted lower pec sweep
            pth.addCurve(to: p(49.5, 88.8), control1: p(39.2, 87.8), control2: p(44.4, 89.0))
            pth.addCurve(to: p(62.8, 86.0), control1: p(55.2, 88.6), control2: p(60.0, 87.4))
            pth.addLine(to: p(62.8, 64.5))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalFrontBiceps() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(19.6, 91.2))
            pth.addCurve(to: p(27.6, 82.8), control1: p(22.4, 87.6), control2: p(25.0, 84.6))
            pth.addCurve(to: p(34.6, 87.6), control1: p(30.8, 81.4), control2: p(33.2, 83.6))
 // Inner bicep edge down to elbow crease
            pth.addCurve(to: p(28.6, 114.6), control1: p(32.2, 96.4), control2: p(29.8, 105.8))
 // Crisp curved bicep insertion arch
            pth.addCurve(to: p(21.0, 118.2), control1: p(26.2, 117.2), control2: p(23.4, 118.6))
            pth.addCurve(to: p(16.6, 115.6), control1: p(18.8, 117.8), control2: p(17.6, 116.8))
 // Outer upper arm contour
            pth.addCurve(to: p(19.6, 91.2), control1: p(17.0, 107.6), control2: p(17.8, 99.4))
            pth.closeSubpath()
            return pth
        }
    }

 /// Sculpted teardrop forearm muscle belly (tapers cleanly toward wrist like real Motra!).
    private static func canonicalFrontForearms() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(16.6, 116.0))
            pth.addCurve(to: p(21.4, 119.2), control1: p(18.0, 117.6), control2: p(19.6, 118.8))
            pth.addCurve(to: p(28.6, 115.6), control1: p(24.0, 119.4), control2: p(26.6, 117.8))
 // Inner flexor edge narrowing smoothly toward wrist
            pth.addCurve(to: p(23.6, 136.0), control1: p(27.8, 122.4), control2: p(26.2, 129.6))
            pth.addCurve(to: p(15.2, 156.5), control1: p(21.0, 143.4), control2: p(18.2, 150.6))
 // Tapered wrist tendon tip
            pth.addCurve(to: p(11.4, 156.0), control1: p(13.8, 156.8), control2: p(12.4, 156.6))
 // Outer brachioradialis sweep back to elbow
            pth.addCurve(to: p(9.2, 141.0), control1: p(10.0, 151.0), control2: p(9.0, 146.2))
            pth.addCurve(to: p(16.6, 116.0), control1: p(10.6, 132.0), control2: p(13.0, 123.2))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalFrontAbs() -> Path {
        var pth = Path()
        let rows: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (91.2, 104.2, 1.5, 11.8),
            (106.4, 119.0, 1.5, 11.2),
            (121.2, 133.4, 1.5, 10.2),
        ]
        for side in [-1.0, 1.0] as [CGFloat] {
            for (ty, by, ihw, ohw) in rows {
                let xIn = cx + side * ihw
                let xOut = cx + side * ohw
                let rect = CGRect(
                    x: min(xIn, xOut),
                    y: ty,
                    width: abs(xOut - xIn),
                    height: by - ty
                )
                pth.addRoundedRect(in: rect, cornerSize: CGSize(width: 2.8, height: 2.8))
            }
            let lxIn = cx + side * 1.5
            let lxOut = cx + side * 9.2
            var low = Path()
            low.move(to: p(lxIn, 135.6))
            low.addLine(to: p(lxOut, 135.6))
            low.addCurve(to: p(cx + side * 1.8, 158.0), control1: p(cx + side * 8.4, 145.6), control2: p(cx + side * 5.2, 154.4))
            low.addLine(to: p(lxIn, 158.0))
            low.closeSubpath()
            pth.addPath(low)
        }
        return pth
    }

    private static func canonicalFrontObliques() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(35.8, 87.6))
            pth.addCurve(to: p(49.2, 90.8), control1: p(40.0, 89.8), control2: p(44.8, 90.8))
            pth.addCurve(to: p(52.0, 133.8), control1: p(50.0, 105.2), control2: p(51.2, 119.8))
            pth.addCurve(to: p(46.2, 151.6), control1: p(51.6, 141.0), control2: p(49.0, 147.2))
            pth.addCurve(to: p(35.6, 149.2), control1: p(42.0, 150.6), control2: p(38.4, 149.8))
            pth.addCurve(to: p(40.8, 130.5), control1: p(37.6, 143.0), control2: p(40.0, 136.8))
            pth.addCurve(to: p(35.8, 87.6), control1: p(40.6, 116.5), control2: p(36.8, 101.0))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalFrontQuads() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(35.0, 155.8))
            pth.addCurve(to: p(51.2, 166.8), control1: p(40.6, 159.4), control2: p(46.4, 163.4))
            pth.addCurve(to: p(58.4, 175.8), control1: p(54.4, 169.4), control2: p(57.0, 172.6))
            pth.addCurve(to: p(52.6, 219.2), control1: p(57.8, 191.6), control2: p(55.0, 207.2))
            pth.addCurve(to: p(45.2, 215.2), control1: p(50.2, 216.6), control2: p(47.6, 215.0))
            pth.addCurve(to: p(38.8, 224.2), control1: p(42.4, 215.4), control2: p(40.2, 219.0))
            pth.addCurve(to: p(33.8, 188.5), control1: p(36.8, 212.6), control2: p(34.8, 200.8))
            pth.addCurve(to: p(35.0, 155.8), control1: p(33.0, 178.5), control2: p(33.4, 167.2))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalFrontCalves() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(39.4, 231.0))
            pth.addCurve(to: p(35.8, 253.5), control1: p(37.2, 238.5), control2: p(35.4, 246.0))
            pth.addCurve(to: p(41.6, 288.2), control1: p(36.6, 266.2), control2: p(39.4, 278.0))
            pth.addCurve(to: p(44.2, 273.5), control1: p(43.2, 284.0), control2: p(44.2, 278.8))
            pth.addCurve(to: p(39.4, 231.0), control1: p(43.8, 259.0), control2: p(42.4, 243.5))
            pth.closeSubpath()

            var inner = Path()
            inner.move(to: p(52.4, 232.0))
            inner.addCurve(to: p(56.0, 252.5), control1: p(54.4, 238.8), control2: p(56.2, 245.5))
            inner.addCurve(to: p(51.4, 286.8), control1: p(55.8, 264.8), control2: p(53.6, 276.4))
            inner.addCurve(to: p(49.0, 270.0), control1: p(50.2, 282.0), control2: p(49.0, 276.2))
            inner.addCurve(to: p(52.4, 232.0), control1: p(49.0, 257.0), control2: p(50.8, 242.8))
            inner.closeSubpath()
            pth.addPath(inner)
            return pth
        }
    }

 // MARK: - Front Internal Anatomy Linework

    private static func canonicalFrontInternalLines() -> Path {
        var line = Path()
        line.addPath(mirrored {
            var pth = Path()
 // Sternocleidomastoid V from behind ear to sternum notch
            pth.move(to: p(53.4, 43.2))
            pth.addCurve(to: p(62.2, 60.8), control1: p(56.2, 49.8), control2: p(59.4, 56.0))
 // Collarbone arch
            pth.move(to: p(63.0, 62.0))
            pth.addCurve(to: p(33.8, 63.6), control1: p(54.0, 59.8), control2: p(42.6, 60.6))
 // Upper trap line
            pth.move(to: p(49.2, 54.4))
            pth.addCurve(to: p(41.2, 60.0), control1: p(46.6, 56.6), control2: p(43.8, 58.6))
            return pth
        })
        line.addPath(canonicalFrontShoulders())
        line.addPath(canonicalFrontChest())
        line.addPath(canonicalFrontBiceps())
        line.addPath(canonicalFrontForearms())
        line.addPath(canonicalFrontAbs())
        line.addPath(canonicalFrontObliques())
        line.addPath(canonicalFrontQuads())
        line.addPath(canonicalFrontCalves())

        line.addPath(mirrored {
            var pth = Path()
 // Bicep contour line
            pth.move(to: p(25.2, 86.2))
            pth.addCurve(to: p(22.8, 115.6), control1: p(24.0, 96.8), control2: p(23.2, 107.0))
 // Forearm ulna/radius tendon guide (shows muscle vs bone edge cleanly!)
            pth.move(to: p(20.6, 119.6))
            pth.addCurve(to: p(13.6, 154.0), control1: p(18.2, 131.2), control2: p(15.6, 143.0))
 // Rectus femoris & vastus separation
            pth.move(to: p(45.2, 165.4))
            pth.addCurve(to: p(41.8, 215.2), control1: p(42.0, 182.2), control2: p(41.2, 199.8))
            pth.move(to: p(48.4, 168.0))
            pth.addCurve(to: p(50.2, 215.2), control1: p(51.4, 184.4), control2: p(51.8, 200.8))
 // Inner adductor line
            pth.move(to: p(58.8, 176.0))
            pth.addCurve(to: p(59.0, 187.5), control1: p(58.8, 180.0), control2: p(58.8, 183.8))
 // Kneecap oval bottom
            pth.move(to: p(41.8, 226.4))
            pth.addCurve(to: p(50.4, 226.4), control1: p(44.2, 229.4), control2: p(48.0, 229.4))
 // Shin crest
            pth.move(to: p(46.2, 231.0))
            pth.addCurve(to: p(46.8, 295.0), control1: p(45.6, 252.5), control2: p(46.4, 275.5))
 // Pelvis hip brief curve
            pth.move(to: p(35.0, 155.8))
            pth.addCurve(to: p(62.2, 165.2), control1: p(42.8, 161.2), control2: p(53.4, 164.6))
            return pth
        })
        line.move(to: p(64.0, 62.8))
        line.addLine(to: p(64.0, 87.2))
        line.move(to: p(64.0, 134.2))
        line.addLine(to: p(64.0, 137.4))
        return line
    }

 // MARK: - Rear Muscle Regions (Iconic Motra Kite Traps + Teres Pockets + V Lats)

 /// Single symmetrical kite-shaped trapezius + rhomboid region capping cleanly onto neck base.
    private static func canonicalRearTraps() -> Path {
        var pth = Path()
        pth.move(to: p(64.0, 42.2))
 // Rounded convex occipital trap cap across neck base
        pth.addCurve(to: p(53.6, 48.0), control1: p(59.2, 42.2), control2: p(55.4, 44.6))
 // Sweep down-out to shoulder spine ridge
        pth.addCurve(to: p(36.8, 60.2), control1: p(48.6, 52.0), control2: p(42.4, 56.2))
 // Smooth concave diamond edge descending cleanly to mid-back apex (leaves crisp teres pocket!)
        pth.addCurve(to: p(47.2, 74.5), control1: p(41.2, 63.6), control2: p(44.8, 68.8))
        pth.addCurve(to: p(64.0, 118.2), control1: p(52.2, 88.8), control2: p(58.0, 104.2))
 // Right mirrored return
        pth.addCurve(to: p(80.8, 74.5), control1: p(70.0, 104.2), control2: p(75.8, 88.8))
        pth.addCurve(to: p(91.2, 60.2), control1: p(83.2, 68.8), control2: p(86.8, 63.6))
        pth.addCurve(to: p(74.4, 48.0), control1: p(85.6, 56.2), control2: p(79.4, 52.0))
        pth.addCurve(to: p(64.0, 42.2), control1: p(72.6, 44.6), control2: p(68.8, 42.2))
        pth.closeSubpath()
        return pth
    }

    private static func canonicalRearShoulders() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(32.5, 62.5))
            pth.addCurve(to: p(19.8, 78.0), control1: p(24.6, 64.2), control2: p(20.2, 70.6))
            pth.addCurve(to: p(19.6, 89.2), control1: p(19.4, 82.0), control2: p(19.4, 85.8))
 // Lower rear delt cap
            pth.addCurve(to: p(29.8, 81.8), control1: p(23.2, 86.2), control2: p(26.6, 83.4))
            pth.addCurve(to: p(38.6, 83.6), control1: p(32.8, 80.4), control2: p(36.0, 81.4))
 // Scapular spine edge (leaves clean dark teres major pocket beside traps!)
            pth.addCurve(to: p(42.2, 69.8), control1: p(40.8, 79.0), control2: p(42.0, 74.2))
            pth.addCurve(to: p(36.8, 60.2), control1: p(41.2, 65.8), control2: p(39.4, 62.6))
            pth.addCurve(to: p(32.5, 62.5), control1: p(35.2, 61.0), control2: p(33.8, 61.8))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalRearTriceps() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(19.6, 91.2))
            pth.addCurve(to: p(29.8, 81.8), control1: p(23.0, 87.2), control2: p(26.4, 83.8))
            pth.addCurve(to: p(35.0, 86.2), control1: p(32.0, 81.2), control2: p(33.8, 83.0))
            pth.addCurve(to: p(28.6, 115.6), control1: p(32.8, 95.8), control2: p(30.4, 106.0))
            pth.addCurve(to: p(21.2, 118.6), control1: p(26.2, 117.8), control2: p(23.6, 118.8))
            pth.addCurve(to: p(16.6, 116.0), control1: p(19.0, 118.0), control2: p(17.6, 117.0))
            pth.addCurve(to: p(19.6, 91.2), control1: p(17.0, 108.0), control2: p(17.8, 99.6))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalRearForearms() -> Path {
        canonicalFrontForearms()
    }

 /// Sweeping twin latissimus dorsi wings cleanly separated from traps & lower back diamond.
    private static func canonicalRearLats() -> Path {
        mirrored {
            var pth = Path()
 // Upper-outer wing edge just beneath dark teres pocket
            pth.move(to: p(35.8, 88.2))
            pth.addCurve(to: p(48.8, 85.4), control1: p(40.2, 86.8), control2: p(44.8, 85.8))
 // Sweeping medial curve running down beside lower traps to spinal apex
            pth.addCurve(to: p(63.2, 119.8), control1: p(53.4, 97.4), control2: p(58.4, 109.2))
 // Crisp lower V diagonal edge out to waist (clean gap above lower back diamond!)
            pth.addCurve(to: p(41.2, 134.8), control1: p(56.0, 126.4), control2: p(48.6, 131.6))
 // Outer torso curve back up to armpit
            pth.addCurve(to: p(40.8, 130.5), control1: p(41.0, 133.2), control2: p(40.9, 131.8))
            pth.addCurve(to: p(35.8, 88.2), control1: p(40.6, 116.5), control2: p(36.8, 101.0))
            pth.closeSubpath()
            return pth
        }
    }

 /// Single symmetrical lumbar diamond cleanly nested between twin Lats & rounded Glutes.
    private static func canonicalRearLowerBack() -> Path {
        var pth = Path()
        pth.move(to: p(64.0, 121.6))
        pth.addCurve(to: p(41.2, 136.8), control1: p(56.4, 128.2), control2: p(48.6, 133.4))
        pth.addCurve(to: p(39.6, 147.6), control1: p(40.6, 140.4), control2: p(40.0, 144.0))
 // Iliac crest arch curving over top of glutes
        pth.addCurve(to: p(64.0, 155.2), control1: p(48.2, 149.6), control2: p(56.8, 152.2))
        pth.addCurve(to: p(88.4, 147.6), control1: p(71.2, 152.2), control2: p(79.8, 149.6))
        pth.addCurve(to: p(86.8, 136.8), control1: p(88.0, 144.0), control2: p(87.4, 140.4))
        pth.addCurve(to: p(64.0, 121.6), control1: p(79.4, 133.4), control2: p(71.6, 128.2))
        pth.closeSubpath()
        return pth
    }

    private static func canonicalRearGlutes() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(63.4, 156.4))
            pth.addCurve(to: p(38.6, 149.4), control1: p(56.0, 153.2), control2: p(47.2, 150.6))
            pth.addCurve(to: p(35.0, 155.8), control1: p(37.2, 151.6), control2: p(36.0, 153.6))
            pth.addCurve(to: p(34.2, 175.0), control1: p(33.8, 162.4), control2: p(33.4, 169.0))
 // Full rounded gluteal fold
            pth.addCurve(to: p(51.4, 175.8), control1: p(39.8, 177.8), control2: p(46.0, 177.6))
            pth.addCurve(to: p(63.4, 167.8), control1: p(56.4, 174.4), control2: p(60.8, 171.2))
            pth.addLine(to: p(63.4, 156.4))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalRearHamstrings() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(34.4, 177.0))
            pth.addCurve(to: p(51.4, 177.6), control1: p(40.0, 179.6), control2: p(46.2, 179.4))
            pth.addCurve(to: p(61.6, 170.8), control1: p(55.4, 176.2), control2: p(59.0, 173.6))
            pth.addCurve(to: p(52.6, 223.8), control1: p(58.8, 188.6), control2: p(55.4, 207.2))
            pth.addCurve(to: p(39.0, 223.8), control1: p(48.4, 222.0), control2: p(43.4, 222.0))
            pth.addCurve(to: p(34.4, 177.0), control1: p(36.2, 208.6), control2: p(34.0, 192.6))
            pth.closeSubpath()
            return pth
        }
    }

    private static func canonicalRearCalves() -> Path {
        mirrored {
            var pth = Path()
            pth.move(to: p(39.0, 227.6))
            pth.addCurve(to: p(52.2, 227.6), control1: p(43.4, 226.2), control2: p(48.2, 226.2))
            pth.addCurve(to: p(56.0, 252.5), control1: p(54.4, 235.6), control2: p(56.2, 244.2))
            pth.addCurve(to: p(50.0, 278.5), control1: p(55.8, 262.2), control2: p(53.4, 271.5))
            pth.addCurve(to: p(46.2, 269.6), control1: p(48.2, 276.2), control2: p(47.0, 273.0))
            pth.addCurve(to: p(41.4, 279.8), control1: p(45.2, 273.4), control2: p(43.2, 277.0))
            pth.addCurve(to: p(35.8, 253.5), control1: p(38.0, 271.0), control2: p(35.6, 262.2))
            pth.addCurve(to: p(39.0, 227.6), control1: p(36.2, 244.2), control2: p(37.4, 235.6))
            pth.closeSubpath()
            return pth
        }
    }

 // MARK: - Rear Internal Anatomy Linework

    private static func canonicalRearInternalLines() -> Path {
        var line = Path()
        line.addPath(canonicalRearTraps())
        line.addPath(canonicalRearShoulders())
        line.addPath(canonicalRearTriceps())
        line.addPath(canonicalRearForearms())
        line.addPath(canonicalRearLats())
        line.addPath(canonicalRearLowerBack())
        line.addPath(canonicalRearGlutes())
        line.addPath(canonicalRearHamstrings())
        line.addPath(canonicalRearCalves())

        line.addPath(mirrored {
            var pth = Path()
 // Triceps horseshoe separation
            pth.move(to: p(28.4, 86.8))
            pth.addCurve(to: p(23.8, 109.6), control1: p(26.4, 94.6), control2: p(25.0, 102.6))
 // Forearm ulna ridge
            pth.move(to: p(20.6, 119.6))
            pth.addCurve(to: p(13.6, 154.0), control1: p(18.2, 131.2), control2: p(15.6, 143.0))
 // Hamstring division
            pth.move(to: p(46.2, 179.4))
            pth.addCurve(to: p(46.0, 222.0), control1: p(45.8, 194.0), control2: p(45.8, 208.2))
            pth.move(to: p(54.2, 178.4))
            pth.addCurve(to: p(51.4, 223.0), control1: p(53.4, 193.4), control2: p(52.2, 208.6))
 // Calf gastrocnemius split
            pth.move(to: p(46.2, 228.0))
            pth.addLine(to: p(46.2, 269.4))
 // Achilles tendon lines
            pth.move(to: p(43.6, 278.4))
            pth.addCurve(to: p(43.4, 305.0), control1: p(43.8, 287.8), control2: p(43.6, 297.2))
            pth.move(to: p(49.0, 278.4))
            pth.addCurve(to: p(49.0, 305.0), control1: p(48.6, 287.8), control2: p(48.8, 297.2))
            return pth
        })
        return line
    }
}
