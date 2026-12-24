// nivovk-translate: reads the text in the game's window, translates it on this Mac and shows it over the game.
// Copyright 2026 Sercan Firat, Nivogli. Apache-2.0
//
//   nivovk-translate <game pid | auto> <to, e.g. de> [from, en]    until the game, or with auto its parent, ends
//   nivovk-translate --picture <in.png> <out.png> <to> [from]      the same on a picture, for tests
//   nivovk-translate --languages                                   what this Mac can translate from English
//
// Nothing leaves the Mac: Vision reads the text and Apple's Translation framework translates it.
import AppKit
import ScreenCaptureKit
import Translation
import Vision

/// NIVOVK_TRANSLATE_LOG=1 says on the standard error what each round saw.
let logging = ProcessInfo.processInfo.environment["NIVOVK_TRANSLATE_LOG"] != nil
func log(_ s: @autoclosure () -> String) { if logging { FileHandle.standardError.write(Data((s() + "\n").utf8)) } }

struct Line { var text: String; var box: CGRect }   // box: 0..1, origin at the bottom left

// MARK: Reading

func readLines(_ image: CGImage, from: String) throws -> [Line] {
  let r = VNRecognizeTextRequest()
  r.recognitionLevel = .accurate
  r.usesLanguageCorrection = true
  r.recognitionLanguages = [from]
  r.minimumTextHeight = 0.012
  try VNImageRequestHandler(cgImage: image).perform([r])
  return (r.results ?? []).compactMap { o in
    guard let c = o.topCandidates(1).first, c.confidence >= 0.4 else { return nil }
    let t = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
    // Numbers, key names and single signs stay as they are.
    guard t.unicodeScalars.filter({ CharacterSet.letters.contains($0) }).count >= 4 else { return nil }
    return Line(text: t, box: o.boundingBox)
  }
}

/// Lines right below each other with the same left edge or centre and size are one sentence.
func joinLines(_ lines: [Line]) -> [Line] {
  var out: [(line: Line, last: CGRect)] = []
  for l in lines.sorted(by: { $0.box.maxY > $1.box.maxY }) {
    if let i = out.firstIndex(where: { o in
      let gap = o.last.minY - l.box.maxY, h = min(o.last.height, l.box.height)
      return gap > -0.3 * h && gap < 0.7 * h && abs(o.last.height - l.box.height) < 0.35 * h
        && (abs(o.last.minX - l.box.minX) < h || abs(o.last.midX - l.box.midX) < h)
        && o.last.width > 0.12 && !".!?:".contains(o.line.text.last ?? " ")
    }) {
      out[i].line.text += " " + l.text
      out[i].line.box = out[i].line.box.union(l.box)
      out[i].last = l.box
    } else { out.append((l, l.box)) }
  }
  return out.map(\.line)
}

// MARK: Translating

actor Translator {
  private let session: TranslationSession
  private var known: [String: String] = [:]
  init(from: String, to: String) {
    session = TranslationSession(installedSource: .init(identifier: from), target: .init(identifier: to))
  }
  func cached(_ t: String) -> String? { known[t] }
  /// One text at a time, so that the first one can be shown while the others are still being translated.
  func translate(_ t: String) async -> String? {
    if let k = known[t] { return k }
    guard let r = try? await session.translate(t) else { return nil }
    if known.count > 4000 { known.removeAll() }
    known[t] = r.targetText
    return r.targetText
  }
}

func languagesReady(from: String, to: String) async -> Bool {
  await LanguageAvailability().status(from: .init(identifier: from), to: .init(identifier: to)) == .installed
}

// MARK: Drawing

func drawTexts(_ items: [(Line, String)], in size: CGSize) {
  for (l, text) in items {
    var r = CGRect(x: l.box.minX * size.width, y: l.box.minY * size.height, width: l.box.width * size.width, height: l.box.height * size.height)
    let pad = max(3, 0.006 * size.height)
    r = r.insetBy(dx: -pad * 1.5, dy: -pad * 0.5)
    // A single line may grow to the right instead of breaking, by half or up to a twelfth of the width.
    let room = min(max(r.width * 1.5, r.width + size.width / 12), size.width - r.minX)
    let style = NSMutableParagraphStyle(); style.lineBreakMode = .byWordWrapping
    var pt = min(max(r.height * 0.62, 11), size.height * 0.05)
    var s = NSAttributedString()
    var need = CGRect.zero
    // Smaller until it fits; translations are often longer than the original.
    while true {
      s = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: pt, weight: .medium), .foregroundColor: NSColor.white, .paragraphStyle: style])
      need = s.boundingRect(with: CGSize(width: r.width - 2 * pad, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
      if need.height <= r.height {
        // The longest word has to fit too, or it breaks in the middle.
        let word = text.split(separator: " ").map { NSAttributedString(string: String($0), attributes: s.attributes(at: 0, effectiveRange: nil)).size().width }.max() ?? 0
        if word <= r.width - 2 * pad { break }
      }
      let line = s.size().width + 2 * pad + 1
      if line <= room, line > r.width { r.size.width = line; continue }
      if pt <= 11 { break }
      pt = max(11, pt * 0.9)
    }
    if need.height > r.height { r = CGRect(x: r.minX, y: r.maxY - need.height - pad, width: r.width, height: need.height + pad) }
    NSColor(white: 0.06, alpha: 0.96).setFill()
    NSBezierPath(roundedRect: r, xRadius: pad, yRadius: pad).fill()
    s.draw(with: CGRect(x: r.minX + pad, y: r.midY - need.height / 2, width: r.width - 2 * pad, height: need.height), options: [.usesLineFragmentOrigin])
  }
}

final class OverlayView: NSView {
  var items: [(Line, String)] = [] { didSet { needsDisplay = true } }
  override func draw(_ dirty: NSRect) { drawTexts(items, in: bounds.size) }
}

// MARK: Over the game

@MainActor final class Overlay {
  let pid: pid_t, from: String, translator: Translator
  let view = OverlayView()
  let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
  var before: Set<String> = [], first = true

  init(pid: pid_t, from: String, to: String) {
    self.pid = pid; self.from = from; translator = Translator(from: from, to: to)
    window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
    window.ignoresMouseEvents = true; window.hidesOnDeactivate = false
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    window.contentView = view
  }

  func gameWindow() async -> SCWindow? {
    guard let c = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return nil }
    // Without a pid: the largest window of NivoVK's Wine. Stores have smaller ones, or none while a game runs.
    let wine = pid > 0 ? [pid] : NSWorkspace.shared.runningApplications
      .filter { $0.executableURL?.path.contains("/NivoVK/runtime/wine/") ?? false }.map(\.processIdentifier)
    return c.windows.filter { wine.contains($0.owningApplication?.processID ?? 0) && $0.frame.width > 400 && $0.frame.height > 300 }
      .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
  }

  /// One round. False when the game has no window on screen.
  func update() async -> Bool {
    guard let w = await gameWindow() else { log("no game window"); view.items = []; window.orderOut(nil); return false }
    let main = NSScreen.screens.first?.frame.height ?? 0   // ScreenCaptureKit counts from the top
    window.setFrame(CGRect(x: w.frame.minX, y: main - w.frame.maxY, width: w.frame.width, height: w.frame.height), display: false)
    if first {   // macOS prepares its text recognition once, which can take a minute
      first = false
      view.items = [(Line(text: "", box: CGRect(x: 0.02, y: 0.92, width: 0.2, height: 0.04)), "Getting translation ready…")]
      window.orderFrontRegardless()
    }
    let conf = SCStreamConfiguration()
    let scale = min(1, 1920 / w.frame.width) * (w.frame.width < 1200 ? 2 : 1)
    conf.width = Int(w.frame.width * scale); conf.height = Int(w.frame.height * scale); conf.showsCursor = false
    guard let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: conf) else { log("cannot read the window"); return false }
    let from = self.from
    let lines = joinLines((try? await Task.detached(priority: .utility) { try readLines(img, from: from) }.value) ?? [])
    // Only text that was there the last time too: a line that is still being typed or fading in reads wrong.
    let now = Set(lines.map(\.text)), steady = lines.filter { before.contains($0.text) }
    before = now
    log("\(w.owningApplication?.applicationName ?? "?") \(Int(w.frame.width))x\(Int(w.frame.height)): \(lines.count) texts, \(steady.count) steady")
    var items: [(Line, String)] = []
    for l in steady { if let t = await translator.cached(l.text), t.caseInsensitiveCompare(l.text) != .orderedSame { items.append((l, t)) } }
    view.items = items
    window.orderFrontRegardless()
    // The largest text first, at most four a round: then look again, the text may be gone.
    var n = 0
    for l in steady.sorted(by: { $0.box.height > $1.box.height }) where await translator.cached(l.text) == nil {
      if let t = await translator.translate(l.text), t.caseInsensitiveCompare(l.text) != .orderedSame { view.items.append((l, t)) }
      n += 1; if n == 4 { break }
    }
    return true
  }

  func run() async {
    while pid > 0 ? kill(pid, 0) == 0 : getppid() != 1 {
      let seen = await update()
      try? await Task.sleep(for: .milliseconds(seen ? 500 : 2000))
    }
  }
}

// MARK: Start

func picture(_ a: [String]) async -> Int32 {
  guard a.count >= 5, let src = NSImage(contentsOfFile: a[2])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 2 }
  let from = a.count > 5 ? a[5] : "en"
  guard await languagesReady(from: from, to: a[4]) else { print("language not installed"); return 3 }
  let clock = ContinuousClock()
  var lines: [Line] = []
  let t0 = clock.measure { lines = joinLines((try? readLines(src, from: from)) ?? []) }
  let tr = Translator(from: from, to: a[4])
  var items: [(Line, String)] = []
  let t1 = await clock.measure { for l in lines { if let t = await tr.translate(l.text) { items.append((l, t)) } } }
  print("\(lines.count) texts, read in \(t0), translated in \(t1)")
  for (l, t) in items { print("\(l.text) -> \(t)") }
  let size = CGSize(width: src.width, height: src.height)
  guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: src.width, pixelsHigh: src.height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSGraphicsContext.current?.cgContext.draw(src, in: CGRect(origin: .zero, size: size))
  drawTexts(items.filter { $0.1.caseInsensitiveCompare($0.0.text) != .orderedSame }, in: size)
  NSGraphicsContext.restoreGraphicsState()
  try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[3]))
  return 0
}

// Not an async main: NSApplication.run inside one blocks the main actor, and nothing after it would run.
@main struct Main {
  @MainActor static func main() {
    let a = CommandLine.arguments
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in exit(await start(a)) }
    app.run()
  }

  @MainActor static func start(_ a: [String]) async -> Int32 {
    if a.count > 1, a[1] == "--languages" {
      let l = LanguageAvailability()
      for lang in await l.supportedLanguages {
        let st = await l.status(from: .init(identifier: "en"), to: lang)
        if st != .unsupported { print("\(lang.minimalIdentifier) \(st == .installed ? "installed" : "available")") }
      }
      return 0
    }
    if a.count > 1, a[1] == "--picture" { return await picture(a) }
    guard a.count > 2, let pid = a[1] == "auto" ? 0 : pid_t(a[1]) else { print("usage: nivovk-translate <game pid | auto> <to> [from]"); return 2 }
    let from = a.count > 3 ? a[3] : "en"
    guard await languagesReady(from: from, to: a[2]) else { print("status=language"); return 3 }
    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { print("status=permission"); return 4 }
    await Overlay(pid: pid, from: from, to: a[2]).run()
    return 0
  }
}
