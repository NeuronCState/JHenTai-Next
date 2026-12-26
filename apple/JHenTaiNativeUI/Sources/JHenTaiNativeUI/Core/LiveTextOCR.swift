import Foundation
import Vision
import ImageIO
import CoreGraphics
import CoreImage
import NaturalLanguage
import Translation

/// Apple Live Text OCR (Vision framework). This file is intentionally free of
/// Flutter / UIKit / AppKit imports so the exact same source compiles in both
/// the iOS and macOS Runner targets. The MethodChannel wiring lives in the
/// per-platform AppDelegate / MainFlutterWindow.
///
/// Contract (invoked as method `recognizeText` on `channelName`):
///   input : { path: String,
///             languages: [String]?,   // BCP-47 codes; empty/nil => auto/OS default
///             automaticallyDetectsLanguage: Bool,
///             recognitionLevel: String?,  // "accurate" (default) | "fast"
///             maxDimension: Int?,          // downscale if the longest edge exceeds this
///             orientationOverride: Int? }  // EXIF 1-8; 0/absent => read from the file
///   output: { width: Double, height: Double,     // original upright pixel size
///             orientation: Int,
///             lines: [ { text, confidence, left, top, width, height } ] }
///   `left/top/width/height` are in TOP-LEFT-origin pixel coordinates of the
///   original upright image (the space Flutter's image translation overlay uses).
public enum LiveTextOCR {
  public static let channelName = "top.jtmonster.jhentai.live_text_ocr"

  /// The document request recognizes upright tategaki as well as horizontal
  /// lines. Older Vision text requests miss upright Japanese columns entirely.
  /// Use one modern pass for Japanese/auto, keeping explicit other languages
  /// on the lighter text request and retaining it as an OS/error fallback.
  public static func recognize(arguments: [String: Any]) async throws -> [String: Any] {
    let languages = arguments["languages"] as? [String] ?? []
    let automatic = arguments["automaticallyDetectsLanguage"] as? Bool ?? languages.isEmpty
    let needsVerticalJapanese = automatic || languages.contains {
      $0.lowercased().split(separator: "-").first == "ja"
    }
    if #available(iOS 26.0, macOS 26.0, *), needsVerticalJapanese {
      if let result = try? await recognizeDocument(arguments: arguments),
         let lines = result["lines"] as? [[String: Any]], !lines.isEmpty {
        return result
      }
    }
    return try run(arguments: arguments)
  }

  @available(iOS 26.0, macOS 26.0, *)
  private static func recognizeDocument(arguments: [String: Any]) async throws -> [String: Any] {
    let (workingImage, orientation, upright, _, _) = try prepareImage(arguments)
    var request = RecognizeDocumentsRequest()
    if let languages = arguments["languages"] as? [String], !languages.isEmpty {
      let filtered = resolveDocumentLanguages(languages, supported: request.supportedRecognitionLanguages)
      if !filtered.isEmpty { request.textRecognitionOptions.recognitionLanguages = filtered }
    }
    request.textRecognitionOptions.automaticallyDetectLanguage =
      arguments["automaticallyDetectsLanguage"] as? Bool ?? false
    request.barcodeDetectionOptions.enabled = false
    let observations = try await request.perform(on: workingImage, orientation: orientation)
    let recognizedLines: [RecognizedTextObservation] = observations.flatMap { observation in
      return observation.document.text.lines
    }
    let lines = deduplicateLines(recognizedLines.compactMap { line -> [String: Any]? in
      let text = line.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      let box = line.boundingBox.cgRect
      return [
        "text": text,
        "confidence": Double(line.confidence),
        "left": Double(box.minX * upright.width),
        "top": Double((1 - box.maxY) * upright.height),
        "width": Double(box.width * upright.width),
        "height": Double(box.height * upright.height),
      ]
    })
    return ["width": Double(upright.width), "height": Double(upright.height),
            "orientation": orientation.rawValue, "lines": lines]
  }

  private static func prepareImage(_ arguments: [String: Any]) throws ->
    (CGImage, CGImagePropertyOrientation, CGSize, CGImage, Int) {
    guard let path = arguments["path"] as? String else {
      throw NSError(domain: "LiveTextOCR", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Missing 'path'"])
    }
    let url = URL(fileURLWithPath: path)

    // ImageIO so the same code runs on iOS and macOS and we can read EXIF.
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw NSError(domain: "LiveTextOCR", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Cannot load image at \(path)"])
    }

    // Orientation: an explicit override wins; otherwise use the file's EXIF tag.
    var orientation = CGImagePropertyOrientation.up
    if let override = arguments["orientationOverride"] as? Int, (1...8).contains(override),
       let ori = CGImagePropertyOrientation(rawValue: UInt32(override)) {
      orientation = ori
    } else if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let raw = props[kCGImagePropertyOrientation] as? UInt32,
              let ori = CGImagePropertyOrientation(rawValue: raw) {
      orientation = ori
    }

    // Original upright pixel dimensions; 90-degree orientations swap width/height.
    let rawSize = CGSize(width: cgImage.width, height: cgImage.height)
    let upright = uprightSize(for: rawSize, orientation: orientation)

    // Optional downscale of large pages. Coordinates stay in the ORIGINAL space
    // because we scale Vision's normalized boxes by the original upright size.
    let maxDimension = arguments["maxDimension"] as? Int ?? 2200
    let workingImage: CGImage
    if maxDimension > 0 && max(cgImage.width, cgImage.height) > maxDimension,
       let downscaled = downscaled(cgImage, toFit: maxDimension) {
      workingImage = downscaled
    } else {
      workingImage = cgImage
    }

    return (workingImage, orientation, upright, cgImage, maxDimension)
  }

  public static func run(arguments: [String: Any]) throws -> [String: Any] {
    let (workingImage, orientation, upright, cgImage, maxDimension) = try prepareImage(arguments)

    let request = VNRecognizeTextRequest()
    request.recognitionLevel =
      (arguments["recognitionLevel"] as? String) == "fast" ? .fast : .accurate

    var filteredLanguages: [String] = []
    if let languages = arguments["languages"] as? [String], !languages.isEmpty {
      let supported = (try? request.supportedRecognitionLanguages()) ?? []
      filteredLanguages = resolveTextRequestLanguages(languages, supported: supported)
      if !filteredLanguages.isEmpty {
        request.recognitionLanguages = filteredLanguages
      }
    }
    if #available(iOS 16.0, macOS 13.0, *) {
      request.automaticallyDetectsLanguage = arguments["automaticallyDetectsLanguage"] as? Bool ?? false
    }

    let handler = VNImageRequestHandler(cgImage: workingImage, orientation: orientation, options: [:])
    try handler.perform([request])
    // Read through the base type: VNRequest.results is [Any]?, so this cast is
    // a genuine downcast on every SDK revision (no-op warning is avoided).
    let observations = (request as VNRequest).results as? [VNRecognizedTextObservation] ?? []

    var lines: [[String: Any]] = observations.compactMap { observation in
      guard let candidate = observation.topCandidates(1).first else { return nil }
      let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      let box = observation.boundingBox
      return [
        "text": text,
        "confidence": Double(candidate.confidence),
        "left": Double(box.minX * upright.width),
        "top": Double((1 - box.maxY) * upright.height),
        "width": Double(box.width * upright.width),
        "height": Double(box.height * upright.height),
      ]
    }
    // Vision can make the same mistake as PP-OCR on manga tategaki: adjacent
    // columns at the page margin are fused into wide horizontal observations.
    // Re-run only those margins after rotating the whole crop 90 degrees so
    // Vision sees the columns in its normal horizontal reading direction.
    if shouldProbeVerticalMargins(lines, upright: upright) {
      let uprightSource = makeUprightImage(cgImage, orientation: orientation)
      let uprightWorking: CGImage
      if maxDimension > 0 && max(uprightSource.width, uprightSource.height) > maxDimension,
         let downscaled = downscaled(uprightSource, toFit: maxDimension) {
        uprightWorking = downscaled
      } else {
        uprightWorking = uprightSource
      }
      let fallback = (try? recognizeRotatedMargins(
        in: uprightWorking,
        originalSize: upright,
        languages: filteredLanguages,
        recognitionLevel: (arguments["recognitionLevel"] as? String) == "fast" ? "fast" : "accurate",
        automaticallyDetectsLanguage: arguments["automaticallyDetectsLanguage"] as? Bool ?? false)) ?? []
      if !fallback.isEmpty {
        lines.removeAll { line in
          // A successful probe on one edge must not erase text on the
          // opposite edge or an unrelated English bubble in the same margin.
          let original = lineRect(line)
          return fallback.contains { recovered in
            let replacement = lineRect(recovered)
            let overlap = original.intersection(replacement)
            return !overlap.isNull && overlap.width * overlap.height >=
              0.5 * min(original.width * original.height,
                        replacement.width * replacement.height)
          }
        }
        lines.append(contentsOf: fallback)
      }
    }
    lines = deduplicateLines(lines)
    // Comic reading order. Vertical-text (tategaki) pages read right-to-left,
    // so when the majority of lines are tall columns we sort by left descending
    // (rightmost column first) then top; otherwise top-to-bottom, left-to-right.
    let tallCount = lines.filter {
      ($0["height"] as? Double ?? 0) > ($0["width"] as? Double ?? 0) * 1.4
    }.count
    let mostlyVertical = !lines.isEmpty && tallCount * 2 > lines.count
    lines.sort {
      if mostlyVertical {
        let left0 = $0["left"] as? Double ?? 0
        let left1 = $1["left"] as? Double ?? 0
        if left0 != left1 { return left0 > left1 }
        return ($0["top"] as? Double ?? 0) < ($1["top"] as? Double ?? 0)
      }
      let top0 = $0["top"] as? Double ?? 0
      let top1 = $1["top"] as? Double ?? 0
      if top0 != top1 { return top0 < top1 }
      return ($0["left"] as? Double ?? 0) < ($1["left"] as? Double ?? 0)
    }

    return [
      "width": Double(upright.width),
      "height": Double(upright.height),
      "orientation": orientation.rawValue,
      "lines": lines,
    ]
  }

  private static func shouldProbeVerticalMargins(_ lines: [[String: Any]],
                                                   upright: CGSize) -> Bool {
    let edgeLines = lines.filter { line in
      let left = line["left"] as? Double ?? 0
      let width = line["width"] as? Double ?? 0
      return isInTextMargin(left: left, width: width, sourceWidth: upright.width)
    }
    guard edgeLines.count >= 2 else { return false }
    let hasTallEdge = edgeLines.contains { line in
      let width = line["width"] as? Double ?? 0
      let height = line["height"] as? Double ?? 0
      return height > width * 1.35
    }
    let hasJapanese = edgeLines.contains { line in
      guard let text = line["text"] as? String else { return false }
      return text.unicodeScalars.contains {
        (0x3040...0x30ff).contains($0.value) || (0x3400...0x9fff).contains($0.value)
      }
    }
    return hasTallEdge || (hasJapanese && edgeLines.count >= 4 &&
                          upright.width > upright.height * 0.9)
  }

  private static func lineRect(_ line: [String: Any]) -> CGRect {
    CGRect(x: line["left"] as? Double ?? 0,
           y: line["top"] as? Double ?? 0,
           width: line["width"] as? Double ?? 0,
           height: line["height"] as? Double ?? 0)
  }

  private static func isInTextMargin(left: Double,
                                     width: Double,
                                     sourceWidth: CGFloat) -> Bool {
    let right = left + width
    return left <= Double(sourceWidth) * 0.22 || right >= Double(sourceWidth) * 0.78
  }

  private static func makeUprightImage(_ image: CGImage,
                                       orientation: CGImagePropertyOrientation) -> CGImage {
    guard orientation != .up else { return image }
    let ci = CIImage(cgImage: image).oriented(forExifOrientation: Int32(orientation.rawValue))
    return CIContext().createCGImage(ci, from: ci.extent) ?? image
  }

  private static func recognizeRotatedMargins(in source: CGImage,
                                              originalSize: CGSize,
                                              languages: [String],
                                              recognitionLevel: String,
                                              automaticallyDetectsLanguage: Bool) throws -> [[String: Any]] {
    let marginWidth = min(source.width,
                          max(192, min(720, Int(Double(source.width) * 0.22))))
    let margins = Array(Set([0, max(0, source.width - marginWidth)])).sorted()
    var result: [[String: Any]] = []
    for marginLeft in margins {
      guard let crop = source.cropping(to: CGRect(x: marginLeft,
                                                   y: 0,
                                                   width: marginWidth,
                                                   height: source.height)),
            let rotated = rotateClockwise(crop) else { continue }
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = recognitionLevel == "fast" ? .fast : .accurate
      if !languages.isEmpty {
        request.recognitionLanguages = languages
      }
      if #available(iOS 16.0, macOS 13.0, *) {
        request.automaticallyDetectsLanguage = automaticallyDetectsLanguage
      }
      let handler = VNImageRequestHandler(cgImage: rotated, orientation: .up, options: [:])
      try handler.perform([request])
      let observations = (request as VNRequest).results as? [VNRecognizedTextObservation] ?? []
      for observation in observations {
        guard let candidate = observation.topCandidates(1).first else { continue }
        let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        let box = observation.boundingBox
        let rotatedWidth = Double(rotated.width)
        let rotatedHeight = Double(rotated.height)
        let x0 = Double(box.minX) * rotatedWidth
        let x1 = Double(box.maxX) * rotatedWidth
        let y0 = Double(1 - box.maxY) * rotatedHeight
        let y1 = Double(1 - box.minY) * rotatedHeight
        // Inverse of rotateClockwise: rotated (x, y) -> source (y, H - x).
        let sourceCorners = [(y0, rotatedWidth - x0),
                             (y1, rotatedWidth - x0),
                             (y0, rotatedWidth - x1),
                             (y1, rotatedWidth - x1)]
        let minX = sourceCorners.map { $0.0 }.min() ?? 0
        let maxX = sourceCorners.map { $0.0 }.max() ?? 0
        let minY = sourceCorners.map { $0.1 }.min() ?? 0
        let maxY = sourceCorners.map { $0.1 }.max() ?? 0
        let scaleX = Double(originalSize.width) / Double(source.width)
        let scaleY = Double(originalSize.height) / Double(source.height)
        let left = (Double(marginLeft) + minX) * scaleX
        let top = minY * scaleY
        let width = (maxX - minX) * scaleX
        let height = (maxY - minY) * scaleY
        guard isInTextMargin(left: left, width: width, sourceWidth: originalSize.width),
              height > width * 1.2 else { continue }
        result.append(["text": text,
                       "confidence": Double(candidate.confidence),
                       "left": left,
                       "top": top,
                       "width": width,
                       "height": height])
      }
    }
    return result
  }

  private static func rotateClockwise(_ image: CGImage) -> CGImage? {
    let width = image.height
    let height = image.width
    guard let context = CGContext(data: nil,
                                  width: width,
                                  height: height,
                                  bitsPerComponent: image.bitsPerComponent,
                                  bytesPerRow: 0,
                                  space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: image.bitmapInfo.rawValue) else { return nil }
    context.translateBy(x: CGFloat(width), y: 0)
    context.rotate(by: .pi / 2)
    context.draw(image, in: CGRect(x: 0, y: 0,
                                   width: CGFloat(image.width),
                                   height: CGFloat(image.height)))
    return context.makeImage()
  }

  private static func uprightSize(for size: CGSize,
                                  orientation: CGImagePropertyOrientation) -> CGSize {
    switch orientation {
    case .left, .leftMirrored, .right, .rightMirrored:
      return CGSize(width: size.height, height: size.width)
    default:
      return size
    }
  }

  private static func downscaled(_ image: CGImage, toFit maxDimension: Int) -> CGImage? {
    let scale = min(1.0, CGFloat(maxDimension) / CGFloat(max(image.width, image.height)))
    let width = max(1, Int(CGFloat(image.width) * scale))
    let height = max(1, Int(CGFloat(image.height) * scale))
    guard let context = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      return image
    }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage() ?? image
  }

  // MARK: - Apple on-device translation

  /// Error codes produced by [translate]:
  /// 10 = empty text, 11 = TRANSLATION_UNAVAILABLE (OS too old or pair unsupported),
  /// 12 = translation failed, 13 = TRANSLATION_NOT_INSTALLED (language pack missing).
  ///
  /// Accepts `lines: [String]` and returns `["lines": [String]]` with the SAME
  /// count so the read-page overlay keeps a 1:1 mapping between source blocks
  /// and translated lines. Translating the whole page as one blob would merge
  /// or drop lines, which both misaligns the overlay and loses dialogue.
  public static func translate(arguments: [String: Any]) async throws -> [String: Any] {
    let lines: [String]
    if let rawLines = arguments["lines"] as? [String], !rawLines.isEmpty {
      lines = rawLines
    } else if let text = arguments["text"] as? String, !text.isEmpty {
      lines = [text]
    } else {
      throw NSError(domain: "LiveTextOCR", code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "Empty text"])
    }
    let targetCode = (arguments["target"] as? String) ?? "zh-Hans"
    let sourceCode = arguments["source"] as? String
    let joined = lines.joined(separator: "\n")

    // The Translation framework is only constructible on iOS 26 / macOS 26+
    // with the current SDK. On older systems fall through to UNAVAILABLE so the
    // caller can degrade (e.g. fall back to the configured third-party API).
    if #available(iOS 26.0, macOS 26.0, *) {
      let target = Locale.Language(identifier: targetCode)
      let source: Locale.Language
      if let sourceCode, !sourceCode.isEmpty {
        source = Locale.Language(identifier: sourceCode)
      } else {
        source = Locale.Language(identifier: detectSourceLanguage(joined))
      }
      // Prefer the high-fidelity model for quality (casual/manga dialogue is
      // where the default/low-latency strategy degrades most). Keep the
      // availability probe on the same strategy so asset status matches.
      let session: TranslationSession
      let availability: LanguageAvailability
      if #available(iOS 26.4, macOS 26.4, *) {
        session = TranslationSession(
          installedSource: source, target: target, preferredStrategy: .highFidelity)
        availability = LanguageAvailability(preferredStrategy: .highFidelity)
      } else {
        session = TranslationSession(installedSource: source, target: target)
        availability = LanguageAvailability()
      }
      // The pair must be installed for on-device translation. `supported` but
      // not `installed` means the user has to install the language pack first
      // (iPhone: Settings > Translate > Downloaded Languages; macOS: System
      // Settings > General > Language & Region > Translation Languages);
      // apps cannot always trigger that download themselves.
      let status = await availability.status(from: source, to: target)
      switch status {
      case .unsupported:
        throw NSError(domain: "LiveTextOCR", code: 11,
                      userInfo: [NSLocalizedDescriptionKey: "TRANSLATION_UNAVAILABLE"])
      case .supported:
        // Try to download; report NOT_INSTALLED if that is not permitted.
        do {
          try await session.prepareTranslation()
        } catch {
          NSLog("LiveTextOCR prepareTranslation failed: \(error)")
          throw NSError(domain: "LiveTextOCR", code: 13,
                        userInfo: [NSLocalizedDescriptionKey: "TRANSLATION_NOT_INSTALLED",
                                   NSDebugDescriptionErrorKey: (error as NSError).localizedDescription])
        }
      case .installed:
        break
      @unknown default:
        break
      }
      do {
        let translated = try await translateLines(lines, session: session)
        return ["lines": translated]
      } catch {
        let message = (error as NSError).localizedDescription
        NSLog("LiveTextOCR translate failed: \(error)")
        throw NSError(domain: "LiveTextOCR", code: 12,
                      userInfo: [NSLocalizedDescriptionKey: "TRANSLATION_FAILED",
                                 NSDebugDescriptionErrorKey: message])
      }
    }
    throw NSError(domain: "LiveTextOCR", code: 11,
                  userInfo: [NSLocalizedDescriptionKey: "TRANSLATION_UNAVAILABLE"])
  }

  /// Translates lines preserving the count. Uses the batched API so each line
  /// keeps its own translation; falls back to per-line calls (keeping the
  /// source text for any line that fails) so the overlay never loses a bubble.
  @available(iOS 18.0, macOS 15.0, *)
  private static func translateLines(_ lines: [String],
                                     session: TranslationSession) async throws -> [String] {
    // Translate only non-empty lines; empty slots are passed through as-is so
    // the returned array always has the same length as `lines`.
    let indices = lines.indices.filter {
      !lines[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    let nonEmpty = indices.map { lines[$0] }
    guard !nonEmpty.isEmpty else { return lines }

    var translated = lines
    do {
      let requests = indices.map { index in
        TranslationSession.Request(
          sourceText: lines[index],
          clientIdentifier: String(index))
      }
      let responses = try await session.translations(from: requests)
      guard responses.count == indices.count else { throw NSError(domain: "LiveTextOCR", code: 12, userInfo: [:]) }
      for (offset, response) in responses.enumerated() {
        let index: Int
        if let id = response.clientIdentifier, let parsed = Int(id), translated.indices.contains(parsed) {
          index = parsed
        } else {
          index = indices[offset]
        }
        let source = lines[index]
        let value = sanitizeTranslatedText(response.targetText, source: source)
        translated[index] = value.isEmpty ? source : value
      }
      return translated
    } catch {
      // Batch failed (e.g. one line is untranslatable): translate one by one,
      // falling back to the source line so every bubble keeps its slot.
      for index in indices {
        let source = lines[index]
        do {
          let response = try await session.translate(source)
          let value = sanitizeTranslatedText(response.targetText, source: source)
          translated[index] = value.isEmpty ? source : value
        } catch {
          translated[index] = source
        }
      }
      return translated
    }
  }

  /// Resolves requested BCP-47 language codes against Vision's supported
  /// `VNRecognizeTextRequest` identifiers, allowing short codes like `"ja"` or
  /// `"ko"` to match region-qualified identifiers like `"ja-JP"` or `"ko-KR"`.
  private static func resolveTextRequestLanguages(_ requested: [String],
                                                  supported: [String]) -> [String] {
    var resolved: [String] = []
    var seen = Set<String>()
    for raw in requested {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      let reqLang = Locale.Language(identifier: trimmed)
      let match: String? =
        supported.first { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        ?? supported.first { candidate in
          let candLang = Locale.Language(identifier: candidate)
          guard candLang.languageCode == reqLang.languageCode else { return false }
          if let reqScript = reqLang.script {
            return candLang.script == reqScript
          }
          return true
        }
      if let match, seen.insert(match).inserted {
        resolved.append(match)
      }
    }
    return resolved
  }

  @available(iOS 26.0, macOS 26.0, *)
  private static func resolveDocumentLanguages(_ requested: [String],
                                               supported: [Locale.Language]) -> [Locale.Language] {
    var resolved: [Locale.Language] = []
    for raw in requested {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      let reqLang = Locale.Language(identifier: trimmed)
      let match: Locale.Language? =
        supported.first { $0 == reqLang }
        ?? supported.first { candidate in
          guard candidate.languageCode == reqLang.languageCode else { return false }
          if let reqScript = reqLang.script {
            return candidate.script == reqScript
          }
          return true
        }
      if let match, !resolved.contains(match) {
        resolved.append(match)
      }
    }
    return resolved
  }

  /// Drops duplicate OCR lines produced when overlapping document regions or
  /// rotated-margin passes emit the same bubble twice.
  private static func deduplicateLines(_ lines: [[String: Any]]) -> [[String: Any]] {
    guard lines.count > 1 else { return lines }
    var kept: [[String: Any]] = []
    for line in lines {
      let rect = lineRect(line)
      let area = rect.width * rect.height
      let text = (line["text"] as? String ?? "")
      let norm = normalizeForDedup(text)
      let conf = line["confidence"] as? Double ?? 0

      if let existingIdx = kept.firstIndex(where: { existing in
        let existingRect = lineRect(existing)
        let overlap = rect.intersection(existingRect)
        guard !overlap.isNull else { return false }
        let minArea = min(area, existingRect.width * existingRect.height)
        guard minArea > 0, (overlap.width * overlap.height) >= 0.65 * minArea else {
          return false
        }
        let existingNorm = normalizeForDedup(existing["text"] as? String ?? "")
        guard !norm.isEmpty && !existingNorm.isEmpty else { return false }
        return norm == existingNorm || norm.contains(existingNorm) || existingNorm.contains(norm)
      }) {
        let existing = kept[existingIdx]
        let existingText = existing["text"] as? String ?? ""
        let existingConf = existing["confidence"] as? Double ?? 0
        if text.count > existingText.count || (text.count == existingText.count && conf > existingConf) {
          kept[existingIdx] = line
        }
      } else {
        kept.append(line)
      }
    }
    return kept
  }

  private static func normalizeForDedup(_ text: String) -> String {
    text.components(separatedBy: .whitespacesAndNewlines).joined().lowercased()
  }

  /// Cleans Apple on-device translation output when the generative strategy
  /// repeats the entire translated utterance back-to-back (e.g. "你好！你好！"
  /// or "你好\n你好") even though the source text was not doubled.
  private static func sanitizeTranslatedText(_ raw: String, source: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 4 else { return trimmed }
    // Preserve intentional repetition if the source itself is already doubled.
    if hasDoubledRepeat(source.trimmingCharacters(in: .whitespacesAndNewlines)) {
      return trimmed
    }
    // 1. Identical non-empty lines repeated (e.g. "A\nA" or "A\nA\nA").
    let splitLines = trimmed
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if splitLines.count >= 2 {
      let first = splitLines[0]
      if first.count >= 2 && splitLines.allSatisfy({ $0 == first }) {
        return first
      }
    }
    // 2. Inline exact repeat (e.g. "你好！你好！" or "Hello world. Hello world.").
    if let collapsed = collapseExactRepeat(trimmed) {
      return collapsed
    }
    return trimmed
  }

  private static func hasDoubledRepeat(_ text: String) -> Bool {
    guard text.count >= 4 else { return false }
    let lines = text
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if lines.count >= 2 && lines[0].count >= 2 && lines.allSatisfy({ $0 == lines[0] }) {
      return true
    }
    return collapseExactRepeat(text) != nil
  }

  private static func collapseExactRepeat(_ text: String) -> String? {
    let chars = Array(text)
    let n = chars.count
    // Check k = 2 or 3 identical contiguous copies (optionally separated by spaces).
    for k in [2, 3] {
      if n >= k * 2 && n % k == 0 {
        let partLen = n / k
        let first = String(chars[0..<partLen]).trimmingCharacters(in: .whitespacesAndNewlines)
        if first.count >= 2 {
          var allMatch = true
          for copy in 1..<k {
            let slice = String(chars[(copy * partLen)..<((copy + 1) * partLen)])
              .trimmingCharacters(in: .whitespacesAndNewlines)
            if slice != first {
              allMatch = false
              break
            }
          }
          if allMatch { return first }
        }
      }
    }
    // Check two identical halves separated by whitespace (e.g. "Hello! Hello!").
    let mid = n / 2
    for delta in -2...2 {
      let splitIdx = mid + delta
      guard splitIdx > 1 && splitIdx < n - 1 else { continue }
      let left = String(chars[0..<splitIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
      let right = String(chars[splitIdx..<n]).trimmingCharacters(in: .whitespacesAndNewlines)
      if left.count >= 2 && left == right {
        return left
      }
    }
    return nil
  }

  private static func detectSourceLanguage(_ text: String) -> String {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    guard let language = recognizer.dominantLanguage?.rawValue else { return "en" }
    return language
  }
}
