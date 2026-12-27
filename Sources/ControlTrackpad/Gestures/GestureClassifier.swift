//
//  GestureClassifier.swift
//
//  Turns a sampled trackpad stroke into an action.
//
//  Recognition uses $N Unistroke ($1, Lee & Ng, UIST 2010) as implemented
//  in Unistroke.swift: point resampling, centroid + scale normalization and
//  path-distance matching against templates. Scores are 0...1 (1 = perfect).
//
//  Built-in shapes are generated procedurally (so no resource files are
//  needed) and can be rebound or disabled per shape through
//  `AppSettings.shared.presetShapeOverrides`. User-drawn shapes from the
//  recorder participate with priority over presets.
//

import Foundation

/// A recognized stroke: which shape it matched and how confident the match is.
struct GestureResult {
    /// Shape identifier ("circle", "check", … or a custom-shape id).
    let label: String
    /// The action configured for that shape.
    let action: ActionConfig
    /// Confidence in 0...1, where 1 is a perfect match.
    let score: Float
}

/// A built-in gesture shape and the action it performs by default.
struct PresetShape {
    let name: String
    let displayName: String
    let symbolName: String
    let defaultAction: ActionConfig
}

/// Classifies trackpad strokes against preset and user-recorded shapes.
enum GestureClassifier {

    /// Default recognition threshold: strokes farther than this from every
    /// template are not recognized.
    static let threshold: Float = 2.0

    /// Minimum points a stroke must have to be classified at all.
    private static let minimumPointCount = 8

    // MARK: - Preset shapes

    /// The built-in shapes shown in the settings UI.
    static let presetShapes: [PresetShape] = [
        PresetShape(
            name: "circle",
            displayName: L10n.t("Circle", "Daire"),
            symbolName: "circle",
            defaultAction: ActionConfig(kind: .preset, value: PresetAction.missionControl.rawValue)
        ),
        PresetShape(
            name: "check",
            displayName: L10n.t("Check", "Onay İşareti"),
            symbolName: "checkmark",
            defaultAction: ActionConfig(kind: .preset, value: PresetAction.screenshotArea.rawValue)
        ),
        PresetShape(
            name: "v",
            displayName: L10n.t("V", "V"),
            symbolName: "chevron.down",
            defaultAction: ActionConfig(kind: .preset, value: PresetAction.notes.rawValue)
        ),
        PresetShape(
            name: "l",
            displayName: L10n.t("L", "L"),
            symbolName: "ellipse",
            defaultAction: ActionConfig(kind: .preset, value: PresetAction.showDesktop.rawValue)
        ),
    ]

    /// Procedurally generated templates (>= 32 points each) for the built-in
    /// shapes, in the normalized unit square with y-up (y = 1 is the top of
    /// the trackpad, matching Bridge.swift's conversion).
    static func presetTemplates() -> [GestureTemplate] {
        presetShapes.map { GestureTemplate(name: $0.name, points: templatePoints(for: $0.name)) }
    }

    /// Point list for one built-in shape.
    private static func templatePoints(for name: String) -> [StrokePoint] {
        switch name {
        case "circle":
            // 48 evenly spaced samples around a full circle.
            let count = 48
            let radius: Float = 0.4
            let center = SIMD2<Float>(0.5, 0.5)
            return (0..<count).map { index in
                let angle = Float(index) / Float(count) * 2 * .pi
                return StrokePoint(
                    x: center.x + radius * cos(angle),
                    y: center.y + radius * sin(angle)
                )
            }
        case "check":
            // Down-stroke then up-stroke: the classic checkmark.
            return polyline([
                SIMD2<Float>(0.05, 0.45),
                SIMD2<Float>(0.40, 0.05),
                SIMD2<Float>(0.95, 0.95),
            ])
        case "v":
            return polyline([
                SIMD2<Float>(0.05, 0.95),
                SIMD2<Float>(0.50, 0.05),
                SIMD2<Float>(0.95, 0.95),
            ])
        case "l":
            return polyline([
                SIMD2<Float>(0.15, 0.95),
                SIMD2<Float>(0.15, 0.08),
                SIMD2<Float>(0.90, 0.08),
            ])
        default:
            return []
        }
    }

    /// Densifies a corner list into `pointCount` equally spaced points along
    /// the polyline so presets and recorded shapes have comparable point
    /// counts.
    private static func polyline(_ corners: [SIMD2<Float>], pointCount: Int = 40) -> [StrokePoint] {
        guard corners.count >= 2 else { return [] }
        var segmentLengths: [Float] = []
        var total: Float = 0
        for i in 0..<(corners.count - 1) {
            let delta = corners[i + 1] - corners[i]
            let length = (delta.x * delta.x + delta.y * delta.y).squareRoot()
            segmentLengths.append(length)
            total += length
        }
        guard total > 0 else { return [] }

        var points: [StrokePoint] = []
        points.reserveCapacity(pointCount)
        for i in 0..<pointCount {
            let target = total * Float(i) / Float(pointCount - 1)
            var remaining = target
            var segmentIndex = 0
            while segmentIndex < segmentLengths.count - 1, remaining > segmentLengths[segmentIndex] {
                remaining -= segmentLengths[segmentIndex]
                segmentIndex += 1
            }
            let length = segmentLengths[segmentIndex]
            let ratio = length > 0 ? min(remaining / length, 1) : 0
            let p = corners[segmentIndex] + (corners[segmentIndex + 1] - corners[segmentIndex]) * ratio
            points.append(StrokePoint(x: p.x, y: p.y))
        }
        return points
    }

    // MARK: - Recognition

    /// Recognizes a stroke, preferring user-recorded shapes over presets.
    ///
    /// Custom shapes are matched first: the best custom match wins outright,
    /// matching the "draw it yourself means it exactly" behavior. When no
    /// custom shape matches, the enabled, non-rebound presets are matched and
    /// the best candidate wins.
    ///
    /// - Parameter points: the stroke in the normalized unit square (y-up).
    /// - Returns: the recognition result, or nil when nothing matches.
    static func classify(points: [StrokePoint]) -> GestureResult? {
        guard points.count >= minimumPointCount else { return nil }

        let settings = AppSettings.shared

        // 1. User-recorded shapes.
        let custom = settings.customShapes
        if !custom.isEmpty {
            let templates = custom.map {
                GestureTemplate(name: $0.id.uuidString, points: $0.points)
            }
            if let match = UnistrokeRecognizer.recognize(
                points: points,
                templates: templates,
                threshold: threshold
            ) {
                guard let shape = custom.first(where: { $0.id.uuidString == match.templateName }) else {
                    return nil
                }
                return GestureResult(label: shape.name, action: shape.action, score: match.score)
            }
        }

        // 2. Preset shapes, honoring per-shape overrides.
        var templates: [GestureTemplate] = []
        var actionByTemplate: [String: ActionConfig] = [:]
        for preset in presetShapes {
            let override = settings.presetShapeOverrides[preset.name]
            if let override, override.kind == .none {
                continue // disabled
            }
            templates.append(GestureTemplate(name: preset.name, points: templatePoints(for: preset.name)))
            actionByTemplate[preset.name] = override ?? preset.defaultAction
        }
        guard !templates.isEmpty else { return nil }

        guard let match = UnistrokeRecognizer.recognize(
            points: points,
            templates: templates,
            threshold: threshold
        ), let action = actionByTemplate[match.templateName] else {
            return nil
        }
        return GestureResult(label: match.templateName, action: action, score: match.score)
    }

    /// Convenience for the Bridge: the action configured for a stroke's best
    /// match, or nil when the stroke is unrecognized.
    static func recordAction(for points: [StrokePoint]) -> ActionConfig? {
        classify(points: points)?.action
    }
}
