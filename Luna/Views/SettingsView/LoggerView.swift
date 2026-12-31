//
//  LoggerView.swift
//  Sora
//
//  Created by Francesco on 10/08/25.
//

import SwiftUI

struct LogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let message: String
    let type: String

    var typeColor: Color {
        switch type.lowercased() {
        case "error":
            return .red
        case "warning":
            return .orange
        case "stream":
            return .blue
        case "servicemanager":
            return .purple
        case "matching":
            return .teal
        case "mpv":
            return .indigo
        case "performance":
            return .cyan
        case "debug":
            return .gray
        default:
            return .white
        }
    }

    var typeIcon: String {
        switch type.lowercased() {
        case "error":
            return "exclamationmark.triangle.fill"
        case "warning":
            return "exclamationmark.triangle"
        case "stream":
            return "play.circle"
        case "servicemanager":
            return "gear.circle"
        case "matching":
            return "point.3.connected.trianglepath.dotted"
        case "mpv":
            return "play.tv"
        case "performance":
            return "gauge.with.dots.needle.67percent"
        case "debug":
            return "ladybug"
        default:
            return "info.circle"
        }
    }
}


extension LogEntry {
    enum Level { case info, warn, error }
    var level: Level {
        let t = type.lowercased(), m = message.lowercased()
        if t.contains("error") || t.contains("crash") || m.contains(" error") || m.hasPrefix("error") || m.contains("failed") { return .error }
        if t.contains("warn") || m.contains("warning") || m.contains("delayed") || m.contains("retry") { return .warn }
        return .info
    }
    var levelLabel: String { level == .error ? "ERROR" : level == .warn ? "WARN" : "INFO" }
    var levelColor: Color { level == .error ? Color(red:1,green:0.45,blue:0.42) : level == .warn ? Color(red:1,green:0.85,blue:0.35) : Color(red:0.55,green:0.78,blue:1) }
}

struct LogGlassContainer<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(.vertical, 8)
            .background(LunaLiquidGlassSurface(shape: RoundedRectangle(cornerRadius: 24, style: .continuous), tint: Color(red:0.07,green:0.08,blue:0.20).opacity(0.42), realGlass: true))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
    }
}

struct LoggerView: View {
    @StateObject private var loggerManager = LoggerManager.shared
    @State private var searchText = ""
    @State private var selectedCategory = "All"
    @AppStorage("loggerEnabled", store: .standard) private var isLoggerEnabled = true
    #if !os(tvOS)
    @State private var exportItem: ExportItem?
    #endif
    @State private var exportErrorMessage: String?

    private var filteredLogs: [LogEntry] {
        guard isLoggerEnabled else { return [] }
        var logs = loggerManager.logs

        if selectedCategory != "All" {
            logs = logs.filter { $0.type == selectedCategory }
        }

        if !searchText.isEmpty {
            logs = logs.filter {
                $0.message.localizedCaseInsensitiveContains(searchText) ||
                $0.type.localizedCaseInsensitiveContains(searchText)
            }
        }

        return logs.sorted { $0.timestamp > $1.timestamp }
    }

    private var availableCategories: [String] {
        guard isLoggerEnabled else { return ["All"] }
        let categories = Set(loggerManager.logs.map { $0.type }).sorted()
        return ["All"] + categories
    }

    var body: some View {
        let visibleLogs = filteredLogs
        let categories = availableCategories

        ScrollView {
            VStack(spacing: 20) {
                LunaScrollingPageHeading(NSLocalizedString("Logs", comment: ""))
                GlassSection {
                    GlassDetailRow(icon: "waveform", iconColor: .green, title: "Enable Logger") {
                        Toggle("", isOn: $isLoggerEnabled)
                            .labelsHidden()
                            .onChange(of: isLoggerEnabled) { enabled in
                                if !enabled {
                                    loggerManager.discardVisibleLogs()
                                    // Old entries must not resurrect on
                                    // re-enable/export: clear memory+disk.
                                    Task { await Logger.shared.clearLogsAsync() }
                                }
                            }
                    }

                    GlassDivider(leadingInset: 16)

                    GlassDetailRow(icon: "line.3.horizontal.decrease.circle", iconColor: .blue, title: "Category") {
                        Menu {
                            ForEach(categories, id: \.self) { category in
                                Button {
                                    selectedCategory = category
                                } label: {
                                    if selectedCategory == category {
                                        Label(category, systemImage: "checkmark")
                                    } else {
                                        Text(category)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(selectedCategory)
                                    .font(.subheadline)
                                    .foregroundColor(.white.opacity(0.6))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white.opacity(0.4))
                            }
                        }
                    }
                }

#if os(tvOS)

                HStack {
                    Button(role: .destructive) {
                        loggerManager.clearLogs()
                    } label: {
                        Label("Clear All Logs", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .disabled(loggerManager.logs.isEmpty)
                    .accessibilityIdentifier("tv.settings.logger.clear")

                    Spacer()
                }
                .padding(.horizontal, 60)
#endif

                if visibleLogs.isEmpty {
                    LunaEmptyState(
                        icon: "doc.text",
                        title: "No logs found",
                        message: "Logs will appear here as the app records activity."
                    )
                    .padding(.top, 32)
                } else {
                    LogGlassContainer {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(visibleLogs.enumerated()), id: \.element.id) { index, log in
                                LogEntryRow(log: log)
                                    .id(log.id)

                                if index < visibleLogs.count - 1 {
                                    GlassDivider(leadingInset: 16)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, 16)
            .padding(.bottom, 32)
            .background(LunaScrollTracker())
        }
        .lunaPageTitle(NSLocalizedString("Logs", comment: ""))
        .lunaHideScrollIndicators()
        .background(SettingsGradientBackground().ignoresSafeArea())
        .lunaDarkToolbar()
#if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .lunaTrailing) {
                Menu {
                    Button(action: {
                        Task {
                            do {
                                let exportCategory = selectedCategory == "All" ? nil : selectedCategory
                                let url = try await Logger.shared.exportLogsToTempFile(category: exportCategory)
                                exportItem = ExportItem(url: url)
                            } catch {
                                exportErrorMessage = "Failed to export logs."
                            }
                        }
                    }) {
                        Label("Export Logs", systemImage: "square.and.arrow.up")
                    }
                    Button(action: {
                        loggerManager.clearLogs()
                    }) {
                        Label("Clear All Logs", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
            .lunaHideSharedToolbarBackground()
        }
#else
        .accessibilityIdentifier("tv.settings.logger.screen")
#endif
        .alert("Export Failed", isPresented: Binding(
            get: { exportErrorMessage != nil },
            set: { _ in exportErrorMessage = nil }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportErrorMessage ?? "")
        }
    #if !os(tvOS)
        .sheet(item: $exportItem) { item in
            ActivityView(items: [item.url])
        }
    #endif
    }
}

#if !os(tvOS)
struct ExportItem: Identifiable {
    let id = UUID()
    let url: URL
}

#if canImport(UIKit)
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
#endif

struct LogEntryRow: View {
    let log: LogEntry
    #if !os(tvOS)
    @State private var isExpanded = false
    #endif
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            if log.level == .info {
                Image(systemName: "info.circle").font(.system(size: 11)).foregroundColor(log.levelColor).padding(.top, 2)
            }
            (Text(DateFormatter.logTimeFormatter.string(from: log.timestamp) + " ").foregroundColor(log.level == .info ? Color(red:0.65,green:0.82,blue:1) : log.levelColor)
             + Text("[\(log.levelLabel)] ").foregroundColor(log.levelColor).bold()
             + Text("[\(log.type)] ").foregroundColor(log.level == .info ? Color(red:0.65,green:0.82,blue:1) : log.levelColor.opacity(0.9))
             + Text(log.message).foregroundColor(log.level == .info ? Color(red:0.86,green:0.92,blue:1) : log.levelColor.opacity(0.95)))
                .font(.system(size: 13, design: .monospaced))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            #if os(tvOS)
                .lineLimit(nil)
            #else
                .lineLimit(isExpanded ? nil : 4)
            #endif
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(log.level == .info ? Color.clear : log.levelColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            if log.level != .info {
                RoundedRectangle(cornerRadius: 10).strokeBorder(log.levelColor.opacity(0.55), lineWidth: 0.8)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 2)
        .contentShape(Rectangle())
        #if os(tvOS)
        .focusable()
        #else
        .onTapGesture { if log.message.count > 100 { withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() } } }
        .contextMenu { Button { ProviderExternalApplication.copy(log.message) } label: { Label("Copy Log Message", systemImage: "doc.on.doc") } }
        #endif
    }
}

class LoggerManager: ObservableObject {
    static let shared = LoggerManager()
    private static let logLineRegex = try! NSRegularExpression(
        pattern: #"\[([^\]]+)\] \[([^\]]+)\] (.+)"#,
        options: []
    )

    @Published var logs: [LogEntry] = []
    private let maxLogs = 1000
    private var pendingLogEntries: [LogEntry] = []
    private var logFlushScheduled = false

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLogNotification),
            name: NSNotification.Name("LoggerNotification"),
            object: nil
        )

        DispatchQueue.main.async {
            self.loadExistingLogs()
        }
    }

    @MainActor
    private func loadExistingLogs() {
        Task { @MainActor in
            let existingLogsString = await Logger.shared.getLogsAsync()
            if !existingLogsString.isEmpty {
                let logEntries = await Task.detached(priority: .utility) {
                    Self.parseLogsString(existingLogsString)
                }.value
                self.logs = logEntries
            }
        }
    }

    private static func parseLogsString(_ logsString: String) -> [LogEntry] {
        let logSections = logsString.components(separatedBy: "\n----\n")
        var parsedLogs: [LogEntry] = []

        let dateFormatter = AppCalendar.dateFormatter()
        dateFormatter.dateFormat = "dd-MM HH:mm:ss"

        for section in logSections {
            guard !section.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            if let match = logLineRegex.firstMatch(
                in: section,
                options: [],
                range: NSRange(section.startIndex..., in: section)
            ) {

                let timestampRange = Range(match.range(at: 1), in: section)!
                let typeRange = Range(match.range(at: 2), in: section)!
                let messageRange = Range(match.range(at: 3), in: section)!

                let timestampString = String(section[timestampRange])
                let type = Logger.displayCategory(for: String(section[typeRange]))
                let message = String(section[messageRange])

                if let timestamp = dateFormatter.date(from: timestampString) {
                    let logEntry = LogEntry(timestamp: timestamp, message: message, type: type)
                    parsedLogs.append(logEntry)
                }
            }
        }

        return parsedLogs.sorted { $0.timestamp > $1.timestamp }
    }

    @objc private func handleLogNotification(_ notification: Notification) {
        guard Logger.isEnabled,
              let userInfo = notification.userInfo,
              let message = userInfo["message"] as? String,
              let type = userInfo["type"] as? String else { return }

        let timestamp = userInfo["timestamp"] as? Date ?? Date()
        let entry = LogEntry(
            timestamp: timestamp,
            message: message,
            type: Logger.displayCategory(for: type)
        )

        let enqueue = { [weak self] in
            guard let self else { return }
            self.pendingLogEntries.append(entry)
            self.schedulePendingLogFlush()
        }

        if Thread.isMainThread {
            enqueue()
        } else {
            DispatchQueue.main.async(execute: enqueue)
        }
    }

    func addLog(message: String, type: String) {
        guard Logger.isEnabled else { return }
        let log = LogEntry(timestamp: Date(), message: message, type: Logger.displayCategory(for: type))
        logs.insert(log, at: 0)

        if logs.count > maxLogs {
            logs = Array(logs.prefix(maxLogs))
        }
    }

    private func schedulePendingLogFlush() {
        guard !logFlushScheduled else { return }
        logFlushScheduled = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.logFlushScheduled = false
            guard Logger.isEnabled else {
                self.pendingLogEntries.removeAll(keepingCapacity: true)
                return
            }
            guard !self.pendingLogEntries.isEmpty else { return }

            let entries = self.pendingLogEntries
            self.pendingLogEntries.removeAll(keepingCapacity: true)
            self.logs.insert(contentsOf: entries.reversed(), at: 0)

            if self.logs.count > self.maxLogs {
                self.logs = Array(self.logs.prefix(self.maxLogs))
            }
        }
    }

    func discardVisibleLogs() {
        pendingLogEntries.removeAll(keepingCapacity: true)
        logs.removeAll()
    }

    func clearLogs() {
        pendingLogEntries.removeAll(keepingCapacity: true)
        logs.removeAll()
        Task {
            await Logger.shared.clearLogsAsync()
        }
    }
}

extension DateFormatter {
    static let logFormatter: DateFormatter = {
        let formatter = AppCalendar.dateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static let logTimeFormatter: DateFormatter = {
        let formatter = AppCalendar.dateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
