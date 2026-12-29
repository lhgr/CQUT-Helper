import Foundation
import Darwin

/// Shared by the app and widget extension. All file mutations hold the same lock.
final class ClientDiagnostics {
  static let shared = ClientDiagnostics()
  private let manager = FileManager.default
  private let segmentBytes = 256 * 1024
  private let totalBytes = 20 * 1024 * 1024
  private let retention: TimeInterval = 7 * 24 * 60 * 60
  private let queue = NSLock()
  private var nextPrune = Date.distantPast
  private var earliest: [String: (size: Int, date: Date)] = [:]
  private enum Failure: Error { case unavailable, invalidEvent }
  private func root() throws -> URL {
    try WidgetSnapshotStore.container().appendingPathComponent("diagnostics", isDirectory: true)
  }
  private func locked<T>(_ action: () throws -> T) throws -> T {
    queue.lock()
    defer { queue.unlock() }
    let directory = try root()
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let fd = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { throw Failure.unavailable }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw Failure.unavailable }
    defer { flock(fd, LOCK_UN) }
    return try action()
  }
  private func files() throws -> [URL] {
    try manager.contentsOfDirectory(at: root(), includingPropertiesForKeys: [.fileSizeKey])
      .filter { $0.lastPathComponent.range(of: #"^segment-[0-9]{20}\.jsonl$"#, options: .regularExpression) != nil }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }
  private func size(_ file: URL) throws -> Int {
    try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
  }
  private func id(_ file: URL) -> Int64 {
    Int64(file.deletingPathExtension().lastPathComponent.dropFirst(8)) ?? 0
  }
  private func date(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
  }
  private func pruneLocked() throws {
    let now = Date()
    let cutoff = now.addingTimeInterval(-retention)
    let snapshots = try WidgetSnapshotStore.container().appendingPathComponent("diagnostic-snapshots", isDirectory: true)
    if let entries = try? manager.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: [.contentModificationDateKey]) {
      for entry in entries {
        if let modified = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
          modified < now.addingTimeInterval(-24 * 60 * 60) { try? manager.removeItem(at: entry) }
      }
    }
    var retained: [URL] = []
    var total = 0
    for file in try files() {
      let length = try size(file)
      let cached = earliest[file.path]
      if cached == nil || cached!.size != length || cached!.date < cutoff {
        let data = try Data(contentsOf: file)
        let lines = data.split(separator: 10)
        let kept = lines.filter { line in
          guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
            let ts = (row["ts"] ?? row["timestamp"]) as? String, let at = date(ts) else { return false }
          return at >= cutoff
        }
        if kept.isEmpty { try manager.removeItem(at: file); continue }
        if kept.count != lines.count {
          var output = Data()
          for line in kept { output.append(contentsOf: line); output.append(10) }
          try output.write(to: file, options: .atomic)
        }
        let minimum = kept.compactMap { line -> Date? in
          guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
            let ts = (row["ts"] ?? row["timestamp"]) as? String else { return nil }
          return date(ts)
        }.min()
        if let minimum = minimum { earliest[file.path] = (try size(file), minimum) }
      }
      retained.append(file)
      total += try size(file)
    }
    for file in retained where total > totalBytes {
      total -= try size(file)
      try manager.removeItem(at: file)
    }
    nextPrune = now.addingTimeInterval(60)
  }
  func write(_ events: [[String: Any]]) throws {
    try locked {
      let now = Date()
      if now >= nextPrune { try pruneLocked() }
      var segments = try files()
      var total = try segments.reduce(0) { try $0 + size($1) }
      var current = segments.last
      var length = try current.map { try size($0) } ?? 0
      if let file = current, earliest[file.path]?.size != length { earliest.removeValue(forKey: file.path) }
      var last = current.map { id($0) } ?? 0
      var buffer = Data()
      func drain() throws {
        guard !buffer.isEmpty, let file = current else { return }
        if !manager.fileExists(atPath: file.path) { manager.createFile(atPath: file.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
      }
      for event in events {
        guard let ts = (event["ts"] ?? event["timestamp"]) as? String, let at = date(ts), at >= now.addingTimeInterval(-retention) else { continue }
        var data = try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
        data.append(10)
        guard data.count <= 16 * 1024 else { continue }
        if current == nil || length + data.count > segmentBytes {
          try drain()
          last = max(Int64(now.timeIntervalSince1970 * 1_000_000), last + 1)
          current = try root().appendingPathComponent(String(format: "segment-%020lld.jsonl", last))
          segments.append(current!)
          length = 0
        }
        while total + data.count > totalBytes, let oldest = segments.first, oldest != current {
          total -= try size(oldest)
          try manager.removeItem(at: oldest)
          segments.removeFirst()
        }
        buffer.append(data)
        if let file = current {
          if let old = earliest[file.path]?.date {
            earliest[file.path] = (length + data.count, min(old, at))
          } else if length == 0 {
            earliest[file.path] = (data.count, at)
          }
        }
        length += data.count
        total += data.count
      }
      try drain()
    }
  }
  func snapshot() throws -> String {
    try locked {
      try pruneLocked()
      let directory = try WidgetSnapshotStore.container().appendingPathComponent("diagnostic-snapshots/\(UUID().uuidString)", isDirectory: true)
      try manager.createDirectory(at: directory, withIntermediateDirectories: true)
      do {
        for file in try files() { try manager.copyItem(at: file, to: directory.appendingPathComponent(file.lastPathComponent)) }
        return directory.path
      } catch { try? manager.removeItem(at: directory); throw error }
    }
  }
  func stats() throws -> [String: Any] {
    try locked { let segments = try files(); return ["path": try root().path, "files": segments.count, "bytes": try segments.reduce(0) { try $0 + size($1) }] }
  }
  func clear() throws -> Int {
    try locked { let segments = try files(); for file in segments { try manager.removeItem(at: file) }; return segments.count }
  }
  func prune() throws { try locked { try pruneLocked() } }
  func step(_ name: String, outcome: String, operationId: String?, stepId: String? = nil, attempt: Int? = nil, reason: String? = nil) {
    let formatter = ISO8601DateFormatter()
    var fields: [String: Any] = ["outcome": outcome, "branch": true]
    if let reason = reason { fields["reason"] = reason }
    var event: [String: Any] = ["v": 6, "ts": formatter.string(from: Date()), "eventId": UUID().uuidString,
      "source": "native", "level": outcome == "failed" ? "error" : "info", "kind": "step", "name": name, "fields": fields]
    if let operationId = operationId { event["operationId"] = operationId }
    if let stepId = stepId { event["stepId"] = "\(stepId).native" }
    if let attempt = attempt { event["attempt"] = attempt }
    try? write([event])
  }
  static func deviceModel() -> String {
    var info = utsname()
    uname(&info)
    return withUnsafePointer(to: &info.machine) { pointer in
      pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
    }
  }
}
