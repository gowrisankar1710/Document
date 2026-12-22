import Flutter
import UIKit

/// Copies files handed over by other apps and passes their paths to Flutter.
final class IncomingFiles {
  static let shared = IncomingFiles()

  private var pending: [String] = []
  private var channel: FlutterMethodChannel?

  func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.gc100.document/incoming", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "take" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(self.pending)
      self.pending.removeAll()
    }
    self.channel = channel
  }

  func receive(_ contexts: Set<UIOpenURLContext>) {
    let urls = contexts.map(\.url).filter(\.isFileURL)
    guard !urls.isEmpty else { return }
    pending += urls.compactMap(copy)
    channel?.invokeMethod("ready", arguments: nil)
  }

  private func copy(_ url: URL) -> String? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let files = FileManager.default
    let folder = files.temporaryDirectory
      .appendingPathComponent("incoming", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
      try files.createDirectory(at: folder, withIntermediateDirectories: true)
      let target = folder.appendingPathComponent(url.lastPathComponent)
      try files.copyItem(at: url, to: target)
      return target.path
    } catch {
      return nil
    }
  }
}
