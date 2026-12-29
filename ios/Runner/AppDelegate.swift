import Flutter
import Photos
import UIKit
import UniformTypeIdentifiers
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let documents = DocumentPickerBridge()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CqutNativeChannels") else {
      return
    }
    let diagnostics = FlutterMethodChannel(name: "cqut/diagnostics", binaryMessenger: registrar.messenger())
    let diagnosticsQueue = DispatchQueue(label: "cqut.diagnostics", qos: .utility)
    diagnostics.setMethodCallHandler { call, result in
      diagnosticsQueue.async {
        do {
          let storage = ClientDiagnostics.shared
          let arguments = call.arguments as? [String: Any] ?? [:]
          let value: Any?
          switch call.method {
          case "init", "stats": value = try storage.stats()
          case "writeBatch": try storage.write(arguments["events"] as? [[String: Any]] ?? []); value = true
          case "write": try storage.write([arguments["event"] as? [String: Any] ?? [:]]); value = true
          case "snapshotFiles": value = try storage.snapshot()
          case "clear": value = try storage.clear()
          case "prune": try storage.prune(); value = nil
          case "deviceModel": value = ClientDiagnostics.deviceModel()
          default: DispatchQueue.main.async { result(FlutterMethodNotImplemented) }; return
          }
          DispatchQueue.main.async { result(value) }
        } catch {
          DispatchQueue.main.async { result(FlutterError(code: "DIAGNOSTIC_IO", message: error.localizedDescription, details: nil)) }
        }
      }
    }
    let documentsChannel = FlutterMethodChannel(
      name: "cqut/documents", binaryMessenger: registrar.messenger())
    documentsChannel.setMethodCallHandler { [weak self] call, result in
      DispatchQueue.main.async {
        self?.documents.handle(call, result: result)
      }
    }
    let donationChannel = FlutterMethodChannel(
      name: "cqut/donation", binaryMessenger: registrar.messenger())
    donationChannel.setMethodCallHandler { call, result in
      Self.saveDonationImage(call, result: result)
    }
    WidgetBridge.shared.register(messenger: registrar.messenger())
  }

  private static func saveDonationImage(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "saveImage" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let arguments = call.arguments as? [String: Any],
      let bytes = arguments["bytes"] as? FlutterStandardTypedData, !bytes.data.isEmpty,
      let fileName = arguments["fileName"] as? String, !fileName.isEmpty,
      (fileName as NSString).lastPathComponent == fileName
    else {
      result(FlutterError(code: "invalid_arguments", message: "图片或文件名无效", details: nil))
      return
    }

    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          result(FlutterError(code: "permission_denied", message: "没有保存图片到相册的权限", details: nil))
        }
        return
      }
      PHPhotoLibrary.shared().performChanges {
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = fileName
        let request = PHAssetCreationRequest.forAsset()
        request.addResource(with: .photo, data: bytes.data, options: options)
      } completionHandler: { success, error in
        DispatchQueue.main.async {
          if success {
            result(true)
          } else {
            result(FlutterError(code: "save_failed", message: error?.localizedDescription, details: nil))
          }
        }
      }
    }
  }

  override func application(
    _ app: UIApplication, open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if WidgetBridge.shared.receive(url) { return true }
    return super.application(app, open: url, options: options)
  }
}

private final class DocumentPickerBridge: NSObject, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private var pendingResult: FlutterResult?
  private var temporaryDirectory: URL?
  private var isImporting = false
  private var fontMaxBytes: Int?
  private var isCompletingSelection = false
  private var activePicker: UIDocumentPickerViewController?
  private var operationID = UUID()

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard ["createTextDocument", "openTextDocument", "exportFile", "pickCustomFont"].contains(call.method) else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard pendingResult == nil else {
      result(FlutterError(code: "document_busy", message: "已有文件选择操作正在进行", details: nil))
      return
    }
    guard let arguments = call.arguments as? [String: Any] else {
      result(FlutterError(code: "invalid_arguments", message: "缺少文件参数", details: nil))
      return
    }
    guard let presenter = activePresenter(), presenter.viewIfLoaded?.window != nil else {
      result(FlutterError(code: "document_unavailable", message: "无法显示文件选择器", details: nil))
      return
    }

    pendingResult = result
    operationID = UUID()
    isImporting = call.method == "openTextDocument" || call.method == "pickCustomFont"
    isCompletingSelection = false
    do {
      let picker: UIDocumentPickerViewController
      if call.method == "pickCustomFont" {
        guard let maxBytes = arguments["maxBytes"] as? Int, maxBytes > 0 else {
          finish(FlutterError(code: "invalid_arguments", message: "缺少字体文件大小上限", details: nil))
          return
        }
        fontMaxBytes = maxBytes
        let fontTypes = ["ttf", "otf"].compactMap { UTType(filenameExtension: $0) }
        picker = UIDocumentPickerViewController(
          forOpeningContentTypes: fontTypes.isEmpty ? [.font] : fontTypes, asCopy: false)
      } else if isImporting {
        let mimeType = arguments["mimeType"] as? String ?? "application/json"
        let contentType = UTType(mimeType: mimeType) ?? .text
        picker = UIDocumentPickerViewController(forOpeningContentTypes: [contentType], asCopy: false)
      } else {
        guard let fileName = arguments["fileName"] as? String,
          !fileName.isEmpty, (fileName as NSString).lastPathComponent == fileName
        else {
          finish(FlutterError(code: "invalid_arguments", message: "文件名无效", details: nil))
          return
        }
        let directory = FileManager.default.temporaryDirectory
          .appendingPathComponent("cqut-documents-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectory = directory
        let file = directory.appendingPathComponent(fileName)
        if call.method == "createTextDocument" {
          guard let content = arguments["content"] as? String else {
            finish(FlutterError(code: "invalid_arguments", message: "缺少文件内容", details: nil))
            return
          }
          try content.write(to: file, atomically: true, encoding: .utf8)
        } else {
          guard let path = arguments["path"] as? String, !path.isEmpty else {
            finish(FlutterError(code: "invalid_arguments", message: "缺少源文件路径", details: nil))
            return
          }
          try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: file)
        }
        picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
      }
      picker.delegate = self
      picker.allowsMultipleSelection = false
      picker.presentationController?.delegate = self
      activePicker = picker
      presenter.present(picker, animated: true)
    } catch {
      finish(FlutterError(code: "document_error", message: error.localizedDescription, details: nil))
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard controller === activePicker, !isCompletingSelection else { return }
    let operation = operationID
    guard let url = urls.first else {
      finish(nil, operation: operation)
      return
    }
    isCompletingSelection = true
    guard isImporting else {
      finish(url.absoluteString, operation: operation)
      return
    }
    let maxBytes = fontMaxBytes
    DispatchQueue.global(qos: .userInitiated).async {
      let accessing = url.startAccessingSecurityScopedResource()
      defer { if accessing { url.stopAccessingSecurityScopedResource() } }
      var coordinationError: NSError?
      var readResult: Any?
      NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
        do {
          if let maxBytes = maxBytes {
            readResult = try Self.readFont(readableURL, fileName: url.lastPathComponent, maxBytes: maxBytes)
          } else {
            readResult = try String(contentsOf: readableURL, encoding: .utf8)
          }
        } catch {
          readResult = FlutterError(code: "document_read_error", message: error.localizedDescription, details: nil)
        }
      }
      if let error = coordinationError {
        readResult = FlutterError(code: "document_read_error", message: error.localizedDescription, details: nil)
      }
      let value = readResult
      DispatchQueue.main.async {
        self.finish(value, operation: operation)
      }
    }
  }

  private static func readFont(_ url: URL, fileName: String, maxBytes: Int) throws -> Any {
    let fileExtension = (fileName as NSString).pathExtension.lowercased()
    guard fileExtension == "ttf" || fileExtension == "otf" else {
      return FlutterError(code: "font_type_unsupported", message: "请选择 TTF 或 OTF 字体文件", details: nil)
    }

    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var bytes = Data()
    while let chunk = try file.read(upToCount: min(65536, maxBytes - bytes.count + 1)), !chunk.isEmpty {
      guard chunk.count <= maxBytes - bytes.count else {
        return FlutterError(
          code: "font_too_large", message: "字体文件不能超过 \(maxBytes / (1024 * 1024)) MB", details: nil)
      }
      bytes.append(chunk)
    }
    return ["fileName": fileName, "bytes": FlutterStandardTypedData(bytes: bytes)]
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard controller === activePicker, !isCompletingSelection else { return }
    let operation = operationID
    finish(nil, operation: operation)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    guard presentationController.presentedViewController === activePicker, !isCompletingSelection else { return }
    finish(nil)
  }

  private func finish(_ value: Any?, operation: UUID? = nil) {
    if let operation = operation, operation != operationID { return }
    let result = pendingResult
    pendingResult = nil
    activePicker = nil
    fontMaxBytes = nil
    if let directory = temporaryDirectory {
      try? FileManager.default.removeItem(at: directory)
    }
    temporaryDirectory = nil
    result?(value)
  }

  private func activePresenter() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive }
    var controller = scene?.windows.first { $0.isKeyWindow }?.rootViewController
    while let presented = controller?.presentedViewController { controller = presented }
    guard !(controller is UIDocumentPickerViewController),
      controller?.isBeingDismissed == false,
      controller?.isBeingPresented == false
    else { return nil }
    return controller
  }
}
