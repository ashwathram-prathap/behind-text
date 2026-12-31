// Built and run by ./behind-text, the script beside this file.
//
// Every frame:  out = front number over ( mask * source + (1 - mask) * (word over source) )
// The mask is 1 on the person. Blending uses the stored pixel values with no colour conversion.
import AVFoundation
import CoreImage
import CoreText
import Vision

// The safe area, in pixels of a 1080x1920 frame, y measured down from the top. It keeps text clear of the buttons and
// captions that phone video apps draw over the picture.
let safeTop: CGFloat = 270, safeBottom: CGFloat = 1260, safeSide: CGFloat = 120
let wordWidth: CGFloat = 838          // "about 840"; 2 less so edge smoothing stays inside the safe area
let tuck: CGFloat = 60                // word's bottom edge below the top of the hair
let frontHeight: CGFloat = 150
// Limits on size and position.
let wordMaxHeight: CGFloat = 360      // stops two-letter words filling the frame
let tuckShare: CGFloat = 0.25         // small words tuck less, so the head does not swallow them
let tailDepth: CGFloat = 50           // g j p q y reach further below the line than this (at 1000 points): such words do not tuck
let unsure = 0.15                      // share of half-see-through mask above which a frame counts as failed (a real person: 0.01 to 0.10)
let minFontSize: CGFloat = 110        // smaller than this is refused as unreadable on a phone
let faceGap: CGFloat = 40, minFrontHeight: CGFloat = 90
let fadeSeconds = 0.2

struct Problem: Error { let text: String; init(_ t: String) { text = t } }
nonisolated(unsafe) var tempPath: UnsafeMutablePointer<CChar>?      // removed on failure or Ctrl-C

func quit(_ error: Error) -> Never {
    if let p = tempPath { unlink(p) }
    FileHandle.standardError.write("behind-text: \((error as? Problem)?.text ?? error.localizedDescription)\n".data(using: .utf8)!)
    _exit(1)
}

// MARK: Arguments

struct Options {
    var clip = "", word = "", out = ""
    var front: String?, wordBottom: CGFloat?, frontTop: CGFloat?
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
        // For test_behind_text.py: a grey PNG used instead of Vision, and unencoded pixels of one frame.
        case "--test-mask": o.testMask = v
        case "--test-dump": o.testDump = v
        case "--test-frame": o.testFrame = Int(v) ?? 0
        default: throw Problem("Unknown option \(a).")
        }
        i += 2
    }
    guard plain.count == 3 else {
        throw Problem("Usage: behind-text CLIP WORD OUT.mp4 [--front NUMBER] [--word-bottom Y] [--front-top Y]")
    }
    o.clip = plain[0]; o.out = plain[2]
    var w = plain[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    while w.hasSuffix(".") { w.removeLast() }
    guard !w.isEmpty else { throw Problem("The word is empty.") }
    guard w.rangeOfCharacter(from: .decimalDigits) == nil else {
        throw Problem("The word has a digit, which the head could hide. Put numbers in front with --front.")
    }
    o.word = w
    if let f = o.front?.trimmingCharacters(in: .whitespacesAndNewlines) {
        guard !f.isEmpty else { throw Problem("The front number is empty.") }
        o.front = f
    }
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
            throw Problem("Inter Tight Black has no character for part of \"\(text)\".")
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
func findPerson(_ asset: AVAsset, _ duration: Double) async throws -> (head: CGFloat?, chin: CGFloat?) {
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    var heads: [CGFloat] = [], chins: [CGFloat] = []
    for i in 0..<9 {
        let t = CMTime(seconds: duration * (Double(i) + 0.5) / 9, preferredTimescale: 600)
        let image = try await gen.image(at: t).image
        let person = personRequest(), faces = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([person, faces])
        let face = faces.results?.max { $0.boundingBox.width < $1.boundingBox.width }?.boundingBox
        // The box can stop short of the chin, so allow 15% more.
        if let face { chins.append(1 - face.minY + face.height * 0.15) }
        if let b = try sure(person.results?.first?.pixelBuffer) ?? foreground(handler), let top = headTop(grey(b), columns: (face?.minX ?? 0)...(face?.maxX ?? 1)) {
            heads.append(top)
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
    let font = CTFontCreateWithFontDescriptor(d, 1000, nil)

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

    // Where the text goes, in 1080x1920 units.
    var testMask: CIImage?, head: CGFloat?, chin: CGFloat?
    if let path = o.testMask {
        guard let m = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.colorSpace: NSNull()]) else { throw Problem("Cannot read the test mask.") }
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(m.extent.width), Int(m.extent.height), kCVPixelFormatType_OneComponent8, nil, &b)
        CIContext(options: [.workingColorSpace: NSNull()]).render(m, to: b!, bounds: m.extent, colorSpace: nil)
        testMask = m; head = headTop(grey(b!))
    } else {
        (head, chin) = try await findPerson(asset, range.duration.seconds)
        guard head != nil else { throw Problem("No person found in this clip.") }
    }
    func scaled(_ r: CGRect) -> CGRect { CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy) }
    func place(_ r: CGRect) -> String { "x \(Int(r.minX.rounded()))-\(Int(r.maxX.rounded())), y \(Int(r.minY.rounded()))-\(Int(r.maxY.rounded()))" }

    let word = try outline(o.word, font)
    // k is 1080x1920 units per font unit. sx/sy keeps letters in proportion on frames that are not 9:16.
    let ratio = word.box.height / word.box.width * sx / sy      // height over width, in those units
    // A hidden tail changes the word ("joy" reads as "jov"), so words with tails stop at the top of the hair.
    let deep = word.box.minY < -tailDepth ? 0 : tuck
    var room = wordMaxHeight
    if let b = o.wordBottom { room = min(room, b - safeTop) }
    else if let head {
        let wall = head * 1920 - safeTop
        guard wall > 0 else { throw Problem("No wall above the head inside the safe area. Film with more space above, or set --word-bottom.") }
        room = min(room, deep == 0 ? wall : wall < tuck * (1 / tuckShare - 1) ? wall / (1 - tuckShare) : wall + tuck, safeBottom - safeTop)
    } else { throw Problem("The mask is empty. Set --word-bottom.") }
    let w = min(wordWidth, room / ratio), h = w * ratio
    guard w / word.box.width * 1000 * sx / min(sx, sy) >= minFontSize else {
        throw Problem(w < wordWidth ? "Not enough wall above the head for \"\(o.word)\" to be readable. Film with more space above, or set --word-bottom."
                                    : "\"\(o.word)\" is too long to be readable on a phone. Use a shorter word.")
    }
    let bottom = min(safeBottom, o.wordBottom ?? head! * 1920 + min(deep, h * tuckShare))
    let wordInk = CGRect(x: 540 - w / 2, y: bottom - h, width: w, height: h)
    let wordLayer = try layer(word.path, word.box, ink: scaled(wordInk), size: size, rgb: [0xf6, 0xf3, 0xee], shadow: 0)

    var frontLayer: CIImage?, frontInk: CGRect?
    if let f = o.front {
        let t = try outline(f, font), r = t.box.height / t.box.width * sx / sy
        guard let top = o.frontTop ?? chin.map({ max(safeTop, $0 * 1920 + faceGap) }) else {
            throw Problem("No face found, so there is no place to put the number. Set --front-top.")
        }
        let fw = min(wordWidth, min(frontHeight, safeBottom - top - 1) / r), fh = fw * r
        guard fh >= minFrontHeight else {
            throw Problem(fw < wordWidth ? "Not enough space below the face for the number inside the safe area. Set --front-top." : "\"\(f)\" is too long to be readable. Shorten it.")
        }
        let ink = CGRect(x: 540 - fw / 2, y: top, width: fw, height: fh)
        guard ink.minY >= wordInk.maxY || wordInk.minY >= ink.maxY else { throw Problem("The number would sit on top of the word. Change --front-top or --word-bottom.") }
        frontInk = ink
        frontLayer = try layer(t.path, t.box, ink: scaled(ink), size: size, rgb: [255, 255, 255], shadow: 24 * min(sx, sy))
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

    func draw(_ sample: CMSampleBuffer) throws -> CMSampleBuffer {
        guard let input = CMSampleBufferGetImageBuffer(sample) else { throw Problem("Frame \(count) has no picture.") }
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        if start == nil { start = time }
        let picture = CIImage(cvPixelBuffer: input, options: [.colorSpace: NSNull()]).oriented(upright)
        var mask = testMask
        if mask == nil {
            try sequence.perform([request], on: input, orientation: upright)
            if let b = sure(request.results?.first?.pixelBuffer) {
                mask = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()])
            } else {
                if let b = try foreground(VNImageRequestHandler(cvPixelBuffer: input, orientation: upright)) {
                    mask = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()]); backup.append(count)
                } else { missed.append(count) }
            }
        }
        let fade = CGFloat(min(1, (time - start!) / fadeSeconds))
        func faded(_ i: CIImage) -> CIImage {
            fade >= 1 ? i : i.applyingFilter("CIColorMatrix", parameters: [      // layers are premultiplied; this scales opacity
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: fade)])
        }
        var result = faded(wordLayer).composited(over: picture)
        if let m = mask {
            let fit = m.samplingLinear().clampedToExtent().transformed(by: CGAffineTransform(scaleX: size.width / m.extent.width, y: size.height / m.extent.height)).cropped(to: frame)
            result = picture.applyingFilter("CIBlendWithRedMask", parameters: [kCIInputBackgroundImageKey: result, kCIInputMaskImageKey: fit])
        }
        if let f = frontLayer { result = faded(f).composited(over: result) }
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
    print("\(count) frames. Word \"\(o.word)\" at \(place(wordInk))" + (frontInk.map { ". Number at \(place($0))" } ?? "") + " (1080x1920 units).")
    if !backup.isEmpty { print("LOOK AT THESE FRAMES: the person finder failed in \(backup.count) of \(count), so everything in the foreground hides the word there: \(spans(backup)).") }
    if !missed.isEmpty { print("DO NOT USE AS IS: nobody found in \(missed.count) of \(count) frames, so the word sits in front there: \(spans(missed)). Put the word on a plain part of the clip, or use a normal caption.") }
}

do { try await run() } catch { quit(error) }
