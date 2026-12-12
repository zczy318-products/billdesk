import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Native iOS Share Extension for Qingzhang (Billdesk).
/// Processes shared PDF and image attachments sequentially under tight memory
/// bounds, prefers loadFileRepresentation with in-callback copying, writes
/// atomic copies into the App Group inbox, and gives clear return guidance
/// using only supported Apple extension APIs.
final class ShareViewController: UIViewController {
  private static let appGroupId = "group.com.billdesk.billdeskMobile"
  private static let maxFileBytes = 20 * 1024 * 1024
  private static let maxAttachmentCount = 20
  private static let maxTranscodePixelSize = 4096

  private let cardView = UIView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let statusStack = UIStackView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let hintLabel = UILabel()
  private let doneButton = UIButton(type: .system)

  private var didStartImport = false

  override func viewDidLoad() {
    super.viewDidLoad()
    setupUI()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if !didStartImport {
      didStartImport = true
      processIncomingItems()
    }
  }

  private func setupUI() {
    view.backgroundColor = UIColor.black.withAlphaComponent(0.36)

    // Kerf Ledger palette: parchment surface, charcoal ink, ledger green accent.
    let parchment = UIColor(red: 245 / 255, green: 241 / 255, blue: 232 / 255, alpha: 1)
    let hairline = UIColor(red: 217 / 255, green: 210 / 255, blue: 196 / 255, alpha: 1)
    let ink = UIColor(red: 30 / 255, green: 31 / 255, blue: 28 / 255, alpha: 1)
    let muted = UIColor(red: 92 / 255, green: 93 / 255, blue: 86 / 255, alpha: 1)
    let green = UIColor(red: 52 / 255, green: 87 / 255, blue: 70 / 255, alpha: 1)

    cardView.backgroundColor = parchment
    cardView.layer.cornerRadius = 18
    cardView.layer.borderWidth = 1
    cardView.layer.borderColor = hairline.cgColor
    cardView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(cardView)

    titleLabel.text = "青账 · 收票"
    titleLabel.font = .systemFont(ofSize: 19, weight: .bold)
    titleLabel.textColor = ink

    subtitleLabel.text = "正在安全复制单据到青账收件箱…"
    subtitleLabel.font = .systemFont(ofSize: 14, weight: .regular)
    subtitleLabel.textColor = muted
    subtitleLabel.numberOfLines = 0

    statusStack.axis = .vertical
    statusStack.spacing = 6

    spinner.color = green
    spinner.startAnimating()

    hintLabel.text = ""
    hintLabel.font = .systemFont(ofSize: 13, weight: .regular)
    hintLabel.textColor = muted
    hintLabel.numberOfLines = 0
    hintLabel.isHidden = true

    var config = UIButton.Configuration.filled()
    config.title = "完成"
    config.baseBackgroundColor = green
    config.baseForegroundColor = .white
    config.cornerStyle = .medium
    config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
    doneButton.configuration = config
    doneButton.isEnabled = false
    doneButton.addTarget(self, action: #selector(finishExtension), for: .touchUpInside)

    let rootStack = UIStackView(arrangedSubviews: [
      titleLabel,
      subtitleLabel,
      spinner,
      statusStack,
      hintLabel,
      doneButton,
    ])
    rootStack.axis = .vertical
    rootStack.spacing = 12
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    cardView.addSubview(rootStack)

    NSLayoutConstraint.activate([
      cardView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
      cardView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      cardView.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
      rootStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 20),
      rootStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -20),
      rootStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 20),
      rootStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -20),
    ])
  }

  @objc private func finishExtension() {
    extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
  }

  private func processIncomingItems() {
    guard let container = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: Self.appGroupId
    ) else {
      presentResult(savedNames: [], errors: ["未找到青账共享收件箱（App Group 不可用）"])
      return
    }

    let inboxDir = container.appendingPathComponent("SharedInbox", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      var mutableInbox = inboxDir
      try mutableInbox.setResourceValues(values)
    } catch {
      presentResult(savedNames: [], errors: ["无法准备共享收件箱：\(error.localizedDescription)"])
      return
    }

    let extensionItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
    var providers: [NSItemProvider] = []
    for item in extensionItems {
      if let attachments = item.attachments {
        providers.append(contentsOf: attachments)
      }
    }

    if providers.isEmpty {
      presentResult(savedNames: [], errors: ["没有可导入的 PDF 或图片附件"])
      return
    }

    var errors: [String] = []
    if providers.count > Self.maxAttachmentCount {
      let overflow = providers.count - Self.maxAttachmentCount
      providers = Array(providers.prefix(Self.maxAttachmentCount))
      errors.append("单次最多接收 \(Self.maxAttachmentCount) 份单据，已跳过其余 \(overflow) 份")
    }

    // Process attachments strictly sequentially to stay well inside iOS Share Extension memory limits.
    processNextProvider(
      providers: providers,
      index: 0,
      inboxDir: inboxDir,
      savedNames: [],
      errors: errors
    )
  }

  private struct ShareError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  private func processNextProvider(
    providers: [NSItemProvider],
    index: Int,
    inboxDir: URL,
    savedNames: [String],
    errors: [String]
  ) {
    if index >= providers.count {
      DispatchQueue.main.async {
        self.presentResult(savedNames: savedNames, errors: errors)
      }
      return
    }

    DispatchQueue.main.async {
      self.subtitleLabel.text = "正在复制第 \(index + 1) / \(providers.count) 份单据…"
    }

    let provider = providers[index]
    loadAndStageSequentially(provider: provider, index: index, inboxDir: inboxDir) { result in
      var nextSaved = savedNames
      var nextErrors = errors
      switch result {
      case .success(let name):
        nextSaved.append(name)
      case .failure(let error):
        nextErrors.append(error.localizedDescription)
      }
      self.processNextProvider(
        providers: providers,
        index: index + 1,
        inboxDir: inboxDir,
        savedNames: nextSaved,
        errors: nextErrors
      )
    }
  }

  private func preferredTypeIdentifier(for provider: NSItemProvider) -> String? {
    if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
      return UTType.pdf.identifier
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.jpeg.identifier) {
      return UTType.jpeg.identifier
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) {
      return UTType.png.identifier
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.webP.identifier) {
      return UTType.webP.identifier
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
      return UTType.image.identifier
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      return UTType.fileURL.identifier
    }
    return nil
  }

  private func loadAndStageSequentially(
    provider: NSItemProvider,
    index: Int,
    inboxDir: URL,
    completion: @escaping (Result<String, ShareError>) -> Void
  ) {
    guard let preferredType = preferredTypeIdentifier(for: provider) else {
      completion(.failure(ShareError(message: "第 \(index + 1) 项不是 PDF 或图片")))
      return
    }

    // Prefer loadFileRepresentation so files are copied synchronously on disk
    // without loading full-resolution assets into RAM.
    if preferredType != UTType.fileURL.identifier {
      provider.loadFileRepresentation(forTypeIdentifier: preferredType) { fileURL, error in
        if let fileURL = fileURL {
          let outcome: Result<String, ShareError> = autoreleasepool {
            self.stageFileOnDisk(
              fileURL,
              suggestedName: provider.suggestedName,
              index: index,
              inboxDir: inboxDir
            )
          }
          completion(outcome)
          return
        }
        // Fallback when a host app only supplies in-memory item data.
        self.loadItemFallback(
          provider: provider,
          typeIdentifier: preferredType,
          index: index,
          inboxDir: inboxDir,
          initialError: error,
          completion: completion
        )
      }
      return
    }

    loadItemFallback(
      provider: provider,
      typeIdentifier: preferredType,
      index: index,
      inboxDir: inboxDir,
      initialError: nil,
      completion: completion
    )
  }

  private func loadItemFallback(
    provider: NSItemProvider,
    typeIdentifier: String,
    index: Int,
    inboxDir: URL,
    initialError: Error?,
    completion: @escaping (Result<String, ShareError>) -> Void
  ) {
    provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
      let outcome: Result<String, ShareError> = autoreleasepool {
        if let url = item as? URL {
          return self.stageFileOnDisk(
            url,
            suggestedName: provider.suggestedName,
            index: index,
            inboxDir: inboxDir
          )
        }
        if let data = item as? Data {
          return self.stageMemoryData(
            data,
            suggestedName: provider.suggestedName,
            index: index,
            inboxDir: inboxDir
          )
        }
        if let image = item as? UIImage {
          guard let jpeg = image.jpegData(compressionQuality: 0.88) else {
            return .failure(ShareError(message: "第 \(index + 1) 项图片编码失败"))
          }
          return self.stageMemoryData(
            jpeg,
            suggestedName: provider.suggestedName ?? "共享图片-\(index + 1).jpg",
            index: index,
            inboxDir: inboxDir
          )
        }
        let reason = error?.localizedDescription ?? initialError?.localizedDescription ?? "格式不受支持"
        return .failure(ShareError(message: "读取第 \(index + 1) 项失败：\(reason)"))
      }
      completion(outcome)
    }
  }

  private func stageFileOnDisk(
    _ sourceURL: URL,
    suggestedName: String?,
    index: Int,
    inboxDir: URL
  ) -> Result<String, ShareError> {
    let accessed = sourceURL.startAccessingSecurityScopedResource()
    defer {
      if accessed { sourceURL.stopAccessingSecurityScopedResource() }
    }

    let fm = FileManager.default
    let displayName = !sourceURL.lastPathComponent.isEmpty
      ? sourceURL.lastPathComponent
      : (suggestedName ?? "单据-\(index + 1)")

    guard let attrs = try? fm.attributesOfItem(atPath: sourceURL.path),
          let sizeNumber = attrs[.size] as? NSNumber else {
      return .failure(ShareError(message: "无法读取 \(displayName)"))
    }
    let fileSize = sizeNumber.intValue
    if fileSize <= 0 {
      return .failure(ShareError(message: "\(displayName) 为空文件"))
    }
    if fileSize > Self.maxFileBytes {
      return .failure(ShareError(message: "\(displayName) 超过 20 MB 限制"))
    }

    guard let header = Self.readHeaderBytes(from: sourceURL, count: 16) else {
      return .failure(ShareError(message: "读取 \(displayName) 失败"))
    }

    let id = UUID().uuidString.lowercased()
    let itemDir = inboxDir.appendingPathComponent(id, isDirectory: true)
    do {
      try fm.createDirectory(at: itemDir, withIntermediateDirectories: true)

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
        try fm.copyItem(at: sourceURL, to: tempURL)
        try fm.moveItem(at: tempURL, to: payloadURL)
        finalSize = fileSize
      } else {
        // Bounded ImageIO transcode (e.g. HEIC -> JPEG) without full-resolution UIImage decoding.
        finalKind = "image/jpeg"
        finalExt = "jpg"
        payloadName = "payload.jpg"
        let payloadURL = itemDir.appendingPathComponent(payloadName)
        let tempURL = itemDir.appendingPathComponent(".payload.jpg.tmp")
        guard let encodedSize = Self.transcodeImageFileToJPEG(
          sourceURL: sourceURL,
          destinationURL: tempURL,
          maxPixelSize: Self.maxTranscodePixelSize
        ) else {
          try? fm.removeItem(at: itemDir)
          return .failure(ShareError(message: "\(displayName) 不是支持的 PDF 或图片格式"))
        }
        if encodedSize > Self.maxFileBytes {
          try? fm.removeItem(at: itemDir)
          return .failure(ShareError(message: "\(displayName) 转换后超过 20 MB 限制"))
        }
        try fm.moveItem(at: tempURL, to: payloadURL)
        finalSize = encodedSize
      }

      let cleanName = Self.sanitizeFilename(displayName, fallbackStem: "共享单据-\(index + 1)", ext: finalExt)
      try Self.writeMetadata(
        id: id,
        name: cleanName,
        kind: finalKind,
        source: "share_extension",
        size: finalSize,
        file: payloadName,
        in: itemDir
      )
      return .success(cleanName)
    } catch {
      try? fm.removeItem(at: itemDir)
      return .failure(ShareError(message: "写入收件箱失败：\(error.localizedDescription)"))
    }
  }

  private func stageMemoryData(
    _ data: Data,
    suggestedName: String?,
    index: Int,
    inboxDir: URL
  ) -> Result<String, ShareError> {
    let fm = FileManager.default
    let tempURL = fm.temporaryDirectory.appendingPathComponent("billdesk-share-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: tempURL) }
    do {
      try data.write(to: tempURL, options: [.atomic])
      return stageFileOnDisk(tempURL, suggestedName: suggestedName, index: index, inboxDir: inboxDir)
    } catch {
      return .failure(ShareError(message: "缓存第 \(index + 1) 项失败：\(error.localizedDescription)"))
    }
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

  /// Downscales and encodes non-JPEG/PNG/WebP images (such as HEIC photos) directly via ImageIO
  /// using bounded memory instead of decoding a full-resolution UIImage bitmap.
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

  private static func writeMetadata(
    id: String,
    name: String,
    kind: String,
    source: String,
    size: Int,
    file: String,
    in itemDir: URL
  ) throws {
    let formatter = ISO8601DateFormatter()
    let metadata: [String: Any] = [
      "id": id,
      "name": name,
      "kind": kind,
      "source": source,
      "createdAt": formatter.string(from: Date()),
      "size": size,
      "file": file,
    ]
    let metaBytes = try JSONSerialization.data(withJSONObject: metadata, options: [])
    // Write meta.json last and atomically so the host app only reads complete entries.
    try metaBytes.write(to: itemDir.appendingPathComponent("meta.json"), options: [.atomic])
  }

  private static func sanitizeFilename(_ raw: String?, fallbackStem: String, ext: String) -> String {
    let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let base = URL(fileURLWithPath: trimmed.isEmpty ? fallbackStem : trimmed).lastPathComponent
    let cleaned = base.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    let truncated = String(cleaned.prefix(160))
    if truncated.lowercased().hasSuffix(".\(ext)") {
      return truncated
    }
    let stem = (truncated as NSString).deletingPathExtension
    return "\(stem.isEmpty ? fallbackStem : stem).\(ext)"
  }

  private func presentResult(savedNames: [String], errors: [String]) {
    spinner.stopAnimating()
    spinner.isHidden = true
    doneButton.isEnabled = true

    statusStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

    if !savedNames.isEmpty {
      subtitleLabel.text = "已保存 \(savedNames.count) 份单据到青账收件箱"
      for name in savedNames.prefix(5) {
        statusStack.addArrangedSubview(makeRowLabel("• \(name)", isError: false))
      }
      if savedNames.count > 5 {
        statusStack.addArrangedSubview(makeRowLabel("• 以及其余 \(savedNames.count - 5) 份单据", isError: false))
      }
      hintLabel.text = "请点击「完成」后打开「青账」App，单据将在收件箱自动识别并在已配对时同步到工作台。"
      hintLabel.isHidden = false
    } else {
      subtitleLabel.text = "未能导入所选内容"
      hintLabel.text = "仅支持 20 MB 以内的 PDF、PNG、JPG、WebP 或常见手机照片。"
      hintLabel.isHidden = false
    }

    for err in errors.prefix(3) {
      statusStack.addArrangedSubview(makeRowLabel("注意：\(err)", isError: true))
    }
  }

  private func makeRowLabel(_ text: String, isError: Bool) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = .systemFont(ofSize: 13, weight: isError ? .medium : .regular)
    label.textColor = isError
      ? UIColor(red: 158 / 255, green: 58 / 255, blue: 43 / 255, alpha: 1)
      : UIColor(red: 30 / 255, green: 31 / 255, blue: 28 / 255, alpha: 1)
    label.numberOfLines = 2
    return label
  }
}
