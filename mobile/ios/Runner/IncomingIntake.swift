import Flutter
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Manages staged electronic receipts arriving from the iOS Share Extension
/// (via App Group container) and Files / "Open In" file URLs.
final class IncomingIntakeManager {
  static let shared = IncomingIntakeManager()

  static let appGroupId = "group.com.billdesk.billdeskMobile"
  static let maxFileBytes = 20 * 1024 * 1024
  static let maxTranscodePixelSize = 4096

  private let lock = NSLock()
  private weak var channel: FlutterMethodChannel?

  private init() {}

  func attach(channel: FlutterMethodChannel) {
    lock.lock()
    self.channel = channel
    lock.unlock()

    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else {
        reply(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "drainIncomingFiles":
        DispatchQueue.global(qos: .userInitiated).async {
          let items = self.drainIncomingFiles()
          DispatchQueue.main.async { reply(items) }
        }
      case "acknowledgeIncomingFile":
        guard let id = call.arguments as? String, !id.isEmpty else {
          reply(FlutterError(code: "INVALID_ARGS", message: "Missing item id", details: nil))
          return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          let ok = self.acknowledgeIncomingFile(id: id)
          DispatchQueue.main.async { reply(ok) }
        }
      default:
        reply(FlutterMethodNotImplemented)
      }
    }
  }

  func notifyIncomingFiles() {
    lock.lock()
    let activeChannel = channel
    lock.unlock()
    DispatchQueue.main.async {
      activeChannel?.invokeMethod("onIncomingFiles", arguments: nil)
    }
  }

  /// Stages one or more file URLs received from Files / Open In sequentially into
  /// the host app's private IncomingInbox directory and notifies Flutter.
  @discardableResult
  func stageOpenInURLs(_ urls: [URL]) -> Int {
    let fileURLs = urls.filter { $0.isFileURL }
    if fileURLs.isEmpty { return 0 }
    var staged = 0
    for url in fileURLs {
      let ok = autoreleasepool { stageOpenInURL(url) }
      if ok {
        staged += 1
      }
    }
    if staged > 0 {
      notifyIncomingFiles()
    }
    return staged
  }

  private func localInboxURL() -> URL? {
    guard let support = try? FileManager.default.url(
      for: .applicationSupportDirectory,
      in: .userDomainMask,
      appropriateFor: nil,
      create: true
    ) else {
      return nil
    }
    var inbox = support
      .appendingPathComponent("billdesk", isDirectory: true)
      .appendingPathComponent("IncomingInbox", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try inbox.setResourceValues(values)
      return inbox
    } catch {
      NSLog("Billdesk local inbox setup failed: %@", error.localizedDescription)
      return nil
    }
  }

  private func appGroupInboxURL() -> URL? {
    guard let container = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: Self.appGroupId
    ) else {
      return nil
    }
    return container.appendingPathComponent("SharedInbox", isDirectory: true)
  }

  private func stageOpenInURL(_ url: URL) -> Bool {
    guard let inboxDir = localInboxURL() else { return false }
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed { url.stopAccessingSecurityScopedResource() }
      cleanupDocumentsInboxCopyIfNeeded(url)
    }

    let fm = FileManager.default
    let originalName = url.lastPathComponent.isEmpty ? "外部单据" : url.lastPathComponent
    let id = UUID().uuidString.lowercased()
    let itemDir = inboxDir.appendingPathComponent(id, isDirectory: true)

    do {
      try fm.createDirectory(at: itemDir, withIntermediateDirectories: true)
      let attrs = try fm.attributesOfItem(atPath: url.path)
      let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
      if fileSize <= 0 {
        try writeErrorMetadata(
          id: id,
          name: originalName,
          source: "open_in",
          error: "\(originalName) 为空文件",
          in: itemDir
        )
        return true
      }
      if fileSize > Self.maxFileBytes {
        try writeErrorMetadata(
          id: id,
          name: originalName,
          source: "open_in",
          error: "\(originalName) 超过 20 MB 限制",
          in: itemDir
        )
        return true
      }

      guard let header = Self.readHeaderBytes(from: url, count: 16) else {
        try writeErrorMetadata(
          id: id,
          name: originalName,
          source: "open_in",
          error: "无法读取 \(originalName)",
          in: itemDir
        )
        return true
      }

      let finalKind: String
      let finalExt: String
      let finalSize: Int
      let payloadName: String

      if let detected = Self.detectSupportedFormat(header) {
        finalKind = detected.kind
        finalExt = detected.ext
        payloadName = "payload.\(finalExt)"
        let payloadURL = itemDir.appendingPathComponent(payloadName)
        let tempURL = itemDir.appendingPathComponent(".\(payloadName).tmp")
        try fm.copyItem(at: url, to: tempURL)
        try fm.moveItem(at: tempURL, to: payloadURL)
        finalSize = fileSize
      } else {
        finalKind = "image/jpeg"
        finalExt = "jpg"
        payloadName = "payload.jpg"
        let payloadURL = itemDir.appendingPathComponent(payloadName)
        let tempURL = itemDir.appendingPathComponent(".payload.jpg.tmp")
        guard let encodedSize = Self.transcodeImageFileToJPEG(
          sourceURL: url,
          destinationURL: tempURL,
          maxPixelSize: Self.maxTranscodePixelSize
        ) else {
          try writeErrorMetadata(
            id: id,
            name: originalName,
            source: "open_in",
            error: "\(originalName) 不是支持的 PDF 或图片格式",
            in: itemDir
          )
          return true
        }
        if encodedSize > Self.maxFileBytes {
          try? fm.removeItem(at: tempURL)
          try writeErrorMetadata(
            id: id,
            name: originalName,
            source: "open_in",
            error: "\(originalName) 超过 20 MB 限制",
            in: itemDir
          )
          return true
        }
        try fm.moveItem(at: tempURL, to: payloadURL)
        finalSize = encodedSize
      }

      let cleanName = Self.sanitizeFilename(originalName, fallbackStem: "导入单据", ext: finalExt)
      let formatter = ISO8601DateFormatter()
      let metadata: [String: Any] = [
        "id": id,
        "name": cleanName,
        "kind": finalKind,
        "source": "open_in",
        "createdAt": formatter.string(from: Date()),
        "size": finalSize,
        "file": payloadName,
      ]
      let metaBytes = try JSONSerialization.data(withJSONObject: metadata, options: [])
      try metaBytes.write(to: itemDir.appendingPathComponent("meta.json"), options: [.atomic])
      return true
    } catch {
      try? fm.removeItem(at: itemDir)
      NSLog("Billdesk failed to stage open-in URL %@: %@", url.path, error.localizedDescription)
      return false
    }
  }

  private func writeErrorMetadata(
    id: String,
    name: String,
    source: String,
    error: String,
    in itemDir: URL
  ) throws {
    let formatter = ISO8601DateFormatter()
    let metadata: [String: Any] = [
      "id": id,
      "name": name,
      "kind": "",
      "source": source,
      "createdAt": formatter.string(from: Date()),
      "size": 0,
      "file": "",
      "error": error,
    ]
    let metaBytes = try JSONSerialization.data(withJSONObject: metadata, options: [])
    try metaBytes.write(to: itemDir.appendingPathComponent("meta.json"), options: [.atomic])
  }

  private func cleanupDocumentsInboxCopyIfNeeded(_ url: URL) {
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
      return
    }
    let docsInbox = docs.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL
    let target = url.standardizedFileURL
    if target.path.hasPrefix(docsInbox.path + "/") {
      try? FileManager.default.removeItem(at: target)
    }
  }

  func drainIncomingFiles() -> [[String: Any]] {
    var directories: [URL] = []
    if let shared = appGroupInboxURL() {
      directories.append(shared)
    }
    if let local = localInboxURL() {
      directories.append(local)
    }

    var results: [[String: Any]] = []
    let fm = FileManager.default

    for dir in directories {
      guard let children = try? fm.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles]
      ) else {
        continue
      }

      for entry in children {
        let metaURL = entry.appendingPathComponent("meta.json")
        guard fm.fileExists(atPath: metaURL.path) else {
          // Clean up abandoned staging folders that never wrote meta.json.
          if let attrs = try? fm.attributesOfItem(atPath: entry.path),
             let modified = attrs[.modificationDate] as? Date,
             Date().timeIntervalSince(modified) > 120 {
            try? fm.removeItem(at: entry)
          }
          continue
        }

        guard let metaData = try? Data(contentsOf: metaURL),
              let parsed = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any] else {
          continue
        }

        let id = (parsed["id"] as? String) ?? entry.lastPathComponent
        let name = (parsed["name"] as? String) ?? "外部单据"
        let kind = (parsed["kind"] as? String) ?? ""
        let source = (parsed["source"] as? String) ?? "share_extension"
        let createdAt = (parsed["createdAt"] as? String) ?? ""
        let size = (parsed["size"] as? Int) ?? 0
        let errorMessage = (parsed["error"] as? String) ?? ""
        let fileName = (parsed["file"] as? String) ?? ""

        if !errorMessage.isEmpty {
          results.append([
            "id": id,
            "path": "",
            "name": name,
            "kind": kind,
            "source": source,
            "createdAt": createdAt,
            "size": size,
            "error": errorMessage,
          ])
          continue
        }

        let payloadURL = entry.appendingPathComponent(fileName)
        guard !fileName.isEmpty, fm.fileExists(atPath: payloadURL.path) else {
          results.append([
            "id": id,
            "path": "",
            "name": name,
            "kind": kind,
            "source": source,
            "createdAt": createdAt,
            "size": 0,
            "error": "\(name) 文件不完整，未能导入",
          ])
          continue
        }

        results.append([
          "id": id,
          "path": payloadURL.path,
          "name": name,
          "kind": kind,
          "source": source,
          "createdAt": createdAt,
          "size": size,
          "error": "",
        ])
      }
    }

    results.sort {
      (($0["createdAt"] as? String) ?? "") < (($1["createdAt"] as? String) ?? "")
    }
    return results
  }

  func acknowledgeIncomingFile(id: String) -> Bool {
    guard !id.contains("/"), !id.contains("..") else { return false }
    var removed = false
    let candidates = [appGroupInboxURL(), localInboxURL()].compactMap { $0 }
    for dir in candidates {
      let target = dir.appendingPathComponent(id, isDirectory: true)
      if FileManager.default.fileExists(atPath: target.path) {
        try? FileManager.default.removeItem(at: target)
        removed = true
      }
    }
    return removed
  }

  private static func readHeaderBytes(from url: URL, count: Int) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    return try? handle.read(upToCount: count)
  }

  private static func detectSupportedFormat(_ header: Data) -> (kind: String, ext: String)? {
    if header.count >= 5 && header.prefix(5) == Data([0x25, 0x50, 0x44, 0x46, 0x2D]) {
      return ("application/pdf", "pdf")
    }
    if header.count >= 8 && header.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
      return ("image/png", "png")
    }
    if header.count >= 3 && header.prefix(3) == Data([0xFF, 0xD8, 0xFF]) {
      return ("image/jpeg", "jpg")
    }
    if header.count >= 12 && header.prefix(4) == Data("RIFF".utf8) && header.subdata(in: 8..<12) == Data("WEBP".utf8) {
      return ("image/webp", "webp")
    }
    return nil
  }

  private static func transcodeImageFileToJPEG(
    sourceURL: URL,
    destinationURL: URL,
    maxPixelSize: Int
  ) -> Int? {
    let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, sourceOptions as CFDictionary) else {
      return nil
    }
    let thumbOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: false,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
      return nil
    }
    guard let dest = CGImageDestinationCreateWithURL(
      destinationURL as CFURL,
      UTType.jpeg.identifier as CFString,
      1,
      nil
    ) else {
      return nil
    }
    let destProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.88]
    CGImageDestinationAddImage(dest, cgImage, destProps as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      return nil
    }
    let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
    return (attrs?[.size] as? NSNumber)?.intValue
  }

  private static func sanitizeFilename(_ raw: String, fallbackStem: String, ext: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = URL(fileURLWithPath: trimmed.isEmpty ? fallbackStem : trimmed).lastPathComponent
    let cleaned = base.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    let truncated = String(cleaned.prefix(160))
    if truncated.lowercased().hasSuffix(".\(ext)") {
      return truncated
    }
    let stem = (truncated as NSString).deletingPathExtension
    return "\(stem.isEmpty ? fallbackStem : stem).\(ext)"
  }
}
