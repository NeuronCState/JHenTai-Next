import Cocoa
import FlutterMacOS

/// Owns the security scope for the directory while Dart saves images into it.
@MainActor
final class SingleImageSaveDirectory {
  private var scopedURL: URL?
  private var channel: FlutterMethodChannel?
  private var picking = false

  func register(messenger: FlutterBinaryMessenger, window: @escaping () -> NSWindow?) {
    let channel = FlutterMethodChannel(name: "jhentai/single_image_save_directory", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "restore":
        result(try? self.restore().path)
      case "pick":
        self.pick(in: window(), result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  private func bookmarkFile() throws -> URL {
    let support = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    )
    let directory = support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "JHenTai", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("single-image-save-directory.bookmark")
  }

  private func restore() throws -> URL {
    let file = try bookmarkFile()
    var stale = false
    let url = try URL(
      resolvingBookmarkData: Data(contentsOf: file),
      options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale
    )
    try activate(url, bookmarkFile: file, persist: stale)
    return url
  }

  private func pick(in window: NSWindow?, result: @escaping FlutterResult) {
    guard !picking else {
      result(nil)
      return
    }
    picking = true
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    panel.directoryURL = scopedURL

    let completion: (NSApplication.ModalResponse) -> Void = { response in
      defer { self.picking = false }
      guard response == .OK, let url = panel.url else {
        result(nil)
        return
      }
      do {
        try self.activate(url, bookmarkFile: self.bookmarkFile(), persist: true)
        result(url.path)
      } catch {
        result(FlutterError(code: "SAVE_DIRECTORY_UNAVAILABLE", message: error.localizedDescription, details: nil))
      }
    }
    if let window {
      panel.beginSheetModal(for: window, completionHandler: completion)
    } else {
      panel.begin(completionHandler: completion)
    }
  }

  private func activate(_ url: URL, bookmarkFile: URL, persist: Bool) throws {
    let scoped = url.startAccessingSecurityScopedResource()
    do {
      // Creating a probe also detects read-only volumes and ACL restrictions.
      let probe = url.appendingPathComponent(".jhentai-\(UUID().uuidString)")
      try Data().write(to: probe, options: .withoutOverwriting)
      try FileManager.default.removeItem(at: probe)
      if persist {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        try data.write(to: bookmarkFile, options: .atomic)
      }
    } catch {
      if scoped { url.stopAccessingSecurityScopedResource() }
      throw error
    }
    stopAccessing()
    scopedURL = scoped ? url : nil
  }

  func stopAccessing() {
    scopedURL?.stopAccessingSecurityScopedResource()
    scopedURL = nil
  }
}
