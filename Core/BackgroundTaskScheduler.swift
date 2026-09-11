import Foundation
import BackgroundTasks

/// Identifiant et planification de la vérification périodique du trafic sur
/// les favoris en arrière-plan, pour se rapprocher d'un comportement "push"
/// même sans serveur : l'OS réveille l'app de temps en temps (selon ses
/// propres critères — usage de l'app, batterie, réseau — pas un intervalle
/// garanti) pour lancer cette tâche.
///
/// L'exécution elle-même est gérée par le modifier SwiftUI natif
/// `.backgroundTask(.appRefresh(_:))` (iOS 17+) directement dans
/// TransportIDFApp, qui s'occupe de l'enregistrement et du cycle de vie —
/// pas besoin d'enregistrement manuel façon UIKit ici.
enum BackgroundTaskScheduler {
    static let taskIdentifier = "com.dono.Transports-IDF.trafficRefresh"

    /// Planifie la prochaine exécution. L'OS décide du moment exact selon
    /// ses propres critères ; on demande juste "pas avant 30 minutes".
    static func scheduleNextRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)

        try? BGTaskScheduler.shared.submit(request)
    }
}

