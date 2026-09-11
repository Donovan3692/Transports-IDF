import Foundation
import Combine

/// Porte l'information "quoi ouvrir" quand l'utilisateur tape sur une
/// notification push, depuis l'AppDelegate (qui reçoit le tap) jusqu'aux
/// vues concernées (ContentView pour changer d'onglet, FavoritesTabView /
/// FavoriteLineRow pour ouvrir le bon détail).
///
/// Le serveur (voir apns-server/server.js, `buildNotification`) inclut
/// maintenant `lineId` ou `stopId` dans le payload custom de chaque
/// notification de perturbation, pour qu'on sache exactement quel favori
/// ouvrir une fois l'app au premier plan.
@MainActor
final class NotificationRouter: ObservableObject {
    
    static let shared = NotificationRouter()

    /// Non-nil juste après le tap sur une notif de ligne favorite, tant que
    /// personne n'a encore consommé la demande (la ligne correspondante,
    /// dans FavoritesTabView, la remet à nil dès qu'elle a ouvert son détail).
    @Published var pendingLineId: String?

    /// Idem pour les arrêts favoris.
    @Published var pendingStopId: String?

    private init() {
        self.pendingLineId = nil
        self.pendingStopId = nil
    }

    func handle(userInfo: [AnyHashable: Any]) {
        if let lineId = userInfo["lineId"] as? String, !lineId.isEmpty {
            pendingStopId = nil
            pendingLineId = lineId
        } else if let stopId = userInfo["stopId"] as? String, !stopId.isEmpty {
            pendingLineId = nil
            pendingStopId = stopId
        }
    }
}
