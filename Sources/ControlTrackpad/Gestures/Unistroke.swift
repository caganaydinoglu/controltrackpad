//
//  Unistroke.swift
//
//  A Swift 5 port of the $1 Unistroke Recognizer
//  (Wobbrock, Wilson & Li, "$1 Unistroke Recognizer and Character Recognition
//  in Object Tracking Settings", UIST 2007). The original algorithm and
//  reference implementations are BSD-licensed; this is a pure-Swift port
//  importing only Foundation (no AppKit/SwiftUI, no other project files).
//

import Foundation

/// A single 2D sample point of a stroke.
/// `Codable`/`Equatable` so shapes can be persisted and compared in app
/// settings (see `CustomShape`).
struct StrokePoint: Codable, Equatable {
    let x: Float
    let y: Float
}

/// A named gesture template consisting of raw stroke points.
struct GestureTemplate {
    let name: String
    let points: [StrokePoint]
}

/// The result of matching a stroke against a template.
struct GestureMatch {
    let templateName: String
    let score: Float   // 0...1, higher = better
}

/// The $1 Unistroke Recognizer: a lightweight, template-based,
/// translation/rotation/scale-invariant single-stroke gesture recognizer.
/// Stateless: templates are preprocessed inline on every call (fine for a
/// handful of templates; no caching needed).
enum UnistrokeRecognizer {

    /// Number of points every stroke is resampled to.
    private static let numPoints = 64
    /// Target bounding-box size used for scaling.
    private static let scaleFactor: Float = 250.0
    /// Golden ratio constant used in the path-distance search.
    private static let goldenRatio: Float = (-1.0 + sqrtf(5.0)) / 2.0
    /// Number of golden section search iterations.
    private static let searchIterations = 12

    // MARK: - Public API

    /// Recognize a stroke against templates. Returns best match if distance <= threshold, else nil.
    static func recognize(points: [StrokePoint],
                          templates: [GestureTemplate],
                          threshold: Float = 2.0) -> GestureMatch? {
        guard points.count >= 2 else { return nil }
        let candidate = preprocess(points)

        var best: GestureMatch?
        for template in templates {
            guard template.points.count >= 2 else { continue } // skip invalid templates
            let reference = preprocess(template.points)
            // Both lists are now fully preprocessed and equal-length.
            let d = optimizedDistance(candidate, reference)
            guard d <= threshold else { continue }
            let score = max(0.0, 1.0 - d / threshold)
            if best == nil || score > best!.score {
                best = GestureMatch(templateName: template.name, score: score)
            }
        }
        return best
    }

    /// $1 path distance between two already-comparable (or raw) point lists after full preprocessing.
    static func distance(_ a: [StrokePoint], _ b: [StrokePoint]) -> Float {
        return optimizedDistance(preprocess(a), preprocess(b))
    }

    // MARK: - Private helpers

    /// Full $1 preprocessing pipeline: resample, rotate to indicative angle, scale, translate.
    /// Idempotent, so preprocessed lists can safely be passed through again.
    private static func preprocess(_ points: [StrokePoint]) -> [StrokePoint] {
        var pts = points
        if pts.count != numPoints {
            pts = resample(pts)
        }
        pts = rotateToIndicativeAngle(pts)
        pts = scaleToBoundingBox(pts)
        pts = translateToOrigin(pts)
        return pts
    }

    /// $1 "optimized" distance: golden section search for the best starting-point
    /// displacement along the golden-ratio interval (-0.5*golden, +0.5*golden),
    /// taking the minimum average path distance found, then applying the final
    /// scale factor.
    private static func optimizedDistance(_ a: [StrokePoint], _ b: [StrokePoint]) -> Float {
        let r = goldenRatio
        var lo = -0.5 * r
        var hi = 0.5 * r
        var m1 = hi - (hi - lo) * r / 2.0
        var m2 = lo + (hi - lo) * r / 2.0
        var d1 = pathDistance(at: m1, between: a, and: b)
        var d2 = pathDistance(at: m2, between: a, and: b)

        // Include the zero displacement (aligned starting points, the usual
        // minimum after indicative-angle rotation), the interval endpoints and
        // both interior probes. The displacement function is piecewise-constant
        // (offsets are rounded to whole points), so the golden section interval
        // alone can step over the true minimum.
        var best = min(pathDistance(at: 0, between: a, and: b),
                       pathDistance(at: lo, between: a, and: b),
                       pathDistance(at: hi, between: a, and: b),
                       d1, d2)

        for _ in 0..<searchIterations {
            if d1 < d2 {
                hi = m2; m2 = m1; d2 = d1
                m1 = hi - (hi - lo) * r / 2.0
                d1 = pathDistance(at: m1, between: a, and: b)
            } else {
                lo = m1; m1 = m2; d1 = d2
                m2 = lo + (hi - lo) * r / 2.0
                d2 = pathDistance(at: m2, between: a, and: b)
            }
            best = min(best, d1, d2)
        }
        // $1 normalizes the averaged distance by sqrt(squareSize) so results fall
        // in roughly 0...2 for good matches, which is what `recognize`'s threshold
        // (default 2.0) and the score formula are calibrated against.
        return best / sqrtf(scaleFactor)
    }

    /// Average point-by-point Euclidean distance between two equal-length point
    /// lists, displaced by `d` (a fraction of the stroke length): negative `d`
    /// shifts `a`'s start forward, positive `d` shifts `b`'s start forward.
    private static func pathDistance(at d: Float,
                                     between a: [StrokePoint],
                                     and b: [StrokePoint]) -> Float {
        let n = a.count
        guard n > 0, b.count > 0 else { return 0 }
        let startA = d >= 0 ? 0 : Int(roundf(-d * Float(n)))
        let startB = d <= 0 ? 0 : Int(roundf(d * Float(n)))
        var sum: Float = 0
        for i in 0..<n {
            let pa = a[(i + startA) % n]
            let pb = b[(i + startB) % b.count]
            sum += dist(pa, pb)
        }
        return sum / Float(n)
    }

    /// Resample a polyline to `numPoints` equally spaced points along its arc length.
    private static func resample(_ points: [StrokePoint]) -> [StrokePoint] {
        guard points.count >= 2 else {
            // Degenerate: repeat the single point (or origin) numPoints times.
            let p = points.first ?? StrokePoint(x: 0, y: 0)
            return Array(repeating: p, count: numPoints)
        }

        let total = pathLength(points)
        guard total > 0 else {
            // All points identical: nothing to interpolate.
            return Array(repeating: points[0], count: numPoints)
        }

        let interval = total / Float(numPoints - 1)
        var result: [StrokePoint] = [points[0]]
        var prev = points[0]
        var remaining = interval
        var k = 1
        while k < points.count && result.count < numPoints {
            let q = points[k]
            let seg = dist(prev, q)
            if seg >= remaining {
                // Interpolate a new point along this segment.
                let t = remaining / seg
                let np = StrokePoint(x: prev.x + t * (q.x - prev.x),
                                     y: prev.y + t * (q.y - prev.y))
                result.append(np)
                prev = np
                remaining = interval
                // Do not advance k: continue from the interpolated point on the same segment.
            } else {
                // Consume the whole segment and move on.
                remaining -= seg
                prev = q
                k += 1
            }
        }
        // Pad with the last point if floating-point rounding left us short.
        while result.count < numPoints {
            result.append(prev)
        }
        return result
    }

    /// Total polyline length.
    private static func pathLength(_ points: [StrokePoint]) -> Float {
        guard points.count >= 2 else { return 0 }
        var len: Float = 0
        for i in 1..<points.count {
            len += dist(points[i - 1], points[i])
        }
        return len
    }

    /// Rotate about the centroid so the indicative angle (centroid -> first point) points at 0.
    private static func rotateToIndicativeAngle(_ points: [StrokePoint]) -> [StrokePoint] {
        let c = centroid(points)
        let dx = points[0].x - c.x
        let dy = points[0].y - c.y
        // Degenerate strokes (first point == centroid) need no rotation;
        // avoids atan2 work on a zero-length indicative vector.
        guard dx != 0 || dy != 0 else { return points }
        let angle = -atan2f(dy, dx)
        let cosA = cosf(angle)
        let sinA = sinf(angle)
        return points.map { p in
            let x = p.x - c.x
            let y = p.y - c.y
            return StrokePoint(x: x * cosA - y * sinA + c.x,
                               y: x * sinA + y * cosA + c.y)
        }
    }

    /// Uniformly scale so the bounding box fits within scaleFactor x scaleFactor.
    private static func scaleToBoundingBox(_ points: [StrokePoint]) -> [StrokePoint] {
        var minX = Float.greatestFiniteMagnitude, minY = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude, maxY = -Float.greatestFiniteMagnitude
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let width = maxX - minX
        let height = maxY - minY
        guard width > 0 || height > 0 else { return points } // fully degenerate stroke
        // Scale ratio per $1: the smaller of squareSize/width and squareSize/height,
        // i.e. the uniform scale that fits the whole bounding box inside the square.
        // A zero side (perfectly horizontal/vertical line) suggests an infinite
        // ratio, so min() naturally keeps the finite, sane ratio of the other side.
        let sx = width > 0 ? scaleFactor / width : .infinity
        let sy = height > 0 ? scaleFactor / height : .infinity
        let scale = min(sx, sy)
        return points.map { StrokePoint(x: $0.x * scale, y: $0.y * scale) }
    }

    /// Translate so the centroid sits at the origin.
    private static func translateToOrigin(_ points: [StrokePoint]) -> [StrokePoint] {
        let c = centroid(points)
        return points.map { StrokePoint(x: $0.x - c.x, y: $0.y - c.y) }
    }

    /// Geometric centroid of a point list.
    private static func centroid(_ points: [StrokePoint]) -> StrokePoint {
        guard !points.isEmpty else { return StrokePoint(x: 0, y: 0) }
        var sx: Float = 0, sy: Float = 0
        for p in points { sx += p.x; sy += p.y }
        let n = Float(points.count)
        return StrokePoint(x: sx / n, y: sy / n)
    }

    /// Euclidean distance between two points.
    private static func dist(_ a: StrokePoint, _ b: StrokePoint) -> Float {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return sqrtf(dx * dx + dy * dy)
    }
}
