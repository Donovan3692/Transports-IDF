import ActivityKit
import Foundation
import CoreLocation

/// Démarre, met à jour et termine le Live Activity de suivi d'itinéraire (Dynamic Island + Lock Screen).
/// Synchronise en temps réel les étapes selon les horaires de passage officiels ET la position GPS de l'utilisateur.
@MainActor
final class JourneyActivityManager {
    static let shared = JourneyActivityManager()

    private var currentActivity: Activity<JourneyActivityAttributes>?
    private var trackedJourney: Journey?
    private var trackingTask: Task<Void, Never>?

    private init() {}

    var isTracking: Bool { currentActivity != nil }

    func isTracking(journey: Journey) -> Bool {
        guard let current = trackedJourney else { return false }
        if let id1 = current.id, let id2 = journey.id, id1 == id2 { return true }
        return current.departureDateTime == journey.departureDateTime && current.arrivalDateTime == journey.arrivalDateTime
    }

    func startTracking(journey: Journey) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("⚠️ Live Activities désactivées (Réglages iOS, ou appareil sans Dynamic Island/écran verrouillé compatible).")
            return
        }

        // Un seul trajet suivi à la fois.
        endTracking()

        trackedJourney = journey

        // S'assurer que le service de localisation fonctionne pour alimenter les calculs
        LocationService.shared.startUpdating()

        let destinationName = journey.sections.last?.to?.name ?? "Arrivée"
        let arrival = journey.arrivalDate ?? .now
        let attributes = JourneyActivityAttributes(destinationName: destinationName, arrivalTime: arrival)
        let state = Self.contentState(for: journey, now: .now, userCoord: LocationService.shared.currentCoordinates)

        do {
            currentActivity = try Activity.request(
                attributes: attributes,
                content: .init(state: state, staleDate: nil),
                pushType: nil
            )
            startPeriodicUpdates()
        } catch {
            print("⚠️ Impossible de démarrer le Live Activity : \(error.localizedDescription)")
        }
    }

    func update(journey: Journey? = nil) {
        guard let activity = currentActivity else { return }
        let j = journey ?? trackedJourney
        guard let targetJourney = j else { return }
        let state = Self.contentState(for: targetJourney, now: .now, userCoord: LocationService.shared.currentCoordinates)
        Task {
            await activity.update(.init(state: state, staleDate: nil))
        }
    }

    func endTracking() {
        trackingTask?.cancel()
        trackingTask = nil

        guard let activity = currentActivity else {
            trackedJourney = nil
            return
        }
        let finalState = activity.content.state
        Task {
            await activity.end(.init(state: finalState, staleDate: nil), dismissalPolicy: .immediate)
        }
        currentActivity = nil
        trackedJourney = nil
    }

    private func startPeriodicUpdates() {
        trackingTask?.cancel()
        trackingTask = Task { [weak self] in
            while !Task.isCancelled {
                // Rafraîchissement régulier toutes les 6 secondes pour Dynamic Island / Écran verrouillé
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled, let self else { break }

                guard let journey = self.trackedJourney, let activity = self.currentActivity else { break }
                let now = Date.now
                let userCoord = LocationService.shared.currentCoordinates
                let state = Self.contentState(for: journey, now: now, userCoord: userCoord)

                await activity.update(.init(state: state, staleDate: nil))

                // Détection de l'arrivée finale
                if state.progress >= 1.0 || (state.minutesRemaining == 0 && Self.isAtFinalDestination(journey: journey, userCoord: userCoord)) {
                    // Laisser affiché "Vous êtes arrivé !" pendant 25 secondes avant de clore
                    try? await Task.sleep(nanoseconds: 25_000_000_000)
                    guard !Task.isCancelled else { break }
                    self.endTracking()
                    break
                }
            }
        }
    }

    private static func isAtFinalDestination(journey: Journey, userCoord: Coordinates?) -> Bool {
        guard let userCoord, let finalCoord = journey.sections.last?.to?.coord else {
            return false
        }
        return (distanceInMeters(from: userCoord, to: finalCoord) ?? .infinity) < 150
    }

    private static func distanceInMeters(from c1: Coordinates?, to c2: Coordinates?) -> CLLocationDistance? {
        guard let c1, let c2 else { return nil }
        let l1 = CLLocation(latitude: c1.lat, longitude: c1.lon)
        let l2 = CLLocation(latitude: c2.lat, longitude: c2.lon)
        return l1.distance(from: l2)
    }

    /// Détermine avec précision l'étape en cours et son état d'avancement,
    /// en combinant les horaires théoriques/temps réel et la géolocalisation GPS réelle de l'utilisateur.
    private static func contentState(for journey: Journey, now: Date, userCoord: Coordinates?) -> JourneyActivityAttributes.ContentState {
        let steps = journey.sections.filter {
            $0.type == .publicTransport || $0.type == .streetNetwork || $0.type == .transfer
        }

        guard !steps.isEmpty else {
            return JourneyActivityAttributes.ContentState(
                currentStepTitle: "En route",
                currentStepDetail: journey.sections.last?.to?.name ?? "",
                nextStepTitle: nil,
                minutesRemaining: 0,
                progress: 1.0,
                statusMessage: nil,
                isDelayed: false,
                lineColorHex: "002D72"
            )
        }

        // 1. Détection prioritaire : Arrivée finale atteinte
        if isAtFinalDestination(journey: journey, userCoord: userCoord) {
            let finalName = journey.sections.last?.to?.name ?? "Destination"
            return JourneyActivityAttributes.ContentState(
                currentStepTitle: "Vous êtes arrivé !",
                currentStepDetail: finalName,
                nextStepTitle: nil,
                minutesRemaining: 0,
                progress: 1.0,
                statusMessage: "Trajet terminé",
                isDelayed: false,
                lineColorHex: "34C759" // Vert succès
            )
        }

        // 2. Détermination de l'étape théorique selon les horaires
        var scheduledIndex = 0
        for (idx, step) in steps.enumerated() {
            if let dep = step.departureDate, let arr = step.arrivalDate {
                if now >= dep && now <= arr {
                    scheduledIndex = idx
                    break
                } else if now < dep {
                    scheduledIndex = idx
                    break
                }
            } else if let dep = step.departureDate, now <= dep {
                scheduledIndex = idx
                break
            }
        }
        if let lastArr = steps.last?.arrivalDate, now > lastArr {
            scheduledIndex = steps.count - 1
        }

        // 3. Ajustement de l'étape selon la position GPS de l'utilisateur
        var effectiveIndex = scheduledIndex
        var isDelayed = false
        var intermediateStopMessage: String? = nil

        if let userCoord {
            // A. Avance rapide : l'utilisateur a déjà franchi l'arrivée de cette étape
            if let toCoord = steps[effectiveIndex].to?.coord,
               let distToEnd = distanceInMeters(from: userCoord, to: toCoord),
               distToEnd < 200,
               effectiveIndex + 1 < steps.count {
                effectiveIndex += 1
            }
            // B. Retard : l'horaire indique l'étape suivante mais l'utilisateur est encore au départ précédent
            else if effectiveIndex > 0 {
                let prevStep = steps[effectiveIndex - 1]
                if let prevStart = prevStep.from?.coord,
                   let distToPrev = distanceInMeters(from: userCoord, to: prevStart),
                   distToPrev < 350 {
                    effectiveIndex = effectiveIndex - 1
                    isDelayed = true
                }
            }

            // C. Pour un trajet en transport public, détection du prochain arrêt le long de la ligne
            let currentStep = steps[effectiveIndex]
            if currentStep.type == .publicTransport, let stopPoints = currentStep.stopDateTimes, !stopPoints.isEmpty {
                var closestIndex: Int?
                var minDistance: CLLocationDistance = .infinity
                for (i, stopDT) in stopPoints.enumerated() {
                    if let dist = distanceInMeters(from: userCoord, to: stopDT.stopPoint.coord) {
                        if dist < minDistance {
                            minDistance = dist
                            closestIndex = i
                        }
                    }
                }

                if let closestIndex, minDistance < 600 {
                    let nextIndex = closestIndex + 1
                    if nextIndex < stopPoints.count {
                        let nextStop = stopPoints[nextIndex].stopPoint
                        intermediateStopMessage = "Prochain : \(nextStop.name)"
                    } else if let toName = currentStep.to?.name {
                        intermediateStopMessage = "Terminus dans \(toName)"
                    }
                }
            }
        }

        let current = steps.indices.contains(effectiveIndex) ? steps[effectiveIndex] : steps.last!
        let next = steps.indices.contains(effectiveIndex + 1) ? steps[effectiveIndex + 1] : nil

        // 4. Titre, Détail, Couleur et Message d'alerte selon le mode
        let title: String
        let detail: String
        let colorHex: String
        var statusMessage: String? = nil

        switch current.type {
        case .publicTransport:
            if let info = current.displayInformations {
                let code = info.code.isEmpty ? info.lineName : info.code
                title = "\(code) → \(current.to?.name ?? "")"
                if let intermediate = intermediateStopMessage {
                    detail = intermediate
                } else {
                    detail = "Direction \(info.direction)"
                }
                colorHex = info.color.isEmpty ? "002D72" : info.color
            } else {
                title = current.mode ?? "En route"
                detail = current.to?.name ?? ""
                colorHex = "002D72"
            }

            // Alerte de correspondance ou descente
            if let arr = current.arrivalDate {
                let minsRemainingInStep = max(0, Int(arr.timeIntervalSince(now) / 60))
                if minsRemainingInStep <= 2 {
                    if next != nil {
                        statusMessage = "Correspondance imminente (\(minsRemainingInStep) min)"
                    } else {
                        statusMessage = "Préparez-vous à descendre"
                    }
                } else if minsRemainingInStep <= 5, next != nil {
                    statusMessage = "Correspondance dans \(minsRemainingInStep) min"
                }
            }

        case .streetNetwork:
            title = "À pied"
            colorHex = "002D72"
            let toName = current.to?.name ?? "destination"
            if let userCoord, let toCoord = current.to?.coord,
               let dist = distanceInMeters(from: userCoord, to: toCoord) {
                let distFormatted = dist < 1000 ? "\(Int(dist)) m" : String(format: "%.1f km", dist / 1000)
                detail = "\(distFormatted) vers \(toName)"
            } else {
                detail = "Marche vers \(toName)"
            }

            if let nextInfo = next?.displayInformations {
                statusMessage = "Puis \(nextInfo.code) direction \(nextInfo.direction)"
            }

        case .transfer:
            title = "Correspondance"
            colorHex = next?.displayInformations?.color ?? "002D72"
            if let nextInfo = next?.displayInformations {
                detail = "Prendre \(nextInfo.code) dir. \(nextInfo.direction)"
            } else {
                detail = "Vers \(current.to?.name ?? "")"
            }
            statusMessage = "Changement en gare"

        default:
            title = "En route"
            detail = current.to?.name ?? ""
            colorHex = "002D72"
        }

        // 5. Prochaine étape
        let nextTitle: String? = {
            guard let next else { return nil }
            if let info = next.displayInformations {
                let code = info.code.isEmpty ? info.lineName : info.code
                return "\(code) → \(next.to?.name ?? "")"
            } else if next.type == .streetNetwork {
                return "Marche vers \(next.to?.name ?? "")"
            } else if next.type == .transfer {
                return "Correspondance"
            }
            return nil
        }()

        // 6. Minutes restantes sur l'ensemble du trajet
        let minutesRemaining: Int
        if let arrival = journey.arrivalDate {
            minutesRemaining = max(0, Int(arrival.timeIntervalSince(now) / 60))
        } else {
            minutesRemaining = 0
        }

        // 7. Progression lissée combinant horaires et étapes géographiques
        let stepWeight = 1.0 / Double(max(1, steps.count))
        let baseProgress = Double(effectiveIndex) * stepWeight

        var subProgress = 0.0
        if let dep = current.departureDate, let arr = current.arrivalDate, arr > dep {
            subProgress = min(1.0, max(0.0, now.timeIntervalSince(dep) / arr.timeIntervalSince(dep)))
        } else if current.type == .streetNetwork,
                  let userCoord,
                  let fromCoord = current.from?.coord,
                  let toCoord = current.to?.coord,
                  let totalDist = distanceInMeters(from: fromCoord, to: toCoord),
                  totalDist > 0,
                  let currentDist = distanceInMeters(from: userCoord, to: toCoord) {
            subProgress = min(1.0, max(0.0, 1.0 - (currentDist / totalDist)))
        } else {
            subProgress = 0.5
        }

        let progress = min(1.0, max(0.0, baseProgress + (subProgress * stepWeight)))

        if isDelayed {
            statusMessage = "Retard estimé sur l'horaire"
        }

        return JourneyActivityAttributes.ContentState(
            currentStepTitle: title,
            currentStepDetail: detail,
            nextStepTitle: nextTitle,
            minutesRemaining: minutesRemaining,
            progress: progress,
            statusMessage: statusMessage,
            isDelayed: isDelayed,
            lineColorHex: colorHex
        )
    }
}

