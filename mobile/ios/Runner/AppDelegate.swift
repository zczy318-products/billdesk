import CoreImage
import Flutter
import UIKit
import ImageIO
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      let support = try FileManager.default.url(for: .applicationSupportDirectory,
        in: .userDomainMask, appropriateFor: nil, create: true)
      var ledger = support.appendingPathComponent("billdesk", isDirectory: true)
      try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
      var settings = URLResourceValues()
      settings.isExcludedFromBackup = true
      try ledger.setResourceValues(settings)
    } catch {
      NSLog("Billdesk storage setup failed: %@", error.localizedDescription)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if url.isFileURL {
      IncomingIntakeManager.shared.stageOpenInURLs([url])
      return true
    }
    return super.application(app, open: url, options: options)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let intakeRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "BilldeskIntake") {
      let intakeChannel = FlutterMethodChannel(
        name: "billdesk/intake",
        binaryMessenger: intakeRegistrar.messenger()
      )
      IncomingIntakeManager.shared.attach(channel: intakeChannel)
    }
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BilldeskVision") else { return }
    let channel = FlutterMethodChannel(name: "billdesk/vision", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, reply in
      guard ["recognize", "readQrCodes"].contains(call.method), let path = call.arguments as? String else {
        reply(FlutterMethodNotImplemented)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let url = URL(fileURLWithPath: path)
          if call.method == "readQrCodes" {
            // A still QR can be decoded without a camera or Vision GPU support.
            let context = CIContext(options: [.useSoftwareRenderer: true])
            guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
                  let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: context,
                                            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else {
              throw CocoaError(.fileReadCorruptFile)
            }
            let links = detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
            DispatchQueue.main.async { reply(links) }
            return
          }
          guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw CocoaError(.fileReadCorruptFile)
          }
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
          let raw = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
          let request = VNRecognizeTextRequest()
          request.recognitionLevel = .accurate
          request.recognitionLanguages = ["zh-Hans", "en-US"]
          let handler = VNImageRequestHandler(url: url, orientation: CGImagePropertyOrientation(rawValue: raw) ?? .up)
          try handler.perform([request])
          let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
          DispatchQueue.main.async { reply(lines.joined(separator: "\n")) }
        } catch {
          DispatchQueue.main.async {
            let code = call.method == "readQrCodes" ? "QR_READ_FAILED" : "OCR_FAILED"
            reply(FlutterError(code: code, message: error.localizedDescription, details: nil))
          }
        }
      }
    }
  }
}
