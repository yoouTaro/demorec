import CoreMedia
import Foundation

/// Cursor position in source-video pixels (top-left origin).
public struct Sample: Codable, Sendable { public var t: Double; public var x: Double; public var y: Double; public var down: Bool; public var inside: Bool
    public init(t: Double, x: Double, y: Double, down: Bool, inside: Bool) { self.t = t; self.x = x; self.y = y; self.down = down; self.inside = inside } }
public struct Rect: Codable, Sendable { public var x: Double; public var y: Double; public var w: Double; public var h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h } }
/// Hold the camera on a point (source pixels) between a and b (source seconds), at zoom z.
public struct Focus: Codable, Sendable, Equatable { public var a: Double; public var b: Double; public var x: Double; public var y: Double; public var z: Double
    public init(a: Double, b: Double, x: Double, y: Double, z: Double) { self.a = a; self.b = b; self.x = x; self.y = y; self.z = z } }
/// A click: source time (seconds) and point (source pixels, top-left origin).
public struct Click: Codable, Sendable, Equatable { public var t: Double; public var x: Double; public var y: Double
    public init(t: Double, x: Double, y: Double) { self.t = t; self.x = x; self.y = y } }

/// How a take looks. Every field has a default so old session.json files still decode.
public struct Style: Codable, Sendable, Equatable {
    public var background = "gradient"   // "gradient" | "color" | "image" | "none" (no padding, output = window shape)
    public var gradient = 0              // index into Style.gradients
    public var color = "#1C1C1E"         // hex, for background "color"
    public var image: String?            // file path, for background "image" (aspect-fill)
    public var padding = 0.07            // space around the window, fraction of the canvas per side
    public var radius: Double?           // corner radius, fraction of window width; nil = session.radius ?? 0.012
    public var shadow = true             // soft drop shadow under the window
    public var cursor = "white"          // "white" | "black" | "arrow-mac" | "hand" | "crosshair" | "ibeam" | "image" | "hidden"
    public var cursorImage: String?      // file path (png/pdf/svg), for cursor "image"
    public var cursorHotspot: [Double]?  // [fx, fy] 0...1 from the image's top-left; nil = [0, 0]
    public var cursorSize = 1.0          // multiplier
    public var click = "dot"             // "dot" | "ring" | "none"
    public var clickColor = "#FFD61A"    // hex
    public var clickSize = 1.0           // multiplier
    public var scale = 1.0               // export size: 1 = 1080p, 2 = 4K (preview stays 1x)
    public init() {}
    /// Gradient presets as (top-left hex, bottom-right hex). Index 0 is today's blue.
    public static let gradients: [(String, String)] = [
        ("#6BCCFC", "#2E8FF5"), ("#FF9A8B", "#FF6A88"), ("#A18CD1", "#FBC2EB"), ("#43E97B", "#38F9D7"),
        ("#FA709A", "#FEE140"), ("#30CFD0", "#330867"), ("#232526", "#414345"), ("#F5F7FA", "#C3CFE2"),
    ]
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self), z = Style()
        background = try c.decodeIfPresent(String.self, forKey: .background) ?? z.background
        gradient = try c.decodeIfPresent(Int.self, forKey: .gradient) ?? z.gradient
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? z.color
        image = try c.decodeIfPresent(String.self, forKey: .image)
        padding = try c.decodeIfPresent(Double.self, forKey: .padding) ?? z.padding
        radius = try c.decodeIfPresent(Double.self, forKey: .radius)
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? z.shadow
        cursor = try c.decodeIfPresent(String.self, forKey: .cursor) ?? z.cursor
        cursorImage = try c.decodeIfPresent(String.self, forKey: .cursorImage)
        cursorHotspot = try c.decodeIfPresent([Double].self, forKey: .cursorHotspot)
        cursorSize = try c.decodeIfPresent(Double.self, forKey: .cursorSize) ?? z.cursorSize
        click = try c.decodeIfPresent(String.self, forKey: .click) ?? z.click
        clickColor = try c.decodeIfPresent(String.self, forKey: .clickColor) ?? z.clickColor
        clickSize = try c.decodeIfPresent(Double.self, forKey: .clickSize) ?? z.clickSize
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? z.scale
    }
}

/// Everything the renderer needs, saved next to raw.mov as session.json.
public struct Session: Codable, Sendable {
    public var crop: Rect?            // part of raw.mov to show (e.g. the screen inside the Simulator bezel)
    public var radius: Double?        // screen corner radius as a fraction of its width
    public var samples: [Sample]
    public var clicks: [Click]?       // recorded clicks; when nil they are detected from samples
    public var focus: [Focus]?        // explicit zooms; when set, clicks don't auto-zoom
    public var autoZoom: Double?      // zoom level on each click when there is no focus list
    public var cuts: [[Double]]?      // source time ranges to drop
    public var splits: [Double]?      // extra clip boundaries in source seconds (sorted, unique); clips are cut/split segments
    public var style: Style?          // look: background, cursor, clicks, output scale; nil = defaults
    public init(crop: Rect? = nil, radius: Double? = nil, samples: [Sample], clicks: [Click]? = nil,
                focus: [Focus]? = nil, autoZoom: Double? = nil, cuts: [[Double]]? = nil, style: Style? = nil, splits: [Double]? = nil) {
        self.crop = crop; self.radius = radius; self.samples = samples; self.clicks = clicks
        self.focus = focus; self.autoZoom = autoZoom; self.cuts = cuts; self.style = style; self.splits = splits
    }
}

func hostNow() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

public func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func sessionDir(_ name: String) -> URL {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd-HHmmss"
    let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies/demorec/\(name)-\(f.string(from: Date()))")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

public func loadSession(in dir: URL) throws -> Session {
    try JSONDecoder().decode(Session.self, from: Data(contentsOf: dir.appendingPathComponent("session.json")))
}

public func saveSession(_ s: Session, in dir: URL) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? enc.encode(s).write(to: dir.appendingPathComponent("session.json"))
}

func ease(_ f: Double) -> Double { f < 0.5 ? 2 * f * f : 1 - pow(-2 * f + 2, 2) / 2 }
