// Built and run by ./behind-text, the script beside this file.
//
// While the text is up:  out = front text over ( mask * source + (1 - mask) * (words over source) )
// The mask is 1 on the person. Blending uses the stored pixel values with no colour conversion.
import AVFoundation
import CoreImage
import CoreText
import Vision

// The safe area, in pixels of a 1080x1920 frame, y measured down from the top. It keeps text clear of the buttons and
// captions that phone video apps draw over the picture.
let safeTop: CGFloat = 270, safeBottom: CGFloat = 1248, safeSide: CGFloat = 65      // Meta's safe area
let wordWidth: CGFloat = 900
let tuck: CGFloat = 90                // the last line's bottom edge is this far below the top of the hair
let frontHeight: CGFloat = 150
let lineStep: CGFloat = 1.13          // from one line to the next, in capital heights
let capOne: CGFloat = 270, capTwo: CGFloat = 195      // tallest capitals, for one line and for two
let secondAfter = 0.25                // the second part follows this long after the first unless --second says when
// Choices made here, not in the note.
let tuckShare: CGFloat = 0.45         // small words tuck less, so the head does not swallow them
let tailDepth: CGFloat = 50           // Q, J and commas reach further below the line than this (at 1000 points): such words do not tuck
let unsure = 0.15                      // share of half-see-through mask above which a frame counts as failed (a real person: 0.01 to 0.10)
let minCap: CGFloat = 100             // smaller capitals than this are refused as unreadable on a phone
let faceGap: CGFloat = 40, minFrontHeight: CGFloat = 90
let fadeSeconds = 0.3                 // letters fade in from left to right; the text leaves in one frame
let fadeEdge = 0.35                   // width of the soft edge that sweeps across, as a share of the line
let shutter = 0.5                     // moving text blurs over this share of a frame, as a camera's shutter would
let speck = 0.01                      // pieces of the mask smaller than this share of it are dirt, not people

struct Problem: Error { let text: String; init(_ t: String) { text = t } }
nonisolated(unsafe) var tempPath: UnsafeMutablePointer<CChar>?      // removed on failure or Ctrl-C

func quit(_ error: Error) -> Never {
    if let p = tempPath { unlink(p) }
    FileHandle.standardError.write("behind-text: \((error as? Problem)?.text ?? error.localizedDescription)\n".data(using: .utf8)!)
    _exit(1)
}

// MARK: Entrances

/// Where one line is at a moment of its entrance, in 1080x1920 units. The default is its resting place.
struct Pose: Equatable {
    var y: CGFloat = 0                      // moved down by this much
    var scale: CGFloat = 1                  // about the middle of the line
    var opacity: CGFloat = 1
    var below: CGFloat = 1                  // how much shows below the line's own bottom edge
}

/// An entrance starts `lead` seconds before the word is said and lasts `seconds`. Every one ends at the resting pose.
/// calm: fade. medium: rise, reveal. high: land, slam.
enum Entrance: String, CaseIterable {
    case fade, rise, reveal, land, slam
    var seconds: Double { switch self { case .fade: fadeSeconds; case .rise: 0.45; case .reveal: 0.35; case .land: 0.15; case .slam: 0.2 } }
    var lead: Double { switch self { case .fade, .land: 0; case .rise, .reveal: 0.1; case .slam: 0.2 } }

    /// `since` is seconds since the word was said. The fade is drawn by `wiped` instead.
    func pose(_ since: Double, ink: CGRect) -> Pose {
        let u = CGFloat(min(1, max(0, (since + lead) / seconds + 1e-9))), rest = 1 - u
        var p = Pose()
        if u >= 1 || self == .fade { return p }
        if since + lead < -1e-6 { p.opacity = 0; return p }
        switch self {
        case .fade: break
        case .rise: p.y = 330 * pow(rest, 3); p.opacity = min(1, u / 0.35)
        case .reveal: p.y = (ink.height + 24) * pow(rest, 3); p.below = max(0, 2 * u - 1)
        case .land: p.scale = 1 + 0.22 * pow(rest, 2)
        case .slam: p.scale = 1 + 1.5 * (1 - u * u); p.opacity = min(1, u / 0.3)                  // still speeding up when it hits
        }
        return p
    }
    /// The whole picture jumps this much larger when a slammed line hits, and eases back in 0.2 s.
    func bump(_ since: Double) -> CGFloat { self == .slam && since >= -1e-6 && since < 0.2 ? 0.035 * pow(1 - CGFloat(max(0, since)) / 0.2, 2) : 0 }
}

// MARK: Arguments

struct Options {
    var clip = "", lines: [String] = [], out = ""
    var start = 0.0, second: Double?, end: Double?
    var front: String?, wordBottom: CGFloat?, frontTop: CGFloat?
    var entrance = Entrance.fade
    var testMask: String?, testDump: String?, testFrame = 0
}

func parse(_ args: [String]) throws -> Options {
    var o = Options(), plain: [String] = [], i = 0, literal = false
    func number(_ s: String, _ name: String) throws -> CGFloat {
        guard let v = Double(s), v >= safeTop, v <= safeBottom else {
            throw Problem("\(name) must be between \(Int(safeTop)) and \(Int(safeBottom)).")
        }
        return v
    }
    func seconds(_ s: String, _ name: String) throws -> Double {
        guard let v = Double(s), v >= 0, v.isFinite else { throw Problem("\(name) must be a time in seconds.") }
        return v
    }
    while i < args.count {
        let a = args[i]
        if literal || !a.hasPrefix("--") { plain.append(a); i += 1; continue }
        if a == "--" { literal = true; i += 1; continue }
        guard i + 1 < args.count else { throw Problem("\(a) needs a value.") }
        let v = args[i + 1]
        switch a {
        case "--front": o.front = v
        case "--word-bottom": o.wordBottom = try number(v, a)
        case "--front-top": o.frontTop = try number(v, a)
        case "--start": o.start = try seconds(v, a)
        case "--second": o.second = try seconds(v, a)
        case "--end": o.end = try seconds(v, a)
        case "--entrance":
            guard let e = Entrance(rawValue: v) else { throw Problem("--entrance must be one of \(Entrance.allCases.map(\.rawValue).joined(separator: ", ")).") }
            o.entrance = e
        // For test_behind_text.py: a grey PNG used instead of Vision, and unencoded pixels of one frame.
        case "--test-mask": o.testMask = v
        case "--test-dump": o.testDump = v
        case "--test-frame": o.testFrame = Int(v) ?? 0
        default: throw Problem("Unknown option \(a).")
        }
        i += 2
    }
    guard plain.count == 3 else {
        throw Problem("Usage: behind-text CLIP \"FIRST / SECOND\" OUT.mp4 [--start S] [--second S] [--end S] [--entrance NAME] [--front TEXT] [--word-bottom Y] [--front-top Y]")
    }
    o.clip = plain[0]; o.out = plain[2]
    o.lines = plain[1].split(separator: "/", omittingEmptySubsequences: false).map {
        var w = $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        while w.hasSuffix(".") { w.removeLast() }
        return w
    }
    guard !o.lines.contains("") else { throw Problem("The word is empty.") }
    guard o.lines.count <= 2 else { throw Problem("Use at most two lines.") }
    guard o.lines.allSatisfy({ $0.rangeOfCharacter(from: .decimalDigits) == nil }) else {
        throw Problem("The word has a digit, which the head could hide. Put numbers in front with --front.")
    }
    if let f = o.front?.trimmingCharacters(in: .whitespacesAndNewlines) {
        guard !f.isEmpty else { throw Problem("The front text is empty.") }
        guard o.lines.count == 1 else { throw Problem("Use two lines behind, or one line and --front, not both.") }
        o.front = f
    }
    if o.second != nil, o.lines.count == 1, o.front == nil { throw Problem("--second needs a second part.") }
    return o
}

// MARK: Text

/// Outline of the text at 1000 points, and the exact box around its ink.
func outline(_ text: String, _ font: CTFont) throws -> (path: CGPath, box: CGRect) {
    let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
    let path = CGMutablePath(), name = CTFontCopyPostScriptName(font) as String
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        guard CTFontCopyPostScriptName(used) as String == name else {
            throw Problem("The font has no character for part of \"\(text)\".")
        }
        let n = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: n), points = [CGPoint](repeating: .zero, count: n)
        CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &points)
        for k in 0..<n {
            if let g = CTFontCreatePathForGlyph(used, glyphs[k], nil) {
                path.addPath(g, transform: CGAffineTransform(translationX: points[k].x, y: points[k].y))
            }
        }
    }
    let box = path.boundingBoxOfPath
    guard !path.isEmpty, box.width > 0, box.height > 0 else { throw Problem("\"\(text)\" has nothing to draw.") }
    return (path, box)
}

/// A clear layer the size of the upright frame with the text's ink filling `ink` (y down from the top).
func layer(_ path: CGPath, _ box: CGRect, ink: CGRect, size: CGSize, rgb: [CGFloat], shadow: CGFloat) throws -> CIImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw Problem("Could not make the text layer.")
    }
    if shadow > 0 {
        c.setShadow(offset: CGSize(width: 0, height: -shadow / 4), blur: shadow,
                    color: CGColor(colorSpace: space, components: [0, 0, 0, 0.5])!)
    }
    c.setFillColor(CGColor(colorSpace: space, components: rgb.map { $0 / 255 } + [1])!)
    c.translateBy(x: ink.minX, y: size.height - ink.maxY)
    c.scaleBy(x: ink.width / box.width, y: ink.height / box.height)
    c.translateBy(x: -box.minX, y: -box.minY)
    c.addPath(path); c.fillPath()
    return CIImage(cgImage: c.makeImage()!, options: [.colorSpace: NSNull()])
}

// MARK: Finding the person

func grey(_ b: CVPixelBuffer) -> (w: Int, h: Int, px: [UInt8]) {
    CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), stride = CVPixelBufferGetBytesPerRow(b)
    var px = [UInt8](); px.reserveCapacity(w * h)
    if CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent32Float {      // the backup's masks
        for y in 0..<h {
            let row = (CVPixelBufferGetBaseAddress(b)! + y * stride).assumingMemoryBound(to: Float.self)
            for x in 0..<w { px.append(UInt8(max(0, min(1, row[x])) * 255)) }
        }
        return (w, h, px)
    }
    let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h { px.append(contentsOf: UnsafeBufferPointer(start: p + y * stride, count: w)) }
    return (w, h, px)
}

/// Clears small loose pieces, such as hairlines on a wall, that would cut slits in the letters. Changes the mask in place.
func tidy(_ b: CVPixelBuffer) {
    guard CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent8 else { return }
    CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), stride = CVPixelBufferGetBytesPerRow(b)
    let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
    var seen = [Bool](repeating: false, count: w * h), pieces: [[Int]] = [], total = 0
    for y in 0..<h { for x in 0..<w where !seen[y * w + x] && p[y * stride + x] > 0 {
        var piece = [y * w + x], next = 0; seen[y * w + x] = true
        while next < piece.count {
            let q = piece[next], qx = q % w, qy = q / w; next += 1
            for (nx, ny) in [(qx - 1, qy), (qx + 1, qy), (qx, qy - 1), (qx, qy + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                if !seen[ny * w + nx] && p[ny * stride + nx] > 0 { seen[ny * w + nx] = true; piece.append(ny * w + nx) }
            }
        }
        total += piece.count; pieces.append(piece)
    } }
    for piece in pieces where Double(piece.count) < speck * Double(total) { for q in piece { p[q / w * stride + q % w] = 0 } }
}

/// First row (as a share of the height) where the person fills 2% of the columns looked at.
func headTop(_ m: (w: Int, h: Int, px: [UInt8]), columns: ClosedRange<CGFloat> = 0...1) -> CGFloat? {
    let a = max(0, Int(columns.lowerBound * CGFloat(m.w))), b = min(m.w, Int(columns.upperBound * CGFloat(m.w)))
    guard b > a else { return nil }
    let need = max(1, (b - a) / 50)
    for y in 0..<m.h where m.px[(y * m.w + a)..<(y * m.w + b)].reduce(0, { $0 + ($1 > 127 ? 1 : 0) }) >= need {
        return CGFloat(y) / CGFloat(m.h)
    }
    return nil
}

func personRequest() -> VNGeneratePersonSegmentationRequest {
    let r = VNGeneratePersonSegmentationRequest()
    r.qualityLevel = .accurate
    r.outputPixelFormat = kCVPixelFormatType_OneComponent8
    return r
}

/// The person finder's mask, or nil when it is empty or mostly half see-through (the word would ghost over the head).
func sure(_ b: CVPixelBuffer?) -> CVPixelBuffer? {
    guard let b else { return nil }
    tidy(b)
    let m = grey(b)
    guard headTop(m) != nil else { return nil }
    var solid = 0, half = 0
    for v in m.px { if v >= 224 { solid += 1 } else if v >= 32 { half += 1 } }
    return Double(half) > unsure * Double(solid + half) ? nil : b
}

/// Everything that stands out from the background, for frames where the person finder fails.
func foreground(_ handler: VNImageRequestHandler) throws -> CVPixelBuffer? {
    let r = VNGenerateForegroundInstanceMaskRequest()
    try handler.perform([r])
    guard let found = r.results?.first, !found.allInstances.isEmpty else { return nil }
    return try found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler)
}

/// "3-5, 9" for frames 3, 4, 5 and 9.
func spans(_ frames: [Int]) -> String {
    var out: [(Int, Int)] = []
    for f in frames { if let l = out.last, l.1 == f - 1 { out[out.count - 1].1 = f } else { out.append((f, f)) } }
    return out.map { $0.0 == $0.1 ? "\($0.0)" : "\($0.0)-\($0.1)" }.joined(separator: ", ")
}

/// Looks at 9 frames. Returns the middle head-top and the lowest chin, as shares of the height.
func findPerson(_ asset: AVAsset, _ from: Double, _ to: Double) async throws -> (head: CGFloat?, chin: CGFloat?) {
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    var heads: [CGFloat] = [], chins: [CGFloat] = []
    for i in 0..<9 {
        let t = CMTime(seconds: from + (to - from) * (Double(i) + 0.5) / 9, preferredTimescale: 600)
        let image = try await gen.image(at: t).image
        let person = personRequest(), faces = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([person, faces])
        // Everyone close to the camera counts, so the word clears the highest head. Small faces far behind do not.
        let boxes = (faces.results ?? []).map(\.boundingBox), widest = boxes.map(\.width).max() ?? 0
        let near = boxes.filter { $0.width * 2 >= widest }
        // The box can stop short of the chin, so allow 15% more.
        if let chin = near.map({ 1 - $0.minY + $0.height * 0.15 }).max() { chins.append(chin) }
        if let b = try sure(person.results?.first?.pixelBuffer) ?? foreground(handler) {
            let mask = grey(b), columns = near.isEmpty ? [0...1] : near.map { $0.minX...$0.maxX }
            if let top = columns.compactMap({ headTop(mask, columns: $0) }).min() { heads.append(top) }
        }
    }
    return (heads.isEmpty ? nil : heads.sorted()[heads.count / 2], chins.max())
}

// MARK: Main

func run() async throws {
    let o = try parse(Array(CommandLine.arguments.dropFirst()))
    let source = URL(fileURLWithPath: o.clip), out = URL(fileURLWithPath: o.out)
    var st = stat()
    guard FileManager.default.isReadableFile(atPath: source.path) else { throw Problem("Cannot read \(o.clip).") }
    guard out.pathExtension.lowercased() == "mp4" else { throw Problem("The output name must end in .mp4.") }
    guard lstat(out.path, &st) != 0 else { throw Problem("\(o.out) already exists. Choose a new name.") }
    let fontPath = ProcessInfo.processInfo.environment["BEHIND_TEXT_FONT"] ?? ""
    guard let d = (CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: fontPath) as CFURL) as? [CTFontDescriptor])?.first else {
        throw Problem("Cannot load the font at \"\(fontPath)\".")
    }
    let bold = CTFontDescriptorCreateCopyWithAttributes(d, [kCTFontVariationAttribute: [0x77676874: 700]] as CFDictionary)      // 'wght'
    let font = CTFontCreateWithFontDescriptor(bold, 1000, nil)

    // The clip.
    let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw Problem("No video in \(o.clip).") }
    let (formats, transform, fps, rate, timescale, range) = try await video.load(
        .formatDescriptions, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .naturalTimeScale, .timeRange)
    guard let format = formats.first else { throw Problem("The video has no format information.") }
    func tag(_ k: CFString) -> String? { CMFormatDescriptionGetExtension(format, extensionKey: k) as? String }
    let transfer = tag(kCMFormatDescriptionExtension_TransferFunction)
    let hdr = try await video.load(.mediaCharacteristics).contains(.containsHDRVideo)
    if hdr || transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
        || transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String {
        throw Problem("This clip is HDR, which this tool does not handle. Make an SDR copy first, or film with HDR Video off (iPhone Settings, Camera, Record Video).")
    }
    if let par = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [CFString: Any],
       let a = par[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] as? Int,
       let b = par[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] as? Int, a != b {
        throw Problem("This clip has non-square pixels, which this tool does not handle.")
    }
    let upright: CGImagePropertyOrientation, back: CGImagePropertyOrientation
    switch (transform.a.rounded(), transform.b.rounded(), transform.c.rounded(), transform.d.rounded()) {
    case (1, 0, 0, 1): (upright, back) = (.up, .up)
    case (0, 1, -1, 0): (upright, back) = (.right, .left)
    case (-1, 0, 0, -1): (upright, back) = (.down, .down)
    case (0, -1, 1, 0): (upright, back) = (.left, .right)
    default: throw Problem("This clip is mirrored or turned by an unusual angle, which this tool does not handle.")
    }
    let dims = CMVideoFormatDescriptionGetDimensions(format), stored = CGSize(width: Int(dims.width), height: Int(dims.height))
    let size = transform.a.rounded() == 0 ? CGSize(width: stored.height, height: stored.width) : stored
    let sx = size.width / 1080, sy = size.height / 1920

    // When it is up, in seconds from the first frame.
    let length = range.duration.seconds, up = o.start, two = o.lines.count == 2 || o.front != nil
    let second = two ? o.second ?? up + secondAfter : up, down = o.end ?? length
    guard up <= second else { throw Problem("--second must not be before --start.") }
    let entrance = o.entrance, first = up - entrance.lead      // when the first line starts to move
    guard second - entrance.lead + entrance.seconds < down else { throw Problem("The text would leave before it has \(entrance == .fade ? "faded" : "come") in. Move --end later.") }
    guard down <= length + 0.05 else { throw Problem("--end is after the clip ends (\(String(format: "%.2f", length)) s).") }

    // Where the text goes, in 1080x1920 units.
    var testMask: CIImage?, head: CGFloat?, chin: CGFloat?
    if let path = o.testMask {
        guard let m = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.colorSpace: NSNull()]) else { throw Problem("Cannot read the test mask.") }
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(m.extent.width), Int(m.extent.height), kCVPixelFormatType_OneComponent8, nil, &b)
        CIContext(options: [.workingColorSpace: NSNull()]).render(m, to: b!, bounds: m.extent, colorSpace: nil)
        tidy(b!)
        testMask = CIImage(cvPixelBuffer: b!, options: [.colorSpace: NSNull()]); head = headTop(grey(b!))
    } else {
        (head, chin) = try await findPerson(asset, range.start.seconds + up, range.start.seconds + down)
        guard head != nil else { throw Problem("No person found in this clip.") }
    }
    func scaled(_ r: CGRect) -> CGRect { CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy) }
    func place(_ r: CGRect) -> String { "x \(Int(r.minX.rounded()))-\(Int(r.maxX.rounded())), y \(Int(r.minY.rounded()))-\(Int(r.maxY.rounded()))" }

    // The lines, each centred on 0, in font units. y is up, and the first line's baseline is highest.
    let cap = try outline("H", font).box.height
    var words: [(path: CGPath, box: CGRect, at: CGRect)] = []
    for (i, text) in o.lines.enumerated() {
        let t = try outline(text, font)
        words.append((t.path, t.box, CGRect(x: -t.box.width / 2, y: t.box.minY - CGFloat(i) * lineStep * cap, width: t.box.width, height: t.box.height)))
    }
    let block = words.reduce(CGRect.null) { $0.union($1.at) }, last = words.last!
    // k is 1080x1920 units per font unit, upwards. sx/sy keeps letters in proportion on frames that are not 9:16.
    let wide = sy / sx
    // A hidden tail changes the word, so a last line with tails stops at the top of the hair.
    let tucks = last.box.minY >= -tailDepth
    var k = min(wordWidth / (block.width * wide), (words.count == 1 ? capOne : capTwo) / cap)
    if let b = o.wordBottom { k = min(k, (b - safeTop) / block.height) }
    else if let head {
        let wall = head * 1920 - safeTop
        guard wall > 0 else { throw Problem("No wall above the head inside the safe area. Film with more space above, or set --word-bottom.") }
        // bottom = hair + min(tuck, tuckShare * last line), so the block fits when either of these allows it.
        k = min(k, !tucks ? wall / block.height : min((wall + tuck) / block.height, wall / (block.height - tuckShare * last.box.height)))
    } else { throw Problem("The mask is empty. Set --word-bottom.") }
    let said = o.lines.joined(separator: " / "), widest = k * block.width * wide >= wordWidth - 0.5
    guard k * cap >= minCap else {
        throw Problem(widest ? "\"\(said)\" is too long to be readable on a phone. Use fewer or shorter words."
                             : "Not enough wall above the head for \"\(said)\" to be readable. Film with more space above, use one line, or set --word-bottom.")
    }
    let bottom = min(safeBottom, o.wordBottom ?? head! * 1920 + (tucks ? min(tuck, k * last.box.height * tuckShare) : 0))
    let inks = words.map { CGRect(x: 540 + $0.at.minX * k * wide, y: bottom - ($0.at.maxY - block.minY) * k, width: $0.at.width * k * wide, height: $0.at.height * k) }
    let wordInk = inks.reduce(CGRect.null) { $0.union($1) }
    let white: [CGFloat] = [255, 255, 255], shade = 44 * min(sx, sy)
    let wordLayers = try zip(words, inks).map { try layer($0.path, $0.box, ink: scaled($1), size: size, rgb: white, shadow: shade) }

    var frontLayer: CIImage?, frontInk: CGRect?
    if let f = o.front {
        let t = try outline(f, font), r = t.box.height / t.box.width * sx / sy
        guard let top = o.frontTop ?? chin.map({ max(safeTop, $0 * 1920 + faceGap) }) else {
            throw Problem("No face found, so there is no place to put the front text. Set --front-top.")
        }
        let fw = min(wordWidth, min(frontHeight, safeBottom - top - 1) / r), fh = fw * r
        guard fh >= minFrontHeight else {
            throw Problem(fw < wordWidth ? "Not enough space below the face for the front text inside the safe area. Set --front-top." : "\"\(f)\" is too long to be readable. Shorten it.")
        }
        let ink = CGRect(x: 540 - fw / 2, y: top, width: fw, height: fh)
        guard ink.minY >= wordInk.maxY || wordInk.minY >= ink.maxY else { throw Problem("The front text would sit on top of the word. Change --front-top or --word-bottom.") }
        frontInk = ink
        frontLayer = try layer(t.path, t.box, ink: scaled(ink), size: size, rgb: white, shadow: shade)
    }

    // Reader and writer. The file appears under its final name only when it is complete.
    let temp = out.deletingLastPathComponent().appendingPathComponent(".behind-text-\(UUID().uuidString).mp4")
    tempPath = strdup(temp.path)
    signal(SIGINT) { _ in if let p = tempPath { unlink(p) }; _exit(130) }
    signal(SIGTERM) { _ in if let p = tempPath { unlink(p) }; _exit(143) }
    let reader = try AVAssetReader(asset: asset), writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
    let videoOut = AVAssetReaderTrackOutput(track: video, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(videoOut)
    let hevc = CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC
    let bits = max(Double(rate) * 1.5, Double(size.width * size.height) * Double(max(fps, 24)) * 0.25)
    let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
        AVVideoWidthKey: Int(stored.width), AVVideoHeightKey: Int(stored.height),
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: tag(kCMFormatDescriptionExtension_ColorPrimaries) ?? AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: transfer ?? AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: tag(kCMFormatDescriptionExtension_YCbCrMatrix) ?? AVVideoYCbCrMatrix_ITU_R_709_2],
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(bits)]])
    videoIn.transform = transform
    videoIn.mediaTimeScale = timescale
    writer.add(videoIn)

    // Audio is copied untouched when it is AAC. Other mono or stereo sound becomes AAC, which MP4 needs.
    var audio: [(AVAssetWriterInput, AVAssetReaderTrackOutput)] = []
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    var kinds: [(AVAssetTrack, CMFormatDescription, AudioStreamBasicDescription)] = []
    for t in tracks {
        guard let f = try await t.load(.formatDescriptions).first, let a = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee else { throw Problem("Cannot read an audio track.") }
        kinds.append((t, f, a))
    }
    let aac: Set<AudioFormatID> = [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2]
    let hasAAC = kinds.contains { aac.contains($0.2.mFormatID) }
    for (t, f, a) in kinds {
        let pair: (AVAssetWriterInput, AVAssetReaderTrackOutput)
        if aac.contains(a.mFormatID) {
            pair = (AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: f), AVAssetReaderTrackOutput(track: t, outputSettings: nil))
        } else if hasAAC {
            print("Note: left out an extra audio track that is not AAC (such as spatial audio)."); continue
        } else if a.mChannelsPerFrame <= 2 {
            print("Note: the sound was converted to AAC for MP4.")
            pair = (AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: min(48000, a.mSampleRate), AVNumberOfChannelsKey: Int(a.mChannelsPerFrame),
                AVEncoderBitRateKey: 128000 * Int(a.mChannelsPerFrame)]), AVAssetReaderTrackOutput(track: t, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM]))
        } else { throw Problem("The sound has \(a.mChannelsPerFrame) channels and is not AAC, which this tool does not handle.") }
        guard reader.canAdd(pair.1), writer.canAdd(pair.0) else { throw Problem("Cannot copy the sound into an MP4.") }
        reader.add(pair.1); writer.add(pair.0); audio.append(pair)
    }
    guard reader.startReading() else { throw reader.error ?? Problem("Cannot decode the clip.") }
    guard writer.startWriting() else { throw writer.error ?? Problem("Cannot write the output.") }
    writer.startSession(atSourceTime: .zero)

    let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    let request = personRequest(), sequence = VNSequenceRequestHandler()
    let frame = CGRect(origin: .zero, size: size)
    var pool: CVPixelBufferPool?
    CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: Int(stored.width),
        kCVPixelBufferHeightKey: Int(stored.height), kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pool)
    var count = 0, missed: [Int] = [], backup: [Int] = [], start: Double?
    var small: [UInt8]?, still = 255.0, cuts: [Double] = [], hidden: [Double] = []
    /// An image squeezed to n x n pixels, red channel, 0 to 255.
    func squeeze(_ i: CIImage, _ n: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let s = i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY)).samplingLinear()
            .transformed(by: CGAffineTransform(scaleX: CGFloat(n) / i.extent.width, y: CGFloat(n) / i.extent.height))
        context.render(s, toBitmap: &px, rowBytes: n * 4, bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8, colorSpace: nil)
        return stride(from: 0, to: px.count, by: 4).map { px[$0] }
    }

    func draw(_ sample: CMSampleBuffer) throws -> CMSampleBuffer {
        guard let input = CMSampleBufferGetImageBuffer(sample) else { throw Problem("Frame \(count) has no picture.") }
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        if start == nil { start = time }
        let picture = CIImage(cvPixelBuffer: input, options: [.colorSpace: NSNull()]).oriented(upright)
        var mask = testMask
        let now = time - start!, near = now >= first - 0.5 && now <= down + 0.5      // a little early, so the finder settles
        if mask == nil && near {
            try sequence.perform([request], on: input, orientation: upright)
            if let b = sure(request.results?.first?.pixelBuffer) {
                mask = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()])
            } else {
                if let b = try foreground(VNImageRequestHandler(cvPixelBuffer: input, orientation: upright)) {
                    mask = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()]); if now >= first && now < down { backup.append(count) }
                } else if now >= first && now < down { missed.append(count) }
            }
        }
        let t = time - start!
        // Opacity at a share s of the line's width, a share u of the way through the fade: (u (1 + edge) - s) / edge, from 0 to 1.
        func wiped(_ i: CIImage, _ ink: CGRect, _ from: Double) -> CIImage {
            let u = (t - from) / fadeSeconds
            if u >= 1 { return i }
            let r = scaled(ink), sweep = CGFloat(max(0, u) * (1 + fadeEdge))
            let solid = r.minX + r.width * (sweep - CGFloat(fadeEdge)), clear = r.minX + r.width * sweep
            let ramp = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: solid, y: 0), "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 1),
                "inputPoint1": CIVector(x: clear, y: 0), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)])!.outputImage!.cropped(to: frame)
            return i.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: ramp])
        }
        // A line on its way in. Movement is averaged over the time the shutter is open, in steps of about 2 pixels.
        func entering(_ i: CIImage, _ ink: CGRect, _ from: Double) -> CIImage {
            if entrance == .fade { return wiped(i, ink, from) }
            let open = shutter / Double(max(fps, 1)), a = entrance.pose(t - from, ink: ink), b = entrance.pose(t - from + open, ink: ink)
            if a == Pose() { return i }
            if a.opacity == 0 && b.opacity == 0 { return CIImage.empty() }
            let r = scaled(ink), middle = CGPoint(x: r.midX, y: size.height - r.midY)
            let travel = abs(a.y - b.y) * sy + abs(a.scale - b.scale) * max(r.width, r.height) / 2
            let steps = min(48, max(1, Int((travel / 2).rounded(.up))))
            var sum: CIImage?
            for n in 0..<steps {
                let p = entrance.pose(t - from + open * Double(n) / Double(steps), ink: ink)
                let move = CGAffineTransform(translationX: middle.x, y: middle.y - p.y * sy).scaledBy(x: p.scale, y: p.scale).translatedBy(x: -middle.x, y: -middle.y)
                // Only alpha is scaled: this filter works on colour before alpha is multiplied in.
                let one = i.transformed(by: move).cropped(to: frame).applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: p.opacity / CGFloat(steps))])
                sum = sum.map { one.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? one
            }
            var made = sum!
            if a.below < 1 {      // a soft edge along the line's own bottom
                let y = size.height - r.maxY, ramp = CIFilter(name: "CILinearGradient", parameters: [
                    "inputPoint0": CIVector(x: 0, y: y - 4 * sy), "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 1),
                    "inputPoint1": CIVector(x: 0, y: y - 16 * sy), "inputColor1": CIColor(red: a.below, green: a.below, blue: a.below, alpha: a.below)])!.outputImage!.cropped(to: frame)
                made = made.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: ramp])
            }
            return made
        }
        let half = 0.5 / Double(max(fps, 1))      // the cut lands on the frame nearest --end
        let shown = t >= first - 1e-6 && (t < down - half || o.end == nil)
        var result = picture
        if shown {
            // A picture cut: far more change than between the two frames before it.
            let s = squeeze(picture, 32)
            if let old = small {
                let change = Double(zip(s, old).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(s.count)
                if change > 12 && change > 4 * still { cuts.append(t) }
                still = change
            } else { still = 0 }
            small = s
            for (i, l) in wordLayers.enumerated() { result = entering(l, inks[i], i == 0 ? up : second).composited(over: result) }
            if let m = mask {
                let fit = m.samplingLinear().clampedToExtent().transformed(by: CGAffineTransform(scaleX: size.width / m.extent.width, y: size.height / m.extent.height)).cropped(to: frame)
                if t >= (two ? second : up) + 0.5 || (t >= up && down - up < 1) {
                    let r = scaled(wordInk), m = squeeze(fit.cropped(to: CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)), 32)
                    hidden.append(Double(m.reduce(0) { $0 + Int($1) }) / Double(255 * m.count))
                }
                result = picture.applyingFilter("CIBlendWithRedMask", parameters: [kCIInputBackgroundImageKey: result, kCIInputMaskImageKey: fit])
            }
            if let f = frontLayer { result = entering(f, frontInk!, second).composited(over: result) }
            let bump = entrance.bump(t - up) + (two ? entrance.bump(t - second) : 0)
            if bump > 0 {
                result = result.clampedToExtent().transformed(by: CGAffineTransform(translationX: frame.midX, y: frame.midY).scaledBy(x: 1 + bump, y: 1 + bump).translatedBy(x: -frame.midX, y: -frame.midY)).cropped(to: frame)
            }
        }
        if let prefix = o.testDump, count == o.testFrame {
            for (name, image) in [("source", picture), ("out", result)] {
                var data = Data(count: Int(size.width * size.height) * 4)
                data.withUnsafeMutableBytes { context.render(image, toBitmap: $0.baseAddress!, rowBytes: Int(size.width) * 4, bounds: frame, format: .RGBA8, colorSpace: nil) }
                try data.write(to: URL(fileURLWithPath: "\(prefix).\(name).rgba"), options: .withoutOverwriting)
            }
        }
        var output: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &output)
        guard let output else { throw Problem("Out of memory for frames.") }
        CVBufferPropagateAttachments(input, output)
        context.render(result.oriented(back), to: output, bounds: CGRect(origin: .zero, size: stored), colorSpace: nil)
        var timing = CMSampleTimingInfo(), description: CMVideoFormatDescription?, made: CMSampleBuffer?
        CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing)
        timing.decodeTimeStamp = .invalid
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: output, formatDescriptionOut: &description)
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: output, formatDescription: description!, sampleTiming: &timing, sampleBufferOut: &made)
        guard let made else { throw Problem("Could not make frame \(count).") }
        return made
    }

    await withTaskGroup(of: Void.self) { group in
        func pump(_ input: AVAssetWriterInput, _ label: String, _ next: @escaping () throws -> CMSampleBuffer?) {
            group.addTask {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    var over = false
                    input.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
                        while !over && input.isReadyForMoreMediaData {
                            autoreleasepool {
                                do {
                                    if let s = try next() {
                                        guard input.append(s) else { throw writer.error ?? Problem("Writing failed.") }
                                        return
                                    }
                                } catch { quit(error) }      // the other track may be waiting, so stop everything here
                                over = true; input.markAsFinished(); done.resume()
                            }
                        }
                    }
                }
            }
        }
        pump(videoIn, "video") {
            while let s = videoOut.copyNextSampleBuffer() {
                if CMSampleBufferGetNumSamples(s) == 0 { continue }
                let made = try draw(s); count += 1; return made
            }
            return nil
        }
        for (i, a) in audio.enumerated() { pump(a.0, "audio\(i)") { a.1.copyNextSampleBuffer() } }
    }
    guard reader.status == .completed else { throw reader.error ?? writer.error ?? Problem("Reading stopped early.") }
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Problem("Writing failed.") }
    guard renamex_np(temp.path, out.path, UInt32(RENAME_EXCL)) == 0 else { throw Problem("Could not save \(o.out): \(String(cString: strerror(errno))).") }

    print("Saved \(out.path)")
    print("\(count) frames. \"\(said)\" at \(place(wordInk))" + (frontInk.map { ". Front text at \(place($0))" } ?? "") + " (1080x1920 units).")
    print(String(format: "Up from %.2f to %.2f s. Hide the small captions for that time.", max(0, first), down))
    if down - up < 1 || down - up > 2 { print("Note: it is up for \(String(format: "%.1f", down - up)) s. The style is 1 to 2 s, leaving on a cut in the pause after the line.") }
    if !cuts.isEmpty { print("LOOK AT THIS: the picture cuts at \(cuts.map { String(format: "%.2f", $0) }.joined(separator: ", ")) s while the word is up. It was placed for one shot, so end it on the cut, or start it there.") }
    let share = hidden.isEmpty ? 0 : hidden.reduce(0, +) / Double(hidden.count)
    if share > 0.35 { print("LOOK AT THIS: people cover about \(Int((share * 100).rounded()))% of the word's space, so it may be hard to read. Raise it with a smaller --word-bottom.") }
    if !backup.isEmpty { print("LOOK AT THESE FRAMES: the person finder failed in \(backup.count) of \(count), so everything in the foreground hides the word there: \(spans(backup)).") }
    if !missed.isEmpty { print("DO NOT USE AS IS: nobody found in \(missed.count) of \(count) frames, so the word sits in front there: \(spans(missed)). Put the word on a plain part of the clip, or use a normal caption.") }
}

do { try await run() } catch { quit(error) }
