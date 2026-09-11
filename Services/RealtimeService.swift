import Foundation
import OSLog

// MARK: - RealtimeService

@Observable
final class RealtimeService {
    
    static let shared = RealtimeService()
    
    // MARK: - State
    private(set) var activeDepartureSubscriptions: [String: [Departure]] = [:]  // stopId -> départs
    private(set) var lastUpdated: [String: Date] = [:]
    private(set) var errors: [String: Error] = [:]
    
    // MARK: - Config
    private let pollingInterval: TimeInterval = 30
    private var pollingTasks: [String: Task<Void, Never>] = [:]
    private var subscriberCounts: [String: Int] = [:]
    
    private init() {}
    
    // MARK: - Public API
    
    func subscribe(stopId: String) {
        subscriberCounts[stopId, default: 0] += 1

        guard pollingTasks[stopId] == nil else { return }
        
        pollingTasks[stopId] = Task {
            while !Task.isCancelled {
                await fetchDepartures(stopId: stopId)
                try? await Task.sleep(nanoseconds: UInt64(pollingInterval * 1_000_000_000))
            }
        }
    }
    
    func unsubscribe(stopId: String) {
        let remainingSubscribers = max(0, subscriberCounts[stopId, default: 0] - 1)
        subscriberCounts[stopId] = remainingSubscribers

        guard remainingSubscribers == 0 else { return }

        subscriberCounts.removeValue(forKey: stopId)
        pollingTasks[stopId]?.cancel()
        pollingTasks.removeValue(forKey: stopId)
        activeDepartureSubscriptions.removeValue(forKey: stopId)
        lastUpdated.removeValue(forKey: stopId)
        errors.removeValue(forKey: stopId)
    }
    
    func unsubscribeAll() {
        pollingTasks.values.forEach { $0.cancel() }
        pollingTasks.removeAll()
        subscriberCounts.removeAll()
        activeDepartureSubscriptions.removeAll()
        lastUpdated.removeAll()
        errors.removeAll()
    }
    
    func refresh(stopId: String) {
        Task { await fetchDepartures(stopId: stopId) }
    }
    
    // MARK: - Private
    
    private func fetchDepartures(stopId: String) async {
        do {
            let departures = try await IDFMService.shared.departures(from: stopId, count: 20)
            activeDepartureSubscriptions[stopId] = departures
            lastUpdated[stopId] = .now
            errors.removeValue(forKey: stopId)
        } catch {
            errors[stopId] = error
        }
    }
    
    // MARK: - Formatted last update
    
    func lastUpdateText(for stopId: String) -> String {
        guard let date = lastUpdated[stopId] else { return "Jamais" }
        let seconds = Int(-date.timeIntervalSinceNow)
        if seconds < 10 { return "À l'instant" }
        if seconds < 60 { return "Il y a \(seconds)s" }
        let minutes = seconds / 60
        return "Il y a \(minutes)min"
    }
}

// MARK: - DisruptionService

@Observable
final class DisruptionService {
    
    static let shared = DisruptionService()
    
    private(set) var disruptions: [Disruption] = []
    private(set) var disruptionsByLine: [String: [Disruption]] = [:]
    private(set) var isLoading = false
    private var refreshTask: Task<Void, Never>?
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "DisruptionService")
    
    private init() {}
    
    func startMonitoring() {
        refreshTask = Task {
            while !Task.isCancelled {
                await fetchDisruptions()
                try? await Task.sleep(nanoseconds: 120_000_000_000)
            }
        }
    }
    
    func stopMonitoring() {
        refreshTask?.cancel()
        refreshTask = nil
    }
    
    private func fetchDisruptions() async {
        isLoading = true
        do {
            disruptions = try await IDFMService.shared.disruptions()
            var byLine: [String: [Disruption]] = [:]
            for disruption in disruptions {
                for obj in disruption.impactedObjects ?? [] {
                    if !byLine[obj.id, default: []].contains(where: { $0.id == disruption.id }) {
                        byLine[obj.id, default: []].append(disruption)
                    }
                }
            }
            disruptionsByLine = byLine
        } catch {
            logger.error("Erreur chargement perturbations: \(String(describing: error))")
        }
        isLoading = false
    }
    
    func disruptions(forLine lineId: String) -> [Disruption] {
        disruptionsByLine[lineId] ?? []
    }
}
