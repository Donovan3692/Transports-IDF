import ActivityKit
import Foundation

/// Attributs et état d'un Live Activity de suivi d'itinéraire (Dynamic
/// Island + écran verrouillé).
///
/// Partagé entre l'app principale (via le dossier Core/, synchronisé
/// automatiquement) et l'extension "TransportsIDFWidgetExtension" (via une
/// référence explicite ajoutée à son build phase Sources dans le
/// project.pbxproj) — pas de configuration manuelle nécessaire.
struct JourneyActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var currentStepTitle: String        // ex. "RER B → Gare du Nord"
        var currentStepDetail: String       // ex. "Direction Aéroport CDG"
        var nextStepTitle: String?          // ex. "Puis Métro 4"
        var minutesRemaining: Int
        var progress: Double                // 0...1
        var statusMessage: String?          // ex. "Correspondance dans 3 min"
        var isDelayed: Bool
        var lineColorHex: String
    }

    var destinationName: String
    var arrivalTime: Date
}
