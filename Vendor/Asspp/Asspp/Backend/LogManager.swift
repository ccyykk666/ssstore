//
//  LogManager.swift
//  Asspp
//
//  Created on 2026/2/20.
//

import Foundation
import Logging
import OSLog
import UpdateCore

final nonisolated class LogManager: Sendable {
    static let shared = LogManager()

    static let maxMessages = 2000
    static let didChange = Notification.Name("ssstore.logs.changed")

    private let messageQueue = DispatchQueue(label: "wiki.qaq.log")
    // Confined to messageQueue, so a single formatter instance is safe to reuse.
    private nonisolated(unsafe) let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private nonisolated(unsafe) var messages: [String] = []
    private nonisolated(unsafe) var revision: UInt64 = 0

    private nonisolated(unsafe) var journal: DiagnosticJournal?
    private let systemLog = Logger(subsystem: "dev.personal.ssstore", category: "diagnostics")

    private init() {
        messageQueue.async {
            let directory = URL.cachesDirectory.appendingPathComponent("ssstore-diagnostics", isDirectory: true)
            do { self.journal = try DiagnosticJournal(directory: directory) }
            catch { self.systemLog.error("Cannot open diagnostic journal") }
        }
    }

    func clear() throws {
        try messageQueue.sync { () throws -> Void in
            messages.removeAll()
            revision &+= 1
            try journal?.clear()
        }
    }

    func write(_ content: String) {
        let timestamp = Date()
        messageQueue.async {
            let safeContent = String(DiagnosticLog.redact(content).prefix(4096))
            let logMessage = "[\(self.timestampFormatter.string(from: timestamp))]\n\(safeContent)"
            if safeContent.hasPrefix("[error]") || safeContent.hasPrefix("[critical]") {
                self.systemLog.error("\(safeContent, privacy: .private)")
            } else {
                self.systemLog.debug("\(safeContent, privacy: .private)")
            }
            do { try self.journal?.append(logMessage) }
            catch { self.systemLog.error("Diagnostic journal write failed") }
            self.messages.append(logMessage)
            self.revision &+= 1
            // Cap retained history so a long-running session cannot grow memory
            // without bound.
            if self.messages.count > Self.maxMessages {
                self.messages.removeFirst(self.messages.count - Self.maxMessages)
            }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
        }
    }

    func getMessages(previous: Bool = false) -> [String] {
        messageQueue.sync { previous ? (journal?.lastSession ?? []) : messages }
    }

    func snapshot() -> (revision: UInt64, messages: [String]) {
        messageQueue.sync { (revision, messages) }
    }
}

struct LogManagerHandler: LogHandler {
    var logLevel: Logging.Logger.Level = .debug
    var metadata: Logging.Logger.Metadata = [:]
    let label: String

    subscript(metadataKey key: String) -> Logging.Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(
        level: Logging.Logger.Level,
        message: Logging.Logger.Message,
        metadata: Logging.Logger.Metadata?,
        source _: String,
        file: String,
        function _: String,
        line: UInt,
    ) {
        guard DiagnosticLog.shouldInclude(level: level.rawValue, label: label, message: message.description) else { return }
        let combined = self.metadata.merging(metadata ?? [:]) { _, value in value }
        let details = combined.keys.sorted().map { key in
            "\(key)=\(Self.describe(combined[key]!, key: key))"
        }.joined(separator: ", ")
        let origin = level >= .warning ? " [\((file as NSString).lastPathComponent)#\(line)]" : ""
        LogManager.shared.write("[\(level)] [\(label)]\(origin) \(message)" + (details.isEmpty ? "" : " | " + details))
    }

    private static func describe(_ value: Logging.Logger.MetadataValue, key: String) -> String {
        guard !DiagnosticLog.isSensitiveKey(key) else { return "<redacted>" }
        switch value {
        case .dictionary(let values):
            return "[" + values.keys.sorted().map { "\($0)=\(describe(values[$0]!, key: $0))" }.joined(separator: ", ") + "]"
        case .array(let values):
            return "[" + values.map { describe($0, key: key) }.joined(separator: ", ") + "]"
        default: return DiagnosticLog.redact(value.description)
        }
    }
}


