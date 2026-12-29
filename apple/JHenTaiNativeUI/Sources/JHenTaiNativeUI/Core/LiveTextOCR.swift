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
///             lines: [ { text, confidence, left, top, width, height } ],
///             containers: [ { blockIndices, left, top, width, height, confidence } ] }
///   `left/top/width/height` are in TOP-LEFT-origin pixel coordinates of the
///   original upright image (the space Flutter's image translation overlay uses).
public enum LiveTextOCR {
  public static let channelName = "top.jtmonster.jhentai.live_text_ocr"

  /// Entry point used by both macOS and iOS hosts.
  ///
  /// For macOS 26 / iOS 26+, runs a calibrated manga-aware pipeline:
  /// 1. Detects enclosed white speech bubbles & caption boxes via fast CCL,
  ///    masks out borders/artwork, upscales 2x with white padding, and runs
  ///    language-refined OCR (with horizontal glyph repacking for vertical
  ///    Japanese tategaki columns).
  /// 2. Runs a full-page document pass to recover open-edge/unboxed text and
  ///    re-refines small horizontal paragraphs and vertical clusters with the
  ///    detected page language (preventing auto-mode CJK cross-script errors).
  /// 3. Returns exact `containers` so downstream grouping never merges across
  ///    distinct bubbles and the overlay fills the real bubble interior.
  public static func recognize(arguments: [String: Any]) async throws -> [String: Any] {
    let recognitionLevel = (arguments["recognitionLevel"] as? String) == "fast" ? "fast" : "accurate"
    if #available(iOS 26.0, macOS 26.0, *), recognitionLevel != "fast" {
      if let result = try? await recognizeCalibrated(arguments: arguments),
         let lines = result["lines"] as? [[String: Any]], !lines.isEmpty {
        return result
      }
    }
    return try run(arguments: arguments)
  }

  // MARK: - Calibrated Manga-Aware OCR Pipeline (iOS 26 / macOS 26+)

  private struct OcrLineItem {
    var text: String
    var confidence: Double
    var rect: CGRect       // upright original pixel coords (top-left origin)
    var isVertical: Bool
  }

  private struct OcrContainerItem {
    var blockIndices: [Int]
    var rect: CGRect       // upright original pixel coords (top-left origin)
    var confidence: Double
  }

  private struct BubbleCandidate {
    let rect: CGRect       // pixel coords in working grayscale image
    let mask: [Bool]       // rect.width x rect.height
    let inkRect: CGRect    // tight ink bounds in working grayscale image
    let safeRect: CGRect   // safe interior rect for rendering overlay
    let inkComponents: Int
    let medianGlyphW: Double
    let medianGlyphH: Double
    let isVertical: Bool
  }

  @available(iOS 26.0, macOS 26.0, *)
  private static func recognizeCalibrated(arguments: [String: Any]) async throws -> [String: Any] {
    let (workingImage, orientation, upright, cgImage, _) = try prepareImage(arguments)
    let rawLanguages = arguments["languages"] as? [String] ?? []
    let automatic = arguments["automaticallyDetectsLanguage"] as? Bool ?? rawLanguages.isEmpty

    // Upright CGImage for pixel-level bubble detection & cropping.
    let uprightSource = makeUprightImage(cgImage, orientation: orientation)
    let srcW = uprightSource.width
    let srcH = uprightSource.height
    let scaleX = Double(upright.width) / Double(max(1, srcW))
    let scaleY = Double(upright.height) / Double(max(1, srcH))

    let (gray, gw, gh) = makeGrayscale(uprightSource)
    let explicitLangs: [String]
    if !rawLanguages.isEmpty {
      let probe = RecognizeDocumentsRequest()
      explicitLangs = resolveDocumentLanguages(rawLanguages, supported: probe.supportedRecognitionLanguages)
        .map { $0.minimalIdentifier }
    } else {
      explicitLangs = []
    }

    // Step 1: Fast full-page document pass to discover page script/language AND
    // locate open-border/unboxed text (e.g. afterwords, 3-sided caption boxes,
    // title text, English comics).
    let initialFullLines = await runDocumentRequest(
      on: workingImage,
      orientation: orientation,
      upright: upright,
      languages: explicitLangs,
      automaticallyDetect: automatic && explicitLangs.isEmpty
    )

    // Step 2: Detect enclosed white speech bubbles / caption boxes.
    let bubbles = detectSpeechBubbles(gray: gray, w: gw, h: gh)

    // Determine effective language list for refinement passes.
    var refinedLangs: [String] = explicitLangs
    var refinedIsAuto = automatic && explicitLangs.isEmpty
    if refinedLangs.isEmpty {
      let initialText = initialFullLines.map(\.text).joined(separator: "\n")
      if let detected = detectDominantScriptBCP47(from: initialText) {
        refinedLangs = [detected]
        refinedIsAuto = false
      } else if !bubbles.isEmpty {
        // Sample the largest vertical bubble to detect Japanese manga even when
        // the full-page pass missed all vertical text (e.g. pages 5, 7, 10!).
        let sortedByArea = bubbles.sorted { ($0.inkRect.width * $0.inkRect.height) > ($1.inkRect.width * $1.inkRect.height) }
        for candidate in sortedByArea.prefix(4) {
          if let clean = renderCleanBubble(gray: gray, imgW: gw, bubble: candidate, pad: 24, scale: 1.5) {
            let sampleLines = await runDocumentRequest(
              on: clean, orientation: .up, upright: candidate.inkRect.size,
              languages: [], automaticallyDetect: true
            )
            let sampleText = sampleLines.map(\.text).joined()
            if let detected = detectDominantScriptBCP47(from: sampleText) {
              refinedLangs = [detected]
              refinedIsAuto = false
              break
            }
          }
        }
      }
    }

    let isJapanese = refinedLangs.contains { $0.lowercased().hasPrefix("ja") }
    let isLatinPage = refinedLangs.contains {
      let l = $0.lowercased()
      let prefix = l.split(separator: "-").first.map(String.init) ?? l
      return ["en", "fr", "de", "es", "it", "pt", "nl", "id", "ro", "vi",
              "pl", "fi", "da", "sv", "ca", "hr", "tr", "no", "cs", "hu"].contains(prefix)
    }
    let docFullLines: [OcrLineItem]
    if explicitLangs.isEmpty && !refinedLangs.isEmpty && !initialFullLines.isEmpty {
      // Re-run full-page pass with the detected script language so auto mode
      // cannot emit cross-script hallucinations (e.g. Simplified Chinese inside
      // Japanese kanji, or Cyrillic "ВАСКИР"/"НИН!?" inside English comics).
      let targetLang = normalizeVNLanguage(refinedLangs[0])
      let refinedFull = await runDocumentRequest(
        on: workingImage,
        orientation: orientation,
        upright: upright,
        languages: [targetLang],
        automaticallyDetect: false
      )
      docFullLines = refinedFull.isEmpty ? initialFullLines : refinedFull
    } else {
      docFullLines = initialFullLines
    }

    // RecognizeDocumentsRequest can degrade badly on white-with-black-outline
    // narration over complex artwork (dropping lines and returning low-confidence
    // gibberish). For Latin pages, cross-check with VNRecognizeTextRequest and
    // prefer whichever yields clearly higher confidence without losing text.
    let fullLines: [OcrLineItem]
    if isLatinPage {
      let targetLang = refinedLangs.isEmpty ? "en-US" : normalizeVNLanguage(refinedLangs[0])
      let vnRaw = runVNRecognize(on: workingImage, languages: [targetLang], automaticallyDetect: false)
      let vnFullLines: [OcrLineItem] = vnRaw.compactMap { (rawText, conf, box) in
        let cleaned = cleanBubbleLineText(rawText)
        guard !cleaned.isEmpty else { return nil }
        let rect = CGRect(
          x: Double(box.minX * upright.width),
          y: Double((1 - box.maxY) * upright.height),
          width: Double(box.width * upright.width),
          height: Double(box.height * upright.height)
        )
        return OcrLineItem(
          text: cleaned,
          confidence: conf,
          rect: rect,
          isVertical: rect.height > rect.width * 1.4
        )
      }
      let docAvg = averageConfidence(docFullLines)
      let vnAvg = averageConfidence(vnFullLines)
      let docChars = docFullLines.reduce(0) { $0 + $1.text.count }
      let vnChars = vnFullLines.reduce(0) { $0 + $1.text.count }
      if !vnFullLines.isEmpty &&
          (docFullLines.isEmpty ||
           (vnAvg >= docAvg + 0.12 && Double(vnChars) >= Double(docChars) * 0.70) ||
           (docAvg < 0.70 && vnAvg >= docAvg + 0.05 && vnFullLines.count >= docFullLines.count)) {
        fullLines = vnFullLines
      } else {
        fullLines = docFullLines
      }
    } else {
      fullLines = docFullLines
    }

    var finalLines: [OcrLineItem] = []
    var finalContainers: [OcrContainerItem] = []
    var coveredBubbleRects: [CGRect] = []

    // Step 3: Recognize each detected enclosed speech bubble cleanly.
    let vnLangs = refinedLangs.isEmpty ? [] : refinedLangs.map { normalizeVNLanguage($0) }
    for bubble in bubbles {
      let bubbleOrigRect = CGRect(
        x: bubble.rect.minX * scaleX,
        y: bubble.rect.minY * scaleY,
        width: bubble.rect.width * scaleX,
        height: bubble.rect.height * scaleY
      )
      let safeOrigRect = CGRect(
        x: bubble.safeRect.minX * scaleX,
        y: bubble.safeRect.minY * scaleY,
        width: bubble.safeRect.width * scaleX,
        height: bubble.safeRect.height * scaleY
      )
      let inkOrigRect = CGRect(
        x: bubble.inkRect.minX * scaleX,
        y: bubble.inkRect.minY * scaleY,
        width: bubble.inkRect.width * scaleX,
        height: bubble.inkRect.height * scaleY
      )

      guard let clean = renderCleanBubble(gray: gray, imgW: gw, bubble: bubble, pad: 32, scale: 2.0) else {
        continue
      }

      let useVerticalMode = bubble.isVertical || (isJapanese && bubble.inkRect.height > bubble.inkRect.width * 1.1)
      let docLangs = refinedLangs.isEmpty ? (isJapanese ? ["ja-JP"] : []) : refinedLangs
      let docLinesRaw = await runDocumentRequest(
        on: clean,
        orientation: .up,
        upright: CGSize(width: bubble.inkRect.width + 64, height: bubble.inkRect.height + 64),
        languages: docLangs,
        automaticallyDetect: refinedIsAuto && docLangs.isEmpty
      )
      // Map clean padded coords back to original upright coords.
      let docMapped: [OcrLineItem] = docLinesRaw.compactMap { item in
        let lx = (item.rect.minX - 32 + bubble.inkRect.minX) * scaleX
        let ly = (item.rect.minY - 32 + bubble.inkRect.minY) * scaleY
        let lw = item.rect.width * scaleX
        let lh = item.rect.height * scaleY
        let clamped = CGRect(x: lx, y: ly, width: lw, height: lh).intersection(bubbleOrigRect)
        let text = cleanBubbleLineText(item.text)
        guard !text.isEmpty, !clamped.isNull else { return nil }
        return OcrLineItem(text: text, confidence: item.confidence, rect: clamped, isVertical: useVerticalMode)
      }

      var chosenLines: [OcrLineItem] = docMapped

      let isJapaneseBubbleMatch = isJapanese && useVerticalMode
      if isJapaneseBubbleMatch {
        let repacked = recognizeRepackedColumns(
          gray: gray,
          imgW: gw,
          bubble: bubble,
          langs: vnLangs.isEmpty ? ["ja-JP"] : vnLangs,
          scaleX: scaleX,
          scaleY: scaleY
        )
        if !repacked.isEmpty {
          if repacked.count == chosenLines.count && !chosenLines.isEmpty {
            // Same column count: pick the cleaner reading per column (e.g.
            // keeps DOC's "大したことある" alongside REPACK's cleaner cols).
            let sortedDoc = chosenLines.sorted { $0.rect.midX > $1.rect.midX }
            let sortedRepack = repacked.sorted { $0.rect.midX > $1.rect.midX }
            var merged: [OcrLineItem] = []
            for i in 0..<sortedRepack.count {
              let d = sortedDoc[i]
              let r = sortedRepack[i]
              merged.append(scoreJapaneseBubble([r]) >= scoreJapaneseBubble([d]) ? r : d)
            }
            chosenLines = merged
          } else if scoreJapaneseBubble(repacked) >= scoreJapaneseBubble(chosenLines) {
            chosenLines = repacked
          }
        }
      } else {
        // Horizontal bubble: cross-check with VNRecognizeTextRequest (accurate)
        // which often scores higher on small manga/comic horizontal fonts.
        let vnLinesRaw = runVNRecognize(
          on: clean,
          languages: vnLangs.isEmpty ? (isJapanese ? ["ja-JP"] : []) : vnLangs,
          automaticallyDetect: refinedIsAuto && vnLangs.isEmpty
        )
        if !vnLinesRaw.isEmpty {
          let vnMapped: [OcrLineItem] = vnLinesRaw.compactMap { (text, conf, box) in
            let cleaned = cleanBubbleLineText(text)
            guard !cleaned.isEmpty else { return nil }
            let padW = bubble.inkRect.width + 64
            let padH = bubble.inkRect.height + 64
            let lx = (box.minX * padW - 32 + bubble.inkRect.minX) * scaleX
            let ly = ((1 - box.maxY) * padH - 32 + bubble.inkRect.minY) * scaleY
            let lw = box.width * padW * scaleX
            let lh = box.height * padH * scaleY
            let clamped = CGRect(x: lx, y: ly, width: lw, height: lh).intersection(bubbleOrigRect)
            guard !clamped.isNull else { return nil }
            return OcrLineItem(text: cleaned, confidence: conf, rect: clamped, isVertical: false)
          }
          if isJapanese {
            if scoreHorizontalJapanese(vnMapped) > scoreHorizontalJapanese(chosenLines) {
              chosenLines = vnMapped
            }
          } else if scoreGeneralBubble(vnMapped, penalizeCyrillic: isLatinPage) >
                    scoreGeneralBubble(chosenLines, penalizeCyrillic: isLatinPage) {
            chosenLines = vnMapped
          }
        }
      }

      // Filter out non-dialogue noise bubbles (eye highlights "0.0", random art strokes,
      // and giant hand-drawn Katakana SFX like "ドドドドド" / "スカード" / "パアング").
      let joined = chosenLines.map(\.text).joined()
      guard isRealDialogueText(joined, avgConfidence: averageConfidence(chosenLines)),
            !isGiantHandDrawnSFX(joined, rect: bubbleOrigRect, isJapanese: isJapanese) else {
        continue
      }

      // Recompute safe container covering BOTH ink and safe interior of bubble.
      let containerRect = safeOrigRect.union(inkOrigRect).intersection(bubbleOrigRect)
      let startIndex = finalLines.count
      finalLines.append(contentsOf: chosenLines)
      let endIndex = finalLines.count
      if endIndex > startIndex {
        finalContainers.append(OcrContainerItem(
          blockIndices: Array(startIndex..<endIndex),
          rect: containerRect,
          confidence: averageConfidence(chosenLines)
        ))
        coveredBubbleRects.append(bubbleOrigRect)
      }
    }

    // Step 4: Recover uncovered full-page text (open-edge caption boxes, title,
    // borderless side notes, afterword paragraphs, English bubbles without closed borders).
    //
    // Guard against translucent/tinted speech bubbles where white CCL only
    // captures a small bright patch behind a single word (e.g. "thrilled",
    // "little", "can still"). If a full-page line spans substantially wider
    // than a detected container, drop the partial fragment container and keep
    // the intact full-page line instead of chopping the sentence into pieces.
    var fragmentContainerIndices = Set<Int>()
    for item in fullLines {
      let itemArea = item.rect.width * item.rect.height
      guard itemArea > 0 else { continue }
      for (cIdx, container) in finalContainers.enumerated() {
        let inter = container.rect.insetBy(dx: -4, dy: -4).intersection(item.rect)
        if inter.isNull { continue }
        let interArea = inter.width * inter.height
        let containerArea = container.rect.width * container.rect.height
        if interArea >= 0.50 * containerArea &&
            item.rect.width >= container.rect.width * 1.18 &&
            itemArea >= containerArea * 1.18 {
          fragmentContainerIndices.insert(cIdx)
        }
      }
    }
    if !fragmentContainerIndices.isEmpty {
      var dropLineIndices = Set<Int>()
      for cIdx in fragmentContainerIndices {
        for bIdx in finalContainers[cIdx].blockIndices {
          dropLineIndices.insert(bIdx)
        }
      }
      var indexRemap: [Int: Int] = [:]
      var keptLines: [OcrLineItem] = []
      for (oldIdx, line) in finalLines.enumerated() where !dropLineIndices.contains(oldIdx) {
        indexRemap[oldIdx] = keptLines.count
        keptLines.append(line)
      }
      var keptContainers: [OcrContainerItem] = []
      var keptCovered: [CGRect] = []
      for (cIdx, container) in finalContainers.enumerated() where !fragmentContainerIndices.contains(cIdx) {
        let remapped = container.blockIndices.compactMap { indexRemap[$0] }
        if !remapped.isEmpty {
          keptContainers.append(OcrContainerItem(
            blockIndices: remapped,
            rect: container.rect,
            confidence: container.confidence
          ))
          if cIdx < coveredBubbleRects.count {
            keptCovered.append(coveredBubbleRects[cIdx])
          }
        }
      }
      finalLines = keptLines
      finalContainers = keptContainers
      coveredBubbleRects = keptCovered
    }

    let fullHeights = fullLines.map { Double($0.rect.height) }.sorted()
    let medianLineHeight = fullHeights.isEmpty ? 0.0 : fullHeights[fullHeights.count / 2]

    var uncovered: [OcrLineItem] = []
    for item in fullLines {
      let itemArea = item.rect.width * item.rect.height
      let insideBubble = coveredBubbleRects.contains { bubbleRect in
        let expanded = bubbleRect.insetBy(dx: -4, dy: -4)
        let inter = expanded.intersection(item.rect)
        if inter.isNull { return false }
        if expanded.contains(CGPoint(x: item.rect.midX, y: item.rect.midY)) &&
            item.rect.width <= bubbleRect.width * 1.25 {
          return true
        }
        return itemArea > 0 && inter.width * inter.height >= 0.50 * itemArea
      }
      if !insideBubble {
        let cleaned = cleanBubbleLineText(item.text)
        if !cleaned.isEmpty && !isGiantHandDrawnSFX(
          cleaned,
          rect: item.rect,
          isJapanese: isJapanese,
          imageSize: upright,
          medianLineHeight: medianLineHeight,
          isUnboxed: true
        ) {
          uncovered.append(OcrLineItem(
            text: cleaned,
            confidence: item.confidence,
            rect: item.rect,
            isVertical: item.rect.height > item.rect.width * 1.4
          ))
        }
      }
    }

    // Step 4.0: For Japanese pages, also run a lightweight 1x VN discovery pass
    // to catch 3-sided/open-border vertical caption boxes that RecognizeDocumentsRequest
    // sometimes misses completely (e.g. pages 5, 6, 10).
    if isJapanese {
      let vnDiscovery = runVNRecognize(on: workingImage, languages: ["ja-JP"], automaticallyDetect: false)
      var extraSeeds: [OcrLineItem] = []
      for (rawText, conf, box) in vnDiscovery {
        let cleaned = cleanBubbleLineText(rawText)
        guard !cleaned.isEmpty else { continue }
        let rect = CGRect(
          x: Double(box.minX * upright.width),
          y: Double((1 - box.maxY) * upright.height),
          width: Double(box.width * upright.width),
          height: Double(box.height * upright.height)
        )
        guard !isGiantHandDrawnSFX(cleaned, rect: rect, isJapanese: true) else { continue }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let alreadyCovered = coveredBubbleRects.contains { bubbleRect in
          let expanded = bubbleRect.insetBy(dx: -8, dy: -8)
          if expanded.contains(center) { return true }
          let inter = expanded.intersection(rect)
          if inter.isNull { return false }
          let minArea = min(bubbleRect.width * bubbleRect.height, rect.width * rect.height)
          return minArea > 0 && inter.width * inter.height >= 0.30 * minArea
        } || uncovered.contains { $0.rect.insetBy(dx: -16, dy: -16).intersects(rect) }
        if !alreadyCovered && rect.width <= upright.width * 0.25 && rect.height <= upright.height * 0.45 {
          extraSeeds.append(OcrLineItem(
            text: cleaned,
            confidence: conf,
            rect: rect,
            isVertical: rect.height > rect.width * 1.4
          ))
        }
      }
      if !extraSeeds.isEmpty {
        uncovered.append(contentsOf: extraSeeds)
      }
    }

    // Step 4a: Cluster uncovered vertical lines (e.g. open-border caption boxes
    // on pages 5, 6, 10) and re-recognize each padded cluster with 2x upscale
    // plus borderless vertical column repacking.
    var consumedUncovered = Set<Int>()
    if isJapanese {
      let vertClusters = clusterNearbyLines(uncovered, verticalOnly: true)
      for cluster in vertClusters {
        guard cluster.count >= 1 else { continue }
        var union = uncovered[cluster[0]].rect
        for idx in cluster.dropFirst() { union = union.union(uncovered[idx].rect) }
        // Expand crop carefully to capture split chars & adjacent column inside an open box.
        let srcRect = CGRect(
          x: max(0, union.minX / scaleX - 38),
          y: max(0, union.minY / scaleY - 52),
          width: min(Double(gw), union.width / scaleX + 76),
          height: min(Double(gh), union.height / scaleY + 104)
        ).intersection(CGRect(x: 0, y: 0, width: gw, height: gh))
        guard srcRect.width >= 10, srcRect.height >= 10 else { continue }

        let origItems = cluster.map { uncovered[$0] }
        let tightened = tightenToLocalBox(gray: gray, imgW: gw, imgH: gh, searchRect: srcRect, seedRect: CGRect(
          x: union.minX / scaleX, y: union.minY / scaleY,
          width: union.width / scaleX, height: union.height / scaleY
        ))
        let cropRect = tightened.rect

        var best: [OcrLineItem] = origItems
        var docMappedForMerge: [OcrLineItem] = []
        if let crop = renderCleanMaskBuffer(gray: gray, imgW: gw, rect: cropRect, mask: tightened.mask, pad: 32, scale: 2.0) {
          let docRaw = await runDocumentRequest(
            on: crop,
            orientation: .up,
            upright: CGSize(width: cropRect.width + 64, height: cropRect.height + 64),
            languages: ["ja-JP"],
            automaticallyDetect: false
          )
          let mapped: [OcrLineItem] = docRaw.compactMap { item in
            let lx = (item.rect.minX - 32 + cropRect.minX) * scaleX
            let ly = (item.rect.minY - 32 + cropRect.minY) * scaleY
            let text = cleanBubbleLineText(item.text)
            guard !text.isEmpty else { return nil }
            return OcrLineItem(
              text: text,
              confidence: item.confidence,
              rect: CGRect(x: lx, y: ly, width: item.rect.width * scaleX, height: item.rect.height * scaleY),
              isVertical: item.rect.height > item.rect.width * 1.15
            )
          }
          docMappedForMerge = mapped
          if !mapped.isEmpty && scoreJapaneseBubble(mapped) >= scoreJapaneseBubble(best) {
            best = mapped
          }
        }
        // Also try border-stripped vertical column repacking on the same cluster!
        let localBubble = BubbleCandidate(
          rect: cropRect,
          mask: tightened.mask,
          inkRect: cropRect,
          safeRect: cropRect,
          inkComponents: 4,
          medianGlyphW: 13,
          medianGlyphH: 14,
          isVertical: true
        )
        let repacked = recognizeRepackedColumns(
          gray: gray, imgW: gw, bubble: localBubble,
          langs: ["ja-JP"], scaleX: scaleX, scaleY: scaleY
        )
        if !repacked.isEmpty {
          if repacked.count == docMappedForMerge.count && !docMappedForMerge.isEmpty {
            let sd = docMappedForMerge.sorted { $0.rect.midX > $1.rect.midX }
            let sr = repacked.sorted { $0.rect.midX > $1.rect.midX }
            var merged: [OcrLineItem] = []
            for i in 0..<sr.count {
              merged.append(scoreJapaneseBubble([sr[i]]) >= scoreJapaneseBubble([sd[i]]) ? sr[i] : sd[i])
            }
            if scoreJapaneseBubble(merged) > scoreJapaneseBubble(best) { best = merged }
          } else if scoreJapaneseBubble(repacked) > scoreJapaneseBubble(best) {
            best = repacked
          }
        }

        let joined = best.map(\.text).joined()
        let avgConf = averageConfidence(best)
        // Reject low-confidence art noise discovered by the loose VN probe.
        if !isRealDialogueText(joined, avgConfidence: avgConf) ||
            (joined.count <= 3 && !joined.unicodeScalars.contains(where: isKanaScalar) && avgConf < 0.70) {
          cluster.forEach { consumedUncovered.insert($0) }
          continue
        }
        let startIdx = finalLines.count
        finalLines.append(contentsOf: best)
        let endIdx = finalLines.count
        var containerUnion = best[0].rect
        for item in best.dropFirst() { containerUnion = containerUnion.union(item.rect) }
        finalContainers.append(OcrContainerItem(
          blockIndices: Array(startIdx..<endIdx),
          rect: containerUnion,
          confidence: avgConf
        ))
        cluster.forEach { consumedUncovered.insert($0) }
      }

      // Step 4b: Re-recognize dense small horizontal Japanese paragraphs (e.g.
      // page 12 afterword!) line-by-line at 2x upscale with explicit ja-JP so
      // every single line keeps crisp kanji with zero dropped lines.
      let remainingHorizIndices = uncovered.indices.filter { !consumedUncovered.contains($0) && !uncovered[$0].isVertical }
      let horizItems = remainingHorizIndices.map { uncovered[$0] }
      let horizClusters = clusterNearbyLines(horizItems, verticalOnly: false)
      for localCluster in horizClusters where localCluster.count >= 3 {
        let origIndices = localCluster.map { remainingHorizIndices[$0] }
        let sortedIndices = origIndices.sorted { uncovered[$0].rect.minY < uncovered[$1].rect.minY }
        var avgH = 0.0
        for idx in sortedIndices { avgH += uncovered[idx].rect.height }
        avgH /= Double(sortedIndices.count)
        guard avgH <= 38 else { continue }

        var refinedParagraph: [OcrLineItem] = []
        for idx in sortedIndices {
          let item = uncovered[idx]
          let lineSrc = CGRect(
            x: max(0, item.rect.minX / scaleX - 10),
            y: max(0, item.rect.minY / scaleY - 6),
            width: min(Double(gw), item.rect.width / scaleX + 20),
            height: min(Double(gh), item.rect.height / scaleY + 12)
          ).intersection(CGRect(x: 0, y: 0, width: gw, height: gh))
          var bestItem = item
          if lineSrc.width >= 10, lineSrc.height >= 8,
             let crop = renderPaddedCrop(gray: gray, imgW: gw, rect: lineSrc, pad: 24, scale: 2.5) {
            let vn = runVNRecognize(on: crop, languages: ["ja-JP"], automaticallyDetect: false)
            if !vn.isEmpty {
              let vnText = cleanBubbleLineText(vn.map(\.0).joined(separator: " "))
              let vnConf = vn.map(\.1).reduce(0, +) / Double(vn.count)
              let vnItem = OcrLineItem(text: vnText, confidence: vnConf, rect: item.rect, isVertical: false)
              if isRealDialogueText(vnText, avgConfidence: vnConf) &&
                  scoreHorizontalJapanese([vnItem]) >= scoreHorizontalJapanese([bestItem]) {
                bestItem = vnItem
              }
            }
            let docRaw = await runDocumentRequest(
              on: crop,
              orientation: .up,
              upright: CGSize(width: lineSrc.width + 48, height: lineSrc.height + 48),
              languages: ["ja-JP"],
              automaticallyDetect: false
            )
            if !docRaw.isEmpty {
              let docText = cleanBubbleLineText(docRaw.map(\.text).joined())
              let docConf = averageConfidence(docRaw)
              let docItem = OcrLineItem(text: docText, confidence: docConf, rect: item.rect, isVertical: false)
              if isRealDialogueText(docText, avgConfidence: docConf) &&
                  scoreHorizontalJapanese([docItem]) > scoreHorizontalJapanese([bestItem]) {
                bestItem = docItem
              }
            }
          }
          refinedParagraph.append(bestItem)
        }
        let startIdx = finalLines.count
        finalLines.append(contentsOf: refinedParagraph)
        let endIdx = finalLines.count
        var containerUnion = refinedParagraph[0].rect
        for item in refinedParagraph.dropFirst() { containerUnion = containerUnion.union(item.rect) }
        finalContainers.append(OcrContainerItem(
          blockIndices: Array(startIdx..<endIdx),
          rect: containerUnion,
          confidence: averageConfidence(refinedParagraph)
        ))
        sortedIndices.forEach { consumedUncovered.insert($0) }
      }
    }

    // Step 4c: Cross-check remaining single/small horizontal uncovered lines with VN (ja-JP).
    for idx in uncovered.indices where !consumedUncovered.contains(idx) {
      let item = uncovered[idx]
      guard isRealDialogueText(item.text, avgConfidence: item.confidence) else { continue }
      // On Japanese pages, reject short unboxed non-kana SFX/art misreads (e.g. "不太").
      if isJapanese && item.text.count <= 3 &&
          !item.text.unicodeScalars.contains(where: isKanaScalar) &&
          item.confidence < 0.72 {
        continue
      }
      var chosen = item
      if isJapanese && !item.isVertical && item.rect.height <= 90 {
        let srcRect = CGRect(
          x: max(0, item.rect.minX / scaleX - 10),
          y: max(0, item.rect.minY / scaleY - 8),
          width: min(Double(gw), item.rect.width / scaleX + 20),
          height: min(Double(gh), item.rect.height / scaleY + 16)
        ).intersection(CGRect(x: 0, y: 0, width: gw, height: gh))
        if srcRect.width >= 8, srcRect.height >= 8,
           let crop = renderPaddedCrop(gray: gray, imgW: gw, rect: srcRect, pad: 20, scale: 2.0) {
          let vn = runVNRecognize(on: crop, languages: ["ja-JP"], automaticallyDetect: false)
          if let first = vn.first, vn.count == 1 {
            let candidateText = cleanBubbleLineText(first.0)
            if isRealDialogueText(candidateText, avgConfidence: first.1) &&
                scoreHorizontalJapanese([OcrLineItem(text: candidateText, confidence: first.1, rect: item.rect, isVertical: false)]) >
                scoreHorizontalJapanese([chosen]) {
              chosen.text = candidateText
              chosen.confidence = max(chosen.confidence, first.1)
            }
          }
        }
      } else if isLatinPage && item.text.unicodeScalars.contains(where: { (0x0400...0x04ff).contains($0.value) }) {
        let srcRect = CGRect(
          x: max(0, item.rect.minX / scaleX - 10),
          y: max(0, item.rect.minY / scaleY - 8),
          width: min(Double(gw), item.rect.width / scaleX + 20),
          height: min(Double(gh), item.rect.height / scaleY + 16)
        ).intersection(CGRect(x: 0, y: 0, width: gw, height: gh))
        if srcRect.width >= 8, srcRect.height >= 8,
           let crop = renderPaddedCrop(gray: gray, imgW: gw, rect: srcRect, pad: 20, scale: 2.0) {
          let vnLang = refinedLangs.isEmpty ? "en-US" : normalizeVNLanguage(refinedLangs[0])
          let vn = runVNRecognize(on: crop, languages: [vnLang], automaticallyDetect: false)
          if let first = vn.first, vn.count == 1 {
            let candidateText = cleanBubbleLineText(first.0)
            if isRealDialogueText(candidateText, avgConfidence: first.1) &&
                scoreGeneralBubble([OcrLineItem(text: candidateText, confidence: first.1, rect: item.rect, isVertical: false)], penalizeCyrillic: true) >
                scoreGeneralBubble([chosen], penalizeCyrillic: true) {
              chosen.text = candidateText
              chosen.confidence = max(chosen.confidence, first.1)
            }
          }
        }
      }
      finalLines.append(chosen)
    }

    // Normalize Cyrillic homoglyphs leaked by Vision on stylized ALL-CAPS Latin
    // comic fonts (e.g. "ВАСКИР" -> "BACKUP", "НИН!?" -> "HUH!?", "АННН!!" -> "AHHH!!").
    if isLatinPage {
      let isVietnamese = refinedLangs.contains {
        let l = $0.lowercased()
        return l == "vi" || l.hasPrefix("vi-")
      }
      for i in finalLines.indices {
        finalLines[i].text = normalizeLatinHomoglyphs(finalLines[i].text)
        if !isVietnamese {
          // Black-outlined English double quotes (") are frequently misread by
          // Vision as Vietnamese `ạ` (U+1EA1) / `Ạ` (U+1EA0).
          finalLines[i].text = finalLines[i].text
            .replacingOccurrences(of: "ạ", with: "\"")
            .replacingOccurrences(of: "Ạ", with: "\"")
        }
      }
    }

    // Build output JSON dictionaries keeping container blockIndices strictly aligned.
    var rawLineDicts: [[String: Any]] = finalLines.map { item in
      [
        "text": item.text,
        "confidence": item.confidence,
        "left": Double(item.rect.minX),
        "top": Double(item.rect.minY),
        "width": Double(item.rect.width),
        "height": Double(item.rect.height),
      ]
    }
    var containerDicts: [[String: Any]] = finalContainers.map { c in
      [
        "blockIndices": c.blockIndices,
        "left": Double(c.rect.minX),
        "top": Double(c.rect.minY),
        "width": Double(c.rect.width),
        "height": Double(c.rect.height),
        "confidence": c.confidence,
      ]
    }

    // Also collapse overlapping containers produced when two nearby vertical
    // clusters expand into the same caption box (e.g. page 6 left box).
    if rawLineDicts.count > 1 {
      let (dedupLines, dedupContainers) = deduplicatePreservingContainers(rawLineDicts, containers: containerDicts)
      rawLineDicts = dedupLines
      containerDicts = dedupContainers
    }

    return [
      "width": Double(upright.width),
      "height": Double(upright.height),
      "orientation": orientation.rawValue,
      "lines": rawLineDicts,
      "containers": containerDicts,
    ]
  }

  // MARK: - Grayscale & Speech Bubble Detection

  private static func makeGrayscale(_ image: CGImage) -> ([UInt8], Int, Int) {
    let w = image.width
    let h = image.height
    var buf = [UInt8](repeating: 255, count: w * h)
    let cs = CGColorSpaceCreateDeviceGray()
    buf.withUnsafeMutableBytes { ptr in
      if let ctx = CGContext(data: ptr.baseAddress, width: w, height: h,
                             bitsPerComponent: 8, bytesPerRow: w,
                             space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      }
    }
    return (buf, w, h)
  }

  /// Fast 4-connected component detector for enclosed white speech bubbles and
  /// caption boxes. Uses interior dark-hole component statistics to reject
  /// empty panels and decorative line-art regions.
  private static func detectSpeechBubbles(gray: [UInt8], w: Int, h: Int) -> [BubbleCandidate] {
    guard w >= 64, h >= 64 else { return [] }
    let whiteThreshold: UInt8 = 225
    var labels = [Int32](repeating: -1, count: w * h)
    var compPixels: [Int] = []
    var compBounds: [(Int, Int, Int, Int)] = []
    var compTouchesEdge: [Bool] = []
    var queue: [Int] = []
    queue.reserveCapacity(4096)

    var nextLabel: Int32 = 0
    for y in 0..<h {
      let rowOff = y * w
      for x in 0..<w {
        let idx = rowOff + x
        if labels[idx] != -1 || gray[idx] < whiteThreshold { continue }
        let label = nextLabel
        nextLabel += 1
        var minX = x, maxX = x, minY = y, maxY = y
        var count = 0
        var touches = false
        queue.removeAll(keepingCapacity: true)
        queue.append(idx)
        labels[idx] = label
        var head = 0
        while head < queue.count {
          let cur = queue[head]; head += 1
          let cx = cur % w, cy = cur / w
          count += 1
          if cx < minX { minX = cx }
          if cx > maxX { maxX = cx }
          if cy < minY { minY = cy }
          if cy > maxY { maxY = cy }
          if cx == 0 || cy == 0 || cx == w - 1 || cy == h - 1 { touches = true }
          if cx > 0 {
            let n = cur - 1
            if labels[n] == -1 && gray[n] >= whiteThreshold { labels[n] = label; queue.append(n) }
          }
          if cx < w - 1 {
            let n = cur + 1
            if labels[n] == -1 && gray[n] >= whiteThreshold { labels[n] = label; queue.append(n) }
          }
          if cy > 0 {
            let n = cur - w
            if labels[n] == -1 && gray[n] >= whiteThreshold { labels[n] = label; queue.append(n) }
          }
          if cy < h - 1 {
            let n = cur + w
            if labels[n] == -1 && gray[n] >= whiteThreshold { labels[n] = label; queue.append(n) }
          }
        }
        compPixels.append(count)
        compBounds.append((minX, minY, maxX, maxY))
        compTouchesEdge.append(touches)
      }
    }

    let pageArea = Double(w * h)
    var bubbles: [BubbleCandidate] = []

    for lid in 0..<Int(nextLabel) {
      if compTouchesEdge[lid] { continue }
      let px = compPixels[lid]
      let (minX, minY, maxX, maxY) = compBounds[lid]
      let bw = maxX - minX + 1
      let bh = maxY - minY + 1
      if bw < 36 || bh < 24 { continue }
      if Double(bw * bh) > pageArea * 0.25 { continue }
      if px < 700 { continue }
      let fill = Double(px) / Double(bw * bh)
      if fill < 0.35 { continue }

      var local = [UInt8](repeating: 0, count: bw * bh)
      let label = Int32(lid)
      for y in minY...maxY {
        let rowOff = y * w
        let lOff = (y - minY) * bw
        for x in minX...maxX {
          if labels[rowOff + x] == label { local[lOff + (x - minX)] = 1 }
        }
      }

      // Mark exterior non-bubble pixels from bbox boundary.
      var outside = [Bool](repeating: false, count: bw * bh)
      var oq: [Int] = []
      func pushOut(_ lx: Int, _ ly: Int) {
        let i = ly * bw + lx
        if local[i] == 0 && !outside[i] { outside[i] = true; oq.append(i) }
      }
      for lx in 0..<bw { pushOut(lx, 0); pushOut(lx, bh - 1) }
      for ly in 0..<bh { pushOut(0, ly); pushOut(bw - 1, ly) }
      var oh = 0
      while oh < oq.count {
        let cur = oq[oh]; oh += 1
        let lx = cur % bw, ly = cur / bw
        if lx > 0 { pushOut(lx - 1, ly) }
        if lx < bw - 1 { pushOut(lx + 1, ly) }
        if ly > 0 { pushOut(lx, ly - 1) }
        if ly < bh - 1 { pushOut(lx, ly + 1) }
      }

      var mask = [Bool](repeating: false, count: bw * bh)
      var holeSeen = [Bool](repeating: false, count: bw * bh)
      var glyphSizes: [(Int, Int)] = []
      var totalHolePixels = 0
      var iMinX = bw, iMaxX = 0, iMinY = bh, iMaxY = 0
      var interiorArea = 0

      for i in 0..<(bw * bh) {
        if local[i] == 1 {
          mask[i] = true
          interiorArea += 1
        } else if !outside[i] {
          mask[i] = true
          interiorArea += 1
          let lx = i % bw, ly = i / bw
          let g = gray[(minY + ly) * w + (minX + lx)]
          if g < 200 {
            if lx < iMinX { iMinX = lx }; if lx > iMaxX { iMaxX = lx }
            if ly < iMinY { iMinY = ly }; if ly > iMaxY { iMaxY = ly }
            if !holeSeen[i] {
              var hMinX = lx, hMaxX = lx, hMinY = ly, hMaxY = ly, hCnt = 0
              var hq = [i]; holeSeen[i] = true
              var hh = 0
              while hh < hq.count {
                let hc = hq[hh]; hh += 1
                let hx = hc % bw, hy = hc / bw
                hCnt += 1
                if hx < hMinX { hMinX = hx }; if hx > hMaxX { hMaxX = hx }
                if hy < hMinY { hMinY = hy }; if hy > hMaxY { hMaxY = hy }
                if hx > 0 {
                  let n = hc - 1
                  if !holeSeen[n] && local[n] == 0 && !outside[n] && gray[(minY + hy) * w + (minX + hx - 1)] < 200 {
                    holeSeen[n] = true; hq.append(n)
                  }
                }
                if hx < bw - 1 {
                  let n = hc + 1
                  if !holeSeen[n] && local[n] == 0 && !outside[n] && gray[(minY + hy) * w + (minX + hx + 1)] < 200 {
                    holeSeen[n] = true; hq.append(n)
                  }
                }
                if hy > 0 {
                  let n = hc - bw
                  if !holeSeen[n] && local[n] == 0 && !outside[n] && gray[(minY + hy - 1) * w + (minX + hx)] < 200 {
                    holeSeen[n] = true; hq.append(n)
                  }
                }
                if hy < bh - 1 {
                  let n = hc + bw
                  if !holeSeen[n] && local[n] == 0 && !outside[n] && gray[(minY + hy + 1) * w + (minX + hx)] < 200 {
                    holeSeen[n] = true; hq.append(n)
                  }
                }
              }
              totalHolePixels += hCnt
              let gw = hMaxX - hMinX + 1, gh = hMaxY - hMinY + 1
              if hCnt >= 4 && gw >= 2 && gh >= 2 && gw <= bw * 3 / 4 && gh <= bh * 3 / 4 {
                glyphSizes.append((gw, gh))
              }
            }
          }
        }
      }

      guard glyphSizes.count >= 3, iMaxX >= iMinX, iMaxY >= iMinY else { continue }
      let inkRatio = Double(totalHolePixels) / Double(max(1, interiorArea))
      guard inkRatio >= 0.015 && inkRatio <= 0.35 else { continue }

      let widths = glyphSizes.map { Double($0.0) }.sorted()
      let heights = glyphSizes.map { Double($0.1) }.sorted()
      let medW = widths[widths.count / 2]
      let medH = heights[heights.count / 2]
      if medW > 65 || medH > 65 { continue }
      let smallCount = glyphSizes.filter { min($0.0, $0.1) <= 36 && max($0.0, $0.1) <= 48 }.count
      guard Double(smallCount) / Double(glyphSizes.count) >= 0.55 else { continue }

      let inkRect = CGRect(x: minX + iMinX, y: minY + iMinY, width: iMaxX - iMinX + 1, height: iMaxY - iMinY + 1)
      let safeRect = computeSafeInteriorRect(mask: mask, bw: bw, bh: bh, originX: minX, originY: minY, inkRect: inkRect)
      let isVert = Double(bh) > Double(bw) * 1.15

      bubbles.append(BubbleCandidate(
        rect: CGRect(x: minX, y: minY, width: bw, height: bh),
        mask: mask,
        inkRect: inkRect,
        safeRect: safeRect,
        inkComponents: glyphSizes.count,
        medianGlyphW: medW,
        medianGlyphH: medH,
        isVertical: isVert
      ))
    }
    return bubbles
  }

  /// Computes a comfortable interior rect inside the white bubble mask (never
  /// smaller than `inkRect`, expanded gently along rows/columns with high mask fill).
  private static func computeSafeInteriorRect(mask: [Bool], bw: Int, bh: Int,
                                              originX: Int, originY: Int,
                                              inkRect: CGRect) -> CGRect {
    let iMinX = max(0, Int(inkRect.minX) - originX)
    let iMaxX = min(bw - 1, Int(inkRect.maxX) - originX - 1)
    let iMinY = max(0, Int(inkRect.minY) - originY)
    let iMaxY = min(bh - 1, Int(inkRect.maxY) - originY - 1)
    var sLeft = iMinX, sRight = iMaxX, sTop = iMinY, sBottom = iMaxY

    func colFill(_ lx: Int, _ y0: Int, _ y1: Int) -> Double {
      var hits = 0
      let total = max(1, y1 - y0 + 1)
      for ly in y0...y1 where mask[ly * bw + lx] { hits += 1 }
      return Double(hits) / Double(total)
    }
    func rowFill(_ ly: Int, _ x0: Int, _ x1: Int) -> Double {
      var hits = 0
      let total = max(1, x1 - x0 + 1)
      for lx in x0...x1 where mask[ly * bw + lx] { hits += 1 }
      return Double(hits) / Double(total)
    }

    let maxPadX = max(6, Int(Double(bw) * 0.14))
    let maxPadY = max(6, Int(Double(bh) * 0.10))
    while sLeft > max(0, iMinX - maxPadX) && colFill(sLeft - 1, iMinY, iMaxY) >= 0.85 { sLeft -= 1 }
    while sRight < min(bw - 1, iMaxX + maxPadX) && colFill(sRight + 1, iMinY, iMaxY) >= 0.85 { sRight += 1 }
    while sTop > max(0, iMinY - maxPadY) && rowFill(sTop - 1, iMinX, iMaxX) >= 0.85 { sTop -= 1 }
    while sBottom < min(bh - 1, iMaxY + maxPadY) && rowFill(sBottom + 1, iMinX, iMaxX) >= 0.85 { sBottom += 1 }

    return CGRect(x: originX + sLeft, y: originY + sTop,
                  width: sRight - sLeft + 1, height: sBottom - sTop + 1)
  }

  private static func renderCleanBubble(gray: [UInt8], imgW: Int, bubble: BubbleCandidate,
                                        pad: Int = 32, scale: CGFloat = 2.0) -> CGImage? {
    let bx = Int(bubble.rect.minX), by = Int(bubble.rect.minY)
    let bw = Int(bubble.rect.width)
    let ix = Int(bubble.inkRect.minX) - bx, iy = Int(bubble.inkRect.minY) - by
    let iw = Int(bubble.inkRect.width), ih = Int(bubble.inkRect.height)
    guard iw >= 2, ih >= 2 else { return nil }

    var clean = [UInt8](repeating: 255, count: iw * ih)
    for ly in 0..<ih {
      for lx in 0..<iw {
        let mIdx = (iy + ly) * bw + (ix + lx)
        if mIdx >= 0 && mIdx < bubble.mask.count && bubble.mask[mIdx] {
          clean[ly * iw + lx] = gray[(by + iy + ly) * imgW + (bx + ix + lx)]
        }
      }
    }
    return upscalePaddedGrayscale(clean, w: iw, h: ih, pad: pad, scale: scale)
  }

  private static func renderPaddedCrop(gray: [UInt8], imgW: Int, rect: CGRect,
                                       pad: Int = 32, scale: CGFloat = 2.0) -> CGImage? {
    let x0 = Int(rect.minX), y0 = Int(rect.minY)
    let cw = Int(rect.width), ch = Int(rect.height)
    guard cw >= 2, ch >= 2 else { return nil }
    var buf = [UInt8](repeating: 255, count: cw * ch)
    for ly in 0..<ch {
      let srcOff = (y0 + ly) * imgW + x0
      let dstOff = ly * cw
      buf.replaceSubrange(dstOff..<(dstOff + cw), with: gray[srcOff..<(srcOff + cw)])
    }
    return upscalePaddedGrayscale(buf, w: cw, h: ch, pad: pad, scale: scale)
  }

  private static func renderCleanMaskBuffer(gray: [UInt8], imgW: Int, rect: CGRect,
                                            mask: [Bool], pad: Int = 32, scale: CGFloat = 2.0) -> CGImage? {
    let x0 = Int(rect.minX), y0 = Int(rect.minY)
    let cw = Int(rect.width), ch = Int(rect.height)
    guard cw >= 2, ch >= 2, mask.count == cw * ch else { return nil }
    var buf = [UInt8](repeating: 255, count: cw * ch)
    for ly in 0..<ch {
      for lx in 0..<cw {
        let mIdx = ly * cw + lx
        if mask[mIdx] {
          buf[mIdx] = gray[(y0 + ly) * imgW + (x0 + lx)]
        }
      }
    }
    return upscalePaddedGrayscale(buf, w: cw, h: ch, pad: pad, scale: scale)
  }

  /// Strips long straight box-border rules from an open-border caption crop
  /// (e.g. 3-sided vertical narration boxes on page 6) so column projection
  /// splits ONLY the actual text glyphs.
  private static func tightenToLocalBox(gray: [UInt8], imgW: Int, imgH: Int,
                                        searchRect: CGRect, seedRect: CGRect) -> (rect: CGRect, mask: [Bool]) {
    let x0 = max(0, Int(searchRect.minX))
    let y0 = max(0, Int(searchRect.minY))
    let x1 = min(imgW, Int(searchRect.maxX))
    let y1 = min(imgH, Int(searchRect.maxY))
    let cw = max(1, x1 - x0)
    let ch = max(1, y1 - y0)
    var mask = [Bool](repeating: true, count: cw * ch)

    // Remove straight vertical border lines (> 45% of crop height) and their
    // 1px anti-aliased neighbors, plus horizontal border rules.
    let vThresh = max(24, Int(Double(ch) * 0.45))
    let hThresh = max(24, Int(Double(cw) * 0.45))
    for lx in 0..<cw {
      var dark = 0
      for ly in 0..<ch { if gray[(y0 + ly) * imgW + (x0 + lx)] < 170 { dark += 1 } }
      if dark >= vThresh {
        for dx in -1...1 where (lx + dx) >= 0 && (lx + dx) < cw {
          for ly in 0..<ch { mask[ly * cw + (lx + dx)] = false }
        }
      }
    }
    for ly in 0..<ch {
      var dark = 0
      for lx in 0..<cw { if gray[(y0 + ly) * imgW + (x0 + lx)] < 170 { dark += 1 } }
      if dark >= hThresh {
        for dy in -1...1 where (ly + dy) >= 0 && (ly + dy) < ch {
          for lx in 0..<cw { mask[(ly + dy) * cw + lx] = false }
        }
      }
    }
    return (CGRect(x: x0, y: y0, width: cw, height: ch), mask)
  }

  private static func upscalePaddedGrayscale(_ buf: [UInt8], w: Int, h: Int,
                                             pad: Int, scale: CGFloat) -> CGImage? {
    let cs = CGColorSpaceCreateDeviceGray()
    guard let prov = CGDataProvider(data: Data(buf) as CFData),
          let rawCG = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                              space: cs, bitmapInfo: CGBitmapInfo(rawValue: 0),
                              provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return nil }
    let outW = max(1, Int((CGFloat(w) + CGFloat(pad * 2)) * scale))
    let outH = max(1, Int((CGFloat(h) + CGFloat(pad * 2)) * scale))
    guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                              space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
    ctx.setFillColor(gray: 1.0, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
    ctx.interpolationQuality = .high
    ctx.draw(rawCG, in: CGRect(x: CGFloat(pad) * scale, y: CGFloat(pad) * scale,
                               width: CGFloat(w) * scale, height: CGFloat(h) * scale))
    return ctx.makeImage()
  }

  // MARK: - Vertical Column Horizontal Glyph Repacking

  /// Splits a masked vertical Japanese bubble into right-to-left columns via
  /// vertical ink projection, repacks each column's glyphs left-to-right on a
  /// clean white strip, and runs `VNRecognizeTextRequest` — eliminating
  /// cross-column bleeding and single-character splitting on manga tategaki.
  private static func recognizeRepackedColumns(gray: [UInt8], imgW: Int,
                                               bubble: BubbleCandidate,
                                               langs: [String],
                                               scaleX: Double, scaleY: Double) -> [OcrLineItem] {
    let bx = Int(bubble.rect.minX), by = Int(bubble.rect.minY)
    let bw = Int(bubble.rect.width), bh = Int(bubble.rect.height)
    var colInk = [Int](repeating: 0, count: bw)
    for lx in 0..<bw {
      var cnt = 0
      for ly in 0..<bh {
        if bubble.mask[ly * bw + lx] && gray[(by + ly) * imgW + (bx + lx)] < 170 { cnt += 1 }
      }
      colInk[lx] = cnt
    }

    var rawCols: [(Int, Int)] = []
    var inCol = false, start = 0
    for lx in 0..<bw {
      // Treat 0..1 stray border/speck pixels as column separators too so
      // tightly packed bubbles (e.g. page 9) never bridge two columns.
      if colInk[lx] >= 2 && !inCol {
        inCol = true; start = lx
      } else if colInk[lx] < 2 && inCol {
        inCol = false; rawCols.append((start, lx))
      }
    }
    if inCol { rawCols.append((start, bw)) }

    // Recursively split any abnormally wide column at its deepest ink valley.
    let estCharW = max(12.0, min(32.0, bubble.medianGlyphH * 1.12))
    var splitCols: [(Int, Int)] = []
    var pending = rawCols
    while !pending.isEmpty {
      let r = pending.removeFirst()
      let rw = r.1 - r.0
      if Double(rw) > estCharW * 1.45 && rw >= 24 {
        let searchStart = r.0 + max(6, Int(estCharW * 0.55))
        let searchEnd = r.1 - max(6, Int(estCharW * 0.55))
        if searchEnd > searchStart {
          var bestX = searchStart
          var bestVal = colInk[searchStart]
          for lx in searchStart...searchEnd {
            if colInk[lx] < bestVal {
              bestVal = colInk[lx]
              bestX = lx
            }
          }
          let peak = colInk[r.0..<r.1].max() ?? 1
          if bestVal <= max(4, Int(Double(peak) * 0.18)) {
            pending.insert((bestX + 1, r.1), at: 0)
            pending.insert((r.0, bestX), at: 0)
            continue
          }
        }
      }
      splitCols.append(r)
    }

    // Merge thin kanji radicals belonging to the same character without
    // accidentally fusing two adjacent narrow columns.
    var cols: [(Int, Int)] = []
    for r in splitCols {
      let rw = r.1 - r.0
      if let last = cols.last {
        let lw = last.1 - last.0
        let gap = r.0 - last.1
        let combinedW = r.1 - last.0
        if gap <= 2 && Double(combinedW) <= estCharW * 1.12 &&
            Double(rw) < estCharW * 0.52 && Double(lw) < estCharW * 0.52 {
          cols[cols.count - 1] = (last.0, r.1)
          continue
        }
        if gap <= 1 && Double(combinedW) <= estCharW * 1.05 && min(rw, lw) <= 4 {
          cols[cols.count - 1] = (last.0, r.1)
          continue
        }
      }
      cols.append(r)
    }

    cols = cols.filter { r in
      var total = 0
      for lx in r.0..<r.1 { total += colInk[lx] }
      return (r.1 - r.0) >= 4 && total >= 12
    }
    cols.reverse() // RTL manga column reading order.

    let cs = CGColorSpaceCreateDeviceGray()
    var items: [OcrLineItem] = []

    for (cx0, cx1) in cols {
      let cw = cx1 - cx0
      var rowInk = [Int](repeating: 0, count: bh)
      var yFirst = bh, yLast = 0
      for ly in 0..<bh {
        var cnt = 0
        for lx in cx0..<cx1 {
          if bubble.mask[ly * bw + lx] && gray[(by + ly) * imgW + (bx + lx)] < 170 { cnt += 1 }
        }
        rowInk[ly] = cnt
        if cnt > 0 { if ly < yFirst { yFirst = ly }; if ly > yLast { yLast = ly } }
      }
      guard yLast >= yFirst else { continue }

      var runs: [(Int, Int)] = []
      var inR = false, rs = 0
      for ly in 0..<bh {
        if rowInk[ly] > 0 && !inR {
          inR = true; rs = ly
        } else if rowInk[ly] == 0 && inR {
          inR = false
          if ly - rs >= 2 { runs.append((rs, ly)) }
        }
      }
      if inR && bh - rs >= 2 { runs.append((rs, bh)) }

      var merged: [(Int, Int)] = []
      for r in runs {
        if let last = merged.last {
          let gap = r.0 - last.1
          let combinedH = r.1 - last.0
          if gap <= max(2, Int(Double(cw) * 0.28)) && Double(combinedH) <= Double(cw) * 1.18 {
            merged[merged.count - 1] = (last.0, r.1)
            continue
          }
        }
        merged.append(r)
      }
      // Drop tiny isolated border-notch/asterisk specks at the top or bottom
      // edges of a column (prevents fake leading "2" or trailing "・").
      while merged.count >= 3, let first = merged.first, (first.1 - first.0) < max(6, Int(Double(cw) * 0.42)) {
        merged.removeFirst()
      }
      while merged.count >= 3, let last = merged.last {
        var darkPx = 0
        for ly in last.0..<last.1 { darkPx += rowInk[ly] }
        if (last.1 - last.0) <= 4 && darkPx <= 10 {
          merged.removeLast()
        } else {
          break
        }
      }
      guard !merged.isEmpty else { continue }

      let scale: CGFloat = 3.0
      let glyphGap = Int(CGFloat(max(3, cw / 5)) * scale)
      let cellW = Int(CGFloat(cw + 2) * scale)
      let cellH = Int(CGFloat(cw + 10) * scale)
      let pad = 28
      let outW = max(64, merged.count * (cellW + glyphGap) + pad * 2)
      let outH = max(64, cellH + pad * 2)
      guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { continue }
      ctx.setFillColor(gray: 1.0, alpha: 1.0)
      ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
      ctx.interpolationQuality = .high

      for (gi, r) in merged.enumerated() {
        let gh = r.1 - r.0
        var gbuf = [UInt8](repeating: 255, count: cw * gh)
        for ly in r.0..<r.1 {
          for lx in cx0..<cx1 {
            if bubble.mask[ly * bw + lx] {
              gbuf[(ly - r.0) * cw + (lx - cx0)] = gray[(by + ly) * imgW + (bx + lx)]
            }
          }
        }
        guard let prov = CGDataProvider(data: Data(gbuf) as CFData),
              let gCG = CGImage(width: cw, height: gh, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: cw,
                                space: cs, bitmapInfo: CGBitmapInfo(rawValue: 0),
                                provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { continue }
        let dx = pad + gi * (cellW + glyphGap)
        let scaledH = Int(CGFloat(gh) * scale)
        let dy = (outH - scaledH) / 2
        ctx.draw(gCG, in: CGRect(x: dx, y: dy, width: Int(CGFloat(cw) * scale), height: scaledH))
      }

      guard let strip = ctx.makeImage() else { continue }
      let vn = runVNRecognize(on: strip, languages: langs, automaticallyDetect: false)
      let text = cleanBubbleLineText(vn.map(\.0).joined())
      let avgConf = vn.isEmpty ? 0 : vn.map(\.1).reduce(0, +) / Double(vn.count)
      guard !text.isEmpty else { continue }

      let colRect = CGRect(
        x: Double(bx + cx0) * scaleX,
        y: Double(by + yFirst) * scaleY,
        width: Double(cw) * scaleX,
        height: Double(yLast - yFirst + 1) * scaleY
      )
      items.append(OcrLineItem(text: text, confidence: avgConf, rect: colRect, isVertical: true))
    }
    return items
  }

  // MARK: - Vision Wrappers

  @available(iOS 26.0, macOS 26.0, *)
  private static func runDocumentRequest(on image: CGImage,
                                         orientation: CGImagePropertyOrientation,
                                         upright: CGSize,
                                         languages: [String],
                                         automaticallyDetect: Bool) async -> [OcrLineItem] {
    var request = RecognizeDocumentsRequest()
    if !languages.isEmpty {
      let filtered = resolveDocumentLanguages(languages, supported: request.supportedRecognitionLanguages)
      if !filtered.isEmpty { request.textRecognitionOptions.recognitionLanguages = filtered }
    }
    request.textRecognitionOptions.automaticallyDetectLanguage = automaticallyDetect
    request.textRecognitionOptions.useLanguageCorrection = true
    request.barcodeDetectionOptions.enabled = false
    guard let observations = try? await request.perform(on: image, orientation: orientation) else {
      return []
    }
    let recognizedLines = observations.flatMap { $0.document.text.lines }
    return recognizedLines.compactMap { line -> OcrLineItem? in
      let text = line.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      let box = line.boundingBox.cgRect
      let rect = CGRect(
        x: Double(box.minX * upright.width),
        y: Double((1 - box.maxY) * upright.height),
        width: Double(box.width * upright.width),
        height: Double(box.height * upright.height)
      )
      return OcrLineItem(
        text: text,
        confidence: Double(line.confidence),
        rect: rect,
        isVertical: rect.height > rect.width * 1.4
      )
    }
  }

  private static func runVNRecognize(on image: CGImage,
                                     languages: [String],
                                     automaticallyDetect: Bool) -> [(String, Double, CGRect)] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    if !languages.isEmpty {
      let supported = (try? request.supportedRecognitionLanguages()) ?? []
      let filtered = resolveTextRequestLanguages(languages, supported: supported)
      if !filtered.isEmpty { request.recognitionLanguages = filtered }
    }
    if #available(iOS 16.0, macOS 13.0, *) {
      request.automaticallyDetectsLanguage = automaticallyDetect
    }
    request.usesLanguageCorrection = true
    let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
    try? handler.perform([request])
    let observations = (request as VNRequest).results as? [VNRecognizedTextObservation] ?? []
    return observations.compactMap { observation in
      guard let candidate = observation.topCandidates(1).first else { return nil }
      let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      return (text, Double(candidate.confidence), observation.boundingBox)
    }
  }

  // MARK: - Scoring, Clustering & Text Validation

  private static func scoreJapaneseBubble(_ lines: [OcrLineItem]) -> Double {
    guard !lines.isEmpty else { return -10 }
    var score = 0.0
    var realChars = 0
    var singleCharLines = 0
    for line in lines {
      let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
      let real = t.unicodeScalars.filter(isRealScriptScalar).count
      realChars += real
      let kana = t.unicodeScalars.filter(isKanaScalar).count
      if real <= 1 && lines.count >= 3 { singleCharLines += 1 }
      score += Double(real) * 1.0 + Double(kana) * 0.45 + line.confidence * 2.5
      if t.contains("▶") || t.contains("→") || t.contains("•") { score -= 2.5 }
      if t.contains("ーー") || t.contains("－～") || t.contains("--") || t.contains("弘は") { score -= 4.0 }
      if t.contains("・") && (t.hasSuffix("・") || t.hasPrefix("・")) { score -= 1.5 }
    }
    score -= Double(singleCharLines) * 3.5
    if realChars == 0 { return -10 }
    return score
  }

  private static func scoreHorizontalJapanese(_ lines: [OcrLineItem]) -> Double {
    guard !lines.isEmpty else { return -10 }
    var score = 0.0
    for line in lines {
      let t = line.text
      let real = t.unicodeScalars.filter(isRealScriptScalar).count
      let kana = t.unicodeScalars.filter(isKanaScalar).count
      score += Double(real) * 1.0 + Double(kana) * 0.4 + line.confidence * 4.0
    }
    return score
  }

  private static func scoreGeneralBubble(_ lines: [OcrLineItem], penalizeCyrillic: Bool = false) -> Double {
    guard !lines.isEmpty else { return -10 }
    return lines.reduce(0.0) { acc, line in
      let real = Double(line.text.unicodeScalars.filter(isRealScriptScalar).count)
      let cyr = penalizeCyrillic
        ? Double(line.text.unicodeScalars.filter { (0x0400...0x04ff).contains($0.value) }.count)
        : 0.0
      return acc + real + line.confidence * 3.0 - cyr * 8.0
    }
  }

  private static func isRealScriptScalar(_ s: Unicode.Scalar) -> Bool {
    let v = s.value
    return (0x3040...0x30ff).contains(v) || // Hiragana & Katakana
           (0x3400...0x9fff).contains(v) || // CJK Unified Ideographs
           (0xac00...0xd7af).contains(v) || // Hangul
           (0x0041...0x005a).contains(v) || // A-Z
           (0x0061...0x007a).contains(v) || // a-z
           (0x0400...0x04ff).contains(v)    // Cyrillic
  }

  private static func isKanaScalar(_ s: Unicode.Scalar) -> Bool {
    (0x3040...0x30ff).contains(s.value)
  }

  private static func isRealDialogueText(_ text: String, avgConfidence: Double) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let realCount = trimmed.unicodeScalars.filter(isRealScriptScalar).count
    guard realCount >= 1 else { return false }
    // Reject single noisy characters inside art regions unless confidence is high.
    if realCount == 1 && trimmed.count <= 3 && avgConfidence < 0.45 {
      return false
    }
    // Reject short decorative line-art hallucinations mixing ASCII, digits & punctuation
    // (e.g. "011O。", "5ID-010 1", "1-NE", "•A-", "- 2市本市，").
    // Reject decorative line-art hallucinations dominated by digits/slashes/bullets
    // even if a stray kanji like "日" appears (e.g. "11／0日/58\7。", "•一日010 1").
    let digitOrNoise = trimmed.unicodeScalars.filter {
      CharacterSet.decimalDigits.contains($0) || $0 == "/" || $0 == "\\" || $0 == "／" || $0 == "•"
    }.count
    let scriptChars = trimmed.unicodeScalars.filter(isRealScriptScalar).count
    if (digitOrNoise >= 3 && digitOrNoise >= scriptChars * 2) ||
        (digitOrNoise >= 2 && digitOrNoise >= scriptChars && avgConfidence < 0.75) {
      return false
    }
    let hasKana = trimmed.unicodeScalars.contains(where: isKanaScalar)
    let hasHan = trimmed.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
    if !hasKana && !hasHan {
      let alnum = trimmed.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
      if !alnum.isEmpty {
        let highlightLike = alnum.filter {
          $0 == "0" || $0 == "1" || $0 == "O" || $0 == "o" || $0 == "Q" || $0 == "l" || $0 == "I"
        }
        if Double(highlightLike.count) / Double(alnum.count) >= 0.6 && alnum.count <= 10 {
          return false
        }
        let digits = alnum.filter { CharacterSet.decimalDigits.contains($0) }
        if !digits.isEmpty && trimmed.count <= 12 && avgConfidence < 0.85 {
          return false
        }
      }
      if trimmed.count <= 4 && avgConfidence < 0.65 {
        return false
      }
    } else if !hasKana && hasHan && trimmed.contains(where: { $0.isNumber || $0 == "-" || $0 == "•" }) && avgConfidence < 0.60 {
      return false
    }
    return true
  }

  /// Converts Cyrillic look-alike characters leaked by Vision on stylized
  /// ALL-CAPS Latin comic fonts back to their ASCII Latin equivalents. Only
  /// invoked when the page language is already locked to a Latin script.
  private static func normalizeLatinHomoglyphs(_ text: String) -> String {
    let map: [Character: Character] = [
      "А": "A", "а": "a",
      "В": "B", "в": "b",
      "С": "C", "с": "c",
      "Е": "E", "е": "e",
      "Н": "H", "н": "h",
      "І": "I", "і": "i",
      "К": "K", "к": "k",
      "М": "M", "м": "m",
      "О": "O", "о": "o",
      "Р": "P", "р": "p",
      "Т": "T",
      "Х": "X", "х": "x",
      "У": "Y", "у": "y",
      "И": "U", "и": "u",
    ]
    return String(text.map { map[$0] ?? $0 })
  }

  private static func cleanBubbleLineText(_ raw: String) -> String {
    var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    // Remove leading/trailing stray OCR artifacts from bubble borders & box rules.
    while let first = t.first, first == "\\" || first == "|" || first == "/" { t.removeFirst() }
    while let last = t.last, last == "\\" || last == "|" || last == "/" { t.removeLast() }
    t = t.replacingOccurrences(of: "[■□▪▫\u{FFFD}]", with: "", options: .regularExpression)
    return t.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Rejects giant hand-drawn Katakana/ASCII sound effects drawn directly over
  /// artwork (e.g. "ドドドドド", "パアング", "スカード", "スズ", "ワー", or
  /// stylized English SFX like "RUMBLE...", "BOOM!", "CRACK!") so they never
  /// collide with speech bubbles or cover half the page.
  static func isGiantHandDrawnSFX(
    _ text: String,
    rect: CGRect,
    isJapanese: Bool,
    imageSize: CGSize = .zero,
    medianLineHeight: Double = 0,
    isUnboxed: Bool = false
  ) -> Bool {
    if isJapanese {
      let area = rect.width * rect.height
      guard area >= 42000 || (rect.width >= 230 && rect.height >= 160) || rect.height >= 450 else {
        return false
      }
      let compact = text.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
      guard compact.count <= 6 else { return false }
      let hasHiraganaOrHan = compact.unicodeScalars.contains {
        (0x3040...0x309f).contains($0.value) || (0x3400...0x9fff).contains($0.value)
      }
      return !hasHiraganaOrHan
    }

    // For non-Japanese (Latin/English) pages, only filter giant unboxed
    // single-token ALL-CAPS SFX (e.g. "RUMBLE...", "FUMBLE...", "BOOM!").
    // Keeping this scoped to unboxed lines avoids dropping shouted dialogue
    // inside speech bubbles (e.g. "STOP!!", "WAIT!").
    guard isUnboxed else { return false }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else {
      return false
    }
    let trailingPunct = CharacterSet(charactersIn: ".…!?~♪♡♥★☆-–—'\"")
    let core = trimmed.trimmingCharacters(in: trailingPunct)
    let letters = core.unicodeScalars.filter { CharacterSet.uppercaseLetters.contains($0) }
    guard !letters.isEmpty, letters.count <= 14 else { return false }
    let validCore = core.unicodeScalars.allSatisfy {
      CharacterSet.uppercaseLetters.contains($0) ||
      CharacterSet(charactersIn: "-'’").contains($0)
    }
    guard validCore else { return false }

    let area = rect.width * rect.height
    let imageArea = imageSize.width * imageSize.height
    let isHugeArea = area >= 42000 || (imageArea > 0 && area >= imageArea * 0.04)
    let isOversizedHeight = medianLineHeight > 0 && rect.height >= max(90.0, medianLineHeight * 2.5)
    return isHugeArea || isOversizedHeight
  }

  private static func averageConfidence(_ lines: [OcrLineItem]) -> Double {
    guard !lines.isEmpty else { return 0 }
    return lines.map(\.confidence).reduce(0, +) / Double(lines.count)
  }

  private static func detectDominantScriptBCP47(from text: String) -> String? {
    let scalars = text.unicodeScalars
    guard !scalars.isEmpty else { return nil }
    let kana = scalars.filter(isKanaScalar).count
    let hangul = scalars.filter { (0xac00...0xd7af).contains($0.value) }.count
    let han = scalars.filter { (0x3400...0x9fff).contains($0.value) }.count
    let cyrillic = scalars.filter { (0x0400...0x04ff).contains($0.value) }.count
    let latin = scalars.filter { (0x0041...0x007a).contains($0.value) && $0.properties.isAlphabetic }.count

    // Require Japanese kana/han to be significant relative to Latin so stray
    // untranslated SFX on English manga pages never trigger the slow ja-JP pipeline.
    if (kana >= 2 && (latin < 16 || kana + han >= latin)) ||
       (kana >= 1 && han >= 1 && hangul == 0 && (kana + han) * 2 >= latin) {
      return "ja-JP"
    }
    if hangul >= 2 && (latin < 16 || hangul >= latin) { return "ko-KR" }
    if cyrillic >= 4 && cyrillic >= latin { return "ru-RU" }
    if han >= 4 && kana == 0 && (latin < 16 || han >= latin) {
      let nl = NLLanguageRecognizer()
      nl.processString(text)
      if let lang = nl.dominantLanguage {
        if lang == .traditionalChinese { return "zh-Hant" }
        if lang == .japanese { return "ja-JP" }
      }
      return "zh-Hans"
    }
    if latin >= 8 && (han + kana + hangul) * 3 <= latin {
      let nl = NLLanguageRecognizer()
      nl.processString(text)
      let hyps = nl.languageHypotheses(withMaximum: 3)
      if let best = hyps.max(by: { $0.value < $1.value }) {
        let code = best.key.rawValue
        // Only trust a non-English Latin guess when there is enough text and
        // high confidence; short/ALL-CAPS English comics often fool NL into id/ro/pt/vi.
        if code.hasPrefix("en") { return "en-US" }
        if code != "und" && !code.hasPrefix("ru") && latin >= 40 && best.value >= 0.85 {
          return code
        }
      }
      return "en-US"
    }
    return nil
  }

  private static func normalizeVNLanguage(_ bcp47: String) -> String {
    let lower = bcp47.lowercased()
    if lower.hasPrefix("ja") { return "ja-JP" }
    if lower.hasPrefix("ko") { return "ko-KR" }
    if lower == "zh-hant" || lower == "zh-tw" || lower == "zh-hk" { return "zh-Hant" }
    if lower.hasPrefix("zh") { return "zh-Hans" }
    if lower.hasPrefix("en") { return "en-US" }
    if lower.hasPrefix("ru") { return "ru-RU" }
    return bcp47
  }

  private static func clusterNearbyLines(_ items: [OcrLineItem], verticalOnly: Bool) -> [[Int]] {
    let candidateIndices = items.indices.filter {
      let item = items[$0]
      if verticalOnly {
        return item.isVertical || (item.text.count <= 2 && item.rect.width <= 36 && item.rect.height <= 36)
      }
      return !item.isVertical
    }
    guard !candidateIndices.isEmpty else { return [] }
    var parent = Array(0..<items.count)
    func find(_ x: Int) -> Int {
      var r = x
      while parent[r] != r { r = parent[r] }
      var c = x
      while parent[c] != r { let n = parent[c]; parent[c] = r; c = n }
      return r
    }
    func union(_ a: Int, _ b: Int) {
      let ra = find(a), rb = find(b)
      if ra != rb { parent[rb] = ra }
    }

    for i in 0..<candidateIndices.count {
      let idxA = candidateIndices[i]
      let a = items[idxA].rect
      for j in (i + 1)..<candidateIndices.count {
        let idxB = candidateIndices[j]
        let b = items[idxB].rect
        if verticalOnly {
          // Cluster lines in the same vertical box even if a middle character was missed.
          let xOverlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
          let xGap = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
          let yGap = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
          if (xOverlap >= -28 || xGap <= 28) && yGap <= 110 {
            union(idxA, idxB)
          }
        } else {
          let maxH = max(a.height, b.height)
          let vGap = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
          let hOverlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
          if vGap <= maxH * 1.4 && hOverlap >= min(a.width, b.width) * 0.15 {
            union(idxA, idxB)
          }
        }
      }
    }

    var groups: [Int: [Int]] = [:]
    for idx in candidateIndices {
      groups[find(idx), default: []].append(idx)
    }
    return Array(groups.values)
  }

  private static func deduplicatePreservingContainers(_ lines: [[String: Any]],
                                                      containers: [[String: Any]]) -> ([[String: Any]], [[String: Any]]) {
    // Track which indices belong to a container (never drop container members).
    var protected = Set<Int>()
    for c in containers {
      for idx in (c["blockIndices"] as? [Int] ?? []) { protected.insert(idx) }
    }
    var kept: [[String: Any]] = []
    var oldToNew: [Int: Int] = [:]
    for (oldIdx, line) in lines.enumerated() {
      let rect = lineRect(line)
      let area = rect.width * rect.height
      let text = line["text"] as? String ?? ""
      let norm = normalizeForDedup(text)
      if !protected.contains(oldIdx) {
        let isDup = kept.contains { existing in
          let er = lineRect(existing)
          let overlap = rect.intersection(er)
          guard !overlap.isNull else { return false }
          let minArea = min(area, er.width * er.height)
          guard minArea > 0, (overlap.width * overlap.height) >= 0.55 * minArea else { return false }
          let en = normalizeForDedup(existing["text"] as? String ?? "")
          return !norm.isEmpty && !en.isEmpty && (norm == en || en.contains(norm) || norm.contains(en))
        }
        if isDup { continue }
      }
      oldToNew[oldIdx] = kept.count
      kept.append(line)
    }
    var newContainers: [[String: Any]] = []
    for var c in containers {
      let mapped = (c["blockIndices"] as? [Int] ?? []).compactMap { oldToNew[$0] }
      if !mapped.isEmpty {
        c["blockIndices"] = mapped
        newContainers.append(c)
      }
    }
    return (kept, newContainers)
  }

  // MARK: - Image Preparation & Legacy Fallback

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

    if #available(iOS 26.0, macOS 26.0, *) {
      let target = Locale.Language(identifier: targetCode)
      var source: Locale.Language
      let hasExplicitSource = !(sourceCode?.isEmpty ?? true)
      if let sourceCode, !sourceCode.isEmpty {
        source = Locale.Language(identifier: sourceCode)
      } else {
        let detected = detectDominantScriptBCP47(from: joined) ?? detectSourceLanguage(joined)
        source = Locale.Language(identifier: detected)
      }
      // Pass through unchanged when the detected page language already matches
      // the target language (e.g. a Chinese page inside a Japanese gallery).
      if isSameLanguageFamily(source, target) {
        return ["lines": lines]
      }
      let availability: LanguageAvailability
      if #available(iOS 26.4, macOS 26.4, *) {
        availability = LanguageAvailability(preferredStrategy: .highFidelity)
      } else {
        availability = LanguageAvailability()
      }
      var status = await availability.status(from: source, to: target)
      // When source language was auto-detected and is not installed (common when
      // NLLanguageRecognizer mislabels short/ALL-CAPS English as id/ro/pt/vi),
      // try remaining language hypotheses and script-dominant fallbacks before failing.
      if !hasExplicitSource && status != .installed {
        var candidates: [String] = []
        let rec = NLLanguageRecognizer()
        rec.processString(joined)
        for (lang, _) in rec.languageHypotheses(withMaximum: 5).sorted(by: { $0.value > $1.value }) {
          let code = lang.rawValue
          if code != "und" && !candidates.contains(code) { candidates.append(code) }
        }
        let latinCount = joined.unicodeScalars.filter { (0x0041...0x007a).contains($0.value) && $0.properties.isAlphabetic }.count
        let kanaCount = joined.unicodeScalars.filter(isKanaScalar).count
        let hanCount = joined.unicodeScalars.filter { (0x3400...0x9fff).contains($0.value) }.count
        if latinCount >= 4 && latinCount >= (kanaCount + hanCount) * 2 && !candidates.contains("en") {
          candidates.append("en")
        }
        if kanaCount >= 2 && (kanaCount + hanCount) >= latinCount && !candidates.contains("ja") {
          candidates.append("ja")
        }
        for code in candidates {
          let cand = Locale.Language(identifier: code)
          if cand == source { continue }
          if isSameLanguageFamily(cand, target) { continue }
          if await availability.status(from: cand, to: target) == .installed {
            source = cand
            status = .installed
            break
          }
        }
      }
      let session: TranslationSession
      if #available(iOS 26.4, macOS 26.4, *) {
        session = TranslationSession(
          installedSource: source, target: target, preferredStrategy: .highFidelity)
      } else {
        session = TranslationSession(installedSource: source, target: target)
      }
      switch status {
      case .unsupported:
        throw NSError(domain: "LiveTextOCR", code: 11,
                      userInfo: [NSLocalizedDescriptionKey: "TRANSLATION_UNAVAILABLE"])
      case .supported:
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
        let isEnglish = source.languageCode == .english
        let preparedLines = isEnglish
          ? lines.map { sentenceCaseIfAllCaps(rejoinHyphenatedEnglish($0)) }
          : lines
        let translated = try await translateLines(preparedLines, session: session)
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

  @available(iOS 18.0, macOS 15.0, *)
  private static func translateLines(_ lines: [String],
                                     session: TranslationSession) async throws -> [String] {
    let indices = lines.indices.filter {
      let t = lines[$0].trimmingCharacters(in: .whitespacesAndNewlines)
      return !t.isEmpty && t.unicodeScalars.contains(where: isRealScriptScalar)
    }
    guard !indices.isEmpty else { return lines }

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

  /// Cleans Apple on-device translation output: collapses unintended repeated
  /// utterances, removes duplicate blank lines, and strips stray ASCII spaces
  /// adjacent to full-width CJK punctuation.
  private static func sanitizeTranslatedText(_ raw: String, source: String) -> String {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return trimmed }

    // Collapse multiple blank lines produced by Apple Translation on multi-line blocks.
    trimmed = trimmed.replacingOccurrences(of: "\\n\\s*\\n+", with: "\n", options: .regularExpression)
    // Strip Unicode replacement characters emitted by generative strategies.
    trimmed = trimmed.replacingOccurrences(of: "\u{FFFD}", with: "")
    // Normalize noisy OCR ellipsis runs (e.g. "...•・•", "…・…・・・。") into clean "……".
    trimmed = trimmed.replacingOccurrences(of: "[・•·.…]{3,}", with: "……", options: .regularExpression)
    trimmed = trimmed.replacingOccurrences(of: "([。！？])・+", with: "$1", options: .regularExpression)
    trimmed = trimmed.replacingOccurrences(of: "……+", with: "……", options: .regularExpression)
    // Remove stray ASCII spaces right after/before full-width CJK punctuation.
    trimmed = trimmed.replacingOccurrences(of: "([。！？，：；、」』）]) +", with: "$1", options: .regularExpression)
    trimmed = trimmed.replacingOccurrences(of: " +([。！？，：；、」』）])", with: "$1", options: .regularExpression)

    guard trimmed.count >= 4 else { return trimmed }
    if hasDoubledRepeat(source.trimmingCharacters(in: .whitespacesAndNewlines)) {
      return trimmed
    }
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

  /// Reconnects English words split across OCR lines by a trailing hyphen
  /// (e.g. "wonder- ful" -> "wonderful") while preserving dashes between words.
  private static func rejoinHyphenatedEnglish(_ text: String) -> String {
    text.replacingOccurrences(
      of: "([A-Za-z])[-\u{00AD}]\\s+([A-Za-z])",
      with: "$1$2",
      options: .regularExpression
    )
  }

  /// Converts ALL-CAPS comic dialogue (e.g. "A GIRL NAMED FIREFLY...") to
  /// natural sentence case before sending to Apple Translation so proper nouns
  /// and ordinary words are not mistaken for untranslatable acronyms.
  private static func sentenceCaseIfAllCaps(_ text: String) -> String {
    let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
    guard letters.count >= 4 else { return text }
    let upper = letters.filter { $0.properties.isUppercase }.count
    guard Double(upper) / Double(letters.count) >= 0.85 else { return text }
    var lower = text.lowercased()
    lower = lower.replacingOccurrences(
      of: "(?<![a-z])i(?![a-z])",
      with: "I",
      options: .regularExpression
    )
    var chars = Array(lower)
    var capNext = true
    for i in chars.indices {
      if capNext && chars[i].isLetter {
        chars[i] = Character(chars[i].uppercased())
        capNext = false
      } else if chars[i] == "." || chars[i] == "!" || chars[i] == "?" || chars[i] == "\n" {
        capNext = true
      }
    }
    return String(chars)
  }

  private static func isSameLanguageFamily(_ source: Locale.Language, _ target: Locale.Language) -> Bool {
    guard let sc = source.languageCode, let tc = target.languageCode, sc == tc else {
      return false
    }
    if sc == .chinese {
      let sScript = source.script?.identifier ?? "Hans"
      let tScript = target.script?.identifier ?? "Hans"
      return sScript == tScript
    }
    return true
  }

  private static func detectSourceLanguage(_ text: String) -> String {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    guard let language = recognizer.dominantLanguage?.rawValue else { return "en" }
    return language
  }
}
