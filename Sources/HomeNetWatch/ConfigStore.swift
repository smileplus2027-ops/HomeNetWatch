import Foundation

final class ConfigStore {
    static let shared = ConfigStore()

    let appSupportDir: URL
    private let configURL: URL
    private let eventsURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.appSupportDir = base.appendingPathComponent("HomeNetWatch", isDirectory: true)
        self.configURL = appSupportDir.appendingPathComponent("config.json")
        self.eventsURL = appSupportDir.appendingPathComponent("events.json")

        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder.dateEncodingStrategy = .iso8601

        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601

        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
    }

    func loadConfig() -> AppConfig {
        guard let data = try? Data(contentsOf: configURL),
              let cfg = try? decoder.decode(AppConfig.self, from: data) else {
            // Fresh install: return default config with hasCompletedOnboarding = false (do not write yet until wizard completes)
            return AppConfig()
        }
        return cfg
    }

    func saveConfig(_ config: AppConfig) {
        if let data = try? encoder.encode(config) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    func loadEvents() -> [AlertEvent] {
        guard let data = try? Data(contentsOf: eventsURL),
              let events = try? decoder.decode([AlertEvent].self, from: data) else {
            return []
        }
        return events
    }

    func saveEvents(_ events: [AlertEvent]) {
        let trimmed = Array(events.prefix(300))
        if let data = try? encoder.encode(trimmed) {
            try? data.write(to: eventsURL, options: .atomic)
        }
    }
}
