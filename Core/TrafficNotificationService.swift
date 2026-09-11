import Foundation
import SwiftData
import UserNotifications

/// Service de vérification des perturbations et d'expédition des notifications push APNs via le backend Windows.
@MainActor
final class TrafficNotificationService {
    static let shared = TrafficNotificationService()

    private let notifiedIdsKey = "notifiedDisruptionIds"
    private let maxTrackedIds = 300

    private init() {}

    /// Enregistre cet appareil (token + favoris avec notifications activées)
    /// auprès du serveur, qui vérifie ensuite lui-même le trafic toutes les
    /// 5 minutes et envoie les push — y compris quand l'app est fermée.
    /// À appeler : au lancement, à chaque retour au premier plan, et à
    /// chaque fois qu'un favori change (ajout/suppression/toggle cloche).
    func registerDeviceWithServer(modelContext: ModelContext) async {
        guard let deviceToken = AppDelegate.apnsDeviceToken else {
            print("ℹ️ Enregistrement serveur ignoré : pas encore de token APNs.")
            return
        }
        guard let url = URL(string: "\(AppServerConfig.baseURL)/register-device") else { return }

        let lineDescriptor = FetchDescriptor<FavoriteLine>(
            predicate: #Predicate { $0.notificationsEnabled }
        )
        let stopDescriptor = FetchDescriptor<FavoriteStop>(
            predicate: #Predicate { $0.notificationsEnabled }
        )
        let lines = (try? modelContext.fetch(lineDescriptor)) ?? []
        let stops = (try? modelContext.fetch(stopDescriptor)) ?? []

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("true", forHTTPHeaderField: "ngrok-skip-browser-warning")
        request.setValue(AppServerConfig.apiKey, forHTTPHeaderField: "x-api-key")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10

        let payload: [String: Any] = [
            "deviceToken": deviceToken,
            "lines": lines.map { ["id": $0.lineId, "name": $0.lineName] },
            "stops": stops.map { ["id": $0.stopId, "name": $0.customName ?? $0.stopName] }
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                print("🟢 Appareil enregistré auprès du serveur (\(lines.count) ligne(s), \(stops.count) arrêt(s)).")
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                print("⚠️ Échec d'enregistrement auprès du serveur (code \(code)).")
            }
        } catch {
            print("⚠️ Impossible de joindre le serveur pour l'enregistrement : \(error.localizedDescription)")
        }
    }

    /// Vérifie tous les favoris et envoie une alerte Push pour chaque nouvelle perturbation détectée.
    func checkFavoritesForDisruptions(modelContext: ModelContext) async {
        // Le serveur (registerDeviceWithServer) vérifie maintenant lui-même
        // le trafic toutes les 5 minutes de façon autonome, y compris quand
        // l'app est fermée — c'est le mécanisme fiable. Si un token APNs
        // est disponible, on suppose que l'appareil est enregistré côté
        // serveur et on NE fait PAS de vérification client en plus, pour
        // éviter une double notification (une par le serveur, une par le
        // téléphone, chacun avec son propre historique de dédoublonnage).
        // On garde cette vérification locale uniquement comme repli pour
        // les appareils sans token (permission refusée, simulateur...).
        guard AppDelegate.apnsDeviceToken == nil else { return }

        let stopDescriptor = FetchDescriptor<FavoriteStop>(
            predicate: #Predicate { $0.notificationsEnabled }
        )
        let lineDescriptor = FetchDescriptor<FavoriteLine>(
            predicate: #Predicate { $0.notificationsEnabled }
        )

        guard let favoriteStops = try? modelContext.fetch(stopDescriptor),
              let favoriteLines = try? modelContext.fetch(lineDescriptor),
              !(favoriteStops.isEmpty && favoriteLines.isEmpty) else {
            return
        }

        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized else { return }

        var alreadyNotified = Set(UserDefaults.standard.stringArray(forKey: notifiedIdsKey) ?? [])
        var newlyNotified: [String] = []

        // 1. Lignes favorites
        for favorite in favoriteLines {
            let disruptions = ((try? await IDFMService.shared.disruptions(forLine: favorite.lineId)) ?? [])
                .filter { $0.isActive && $0.isTrafficRelevant }

            for disruption in disruptions where !alreadyNotified.contains(disruption.id) {
                await sendNotification(
                    title: "🚧 Ligne \(favorite.lineName)",
                    body: disruption.displayTitle
                )
                alreadyNotified.insert(disruption.id)
                newlyNotified.append(disruption.id)
            }
        }

        // 2. Arrêts favoris
        if !favoriteStops.isEmpty {
            let allDisruptions = ((try? await IDFMService.shared.disruptions()) ?? []).filter { $0.isActive && $0.isTrafficRelevant }
            let favoritesByStopId = Dictionary(uniqueKeysWithValues: favoriteStops.map { ($0.stopId, $0) })
            let favoritesByName = Dictionary(
                favoriteStops.map { ($0.stopName.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            )

            for disruption in allDisruptions {
                guard !alreadyNotified.contains(disruption.id) else { continue }
                guard let impactedObjects = disruption.impactedObjects else { continue }

                let matchingFavorite = impactedObjects.lazy.compactMap { obj -> FavoriteStop? in
                    if let match = favoritesByStopId[obj.id] { return match }
                    return favoritesByName[obj.name.lowercased()]
                }.first

                guard let favorite = matchingFavorite else { continue }

                await sendNotification(
                    title: "🚧 \(favorite.customName ?? favorite.stopName)",
                    body: disruption.displayTitle
                )
                alreadyNotified.insert(disruption.id)
                newlyNotified.append(disruption.id)
            }
        }

        guard !newlyNotified.isEmpty else { return }

        // Maintien de l'historique
        var updatedList = Array(alreadyNotified)
        if updatedList.count > maxTrackedIds {
            updatedList = Array(updatedList.suffix(maxTrackedIds))
        }
        UserDefaults.standard.set(updatedList, forKey: notifiedIdsKey)
    }

    /// Notification purement locale : n'est appelée que depuis le repli
    /// sans token (voir garde en tête de checkFavoritesForDisruptions),
    /// donc jamais en concurrence avec le serveur.
    private func sendNotification(title: String, body: String) async {
        let cleanedBody = body.cleanedTrafficText

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = cleanedBody
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

// MARK: - Extensions de confort pour les notifications

extension Disruption {
    var displayTitle: String {
        // 1. Canal titre explicite (ex: "Bus 179 : Manifestation - Arrêt(s) non desservi(s)")
        for msg in messages {
            let channelName = msg.channel?.name.lowercased() ?? ""
            let channelTypes = msg.channel?.types.map { $0.lowercased() } ?? []
            if channelTypes.contains("title") || channelName == "titre" {
                let cleaned = msg.text.cleanedTrafficText
                if !cleaned.isEmpty { return cleaned }
            }
        }

        // 2. Canal notification explicite
        for msg in messages {
            let channelName = msg.channel?.name.lowercased() ?? ""
            let channelTypes = msg.channel?.types.map { $0.lowercased() } ?? []
            if channelTypes.contains("notification") || channelName == "notification" {
                let cleaned = msg.text.cleanedTrafficText
                if !cleaned.isEmpty { return cleaned }
            }
        }

        // 3. Cause si renseignée et informative
        let cleanCause = cause.cleanedTrafficText
        if !cleanCause.isEmpty && cleanCause.lowercased() != "perturbation" {
            return cleanCause.capitalized
        }

        // 4. Sévérité si signifiante
        let cleanSeverity = severity.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSeverity.isEmpty && cleanSeverity.lowercased() != "information" && cleanSeverity.lowercased() != "unknown" {
            return cleanSeverity.capitalized
        }

        // 5. Première phrase / ligne du premier message
        if let firstMsg = messages.first?.text.cleanedTrafficText, !firstMsg.isEmpty {
            let firstLine = firstMsg.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !firstLine.isEmpty {
                return firstLine
            }
            return firstMsg
        }

        return severity.name.isEmpty ? status.capitalized : severity.name
    }

    /// Retourne les messages détaillés dédoublonnés pour le corps de la carte de perturbation.
    /// Évite les doublons exacts ou approximatifs générés par les canaux multiples de l'API IDFM (web, email, sms, etc.).
    var displayMessages: [String] {
        let titleNormalized = normalizeForComparison(displayTitle)

        var detailedCandidates: [String] = []
        var secondaryCandidates: [String] = []
        var fallbackCandidates: [String] = []

        for msg in messages {
            let cleaned = msg.text.cleanedTrafficText
            guard !cleaned.isEmpty else { continue }

            let channelName = msg.channel?.name.lowercased() ?? ""
            let channelTypes = msg.channel?.types.map { $0.lowercased() } ?? []

            let isTitleChannel = channelTypes.contains("title") || channelName == "titre" || channelTypes.contains("notification") || channelName == "notification"
            let isDetailedChannel = channelTypes.contains("web") || channelTypes.contains("email") || channelName == "moteur" || channelName == "email" || channelName == "detail" || channelName == "web"
            let isSecondaryChannel = channelTypes.contains("sms") || channelTypes.contains("pids") || channelName == "cbiv" || channelName.contains("sms")

            if isDetailedChannel {
                detailedCandidates.append(cleaned)
            } else if isSecondaryChannel {
                secondaryCandidates.append(cleaned)
            } else if !isTitleChannel {
                fallbackCandidates.append(cleaned)
            }
        }

        let chosenPool: [String]
        if !detailedCandidates.isEmpty {
            chosenPool = detailedCandidates
        } else if !secondaryCandidates.isEmpty {
            chosenPool = secondaryCandidates
        } else if !fallbackCandidates.isEmpty {
            chosenPool = fallbackCandidates
        } else {
            chosenPool = messages.map { $0.text.cleanedTrafficText }.filter { !$0.isEmpty }
        }

        var uniqueMessages: [String] = []

        for candidate in chosenPool {
            let norm = normalizeForComparison(candidate)
            guard !norm.isEmpty else { continue }

            // Ignore si identique ou presque au titre
            if norm == titleNormalized {
                continue
            }

            // Vérifie si déjà présent ou quasi-doublon (doublon strict ou sous-chaîne)
            let isDuplicate = uniqueMessages.contains { existing in
                let existingNorm = normalizeForComparison(existing)
                if norm == existingNorm { return true }
                if norm.contains(existingNorm) || existingNorm.contains(norm) { return true }
                return false
            }

            if !isDuplicate {
                uniqueMessages.append(candidate)
            }
        }

        return uniqueMessages
    }

    private func normalizeForComparison(_ str: String) -> String {
        str.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }
}

extension String {
    var cleanedTrafficText: String {
        // 1. Décodage initial des entités HTML (ex: &lt;p&gt; -> <p>, &amp; -> &)
        var result = self.decodingHTMLEntities()

        // Si double-encodage (ex: &amp;lt;), passe supplémentaire
        if result.contains("&lt;") || result.contains("&gt;") || result.contains("&amp;") {
            result = result.decodingHTMLEntities()
        }

        // 2. Remplacement des sauts de lignes et balises de bloc HTML par des vrais retours à la ligne
        result = result.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        result = result.replacingOccurrences(of: "(?i)</(p|div|li|tr|h[1-6])>", with: "\n", options: .regularExpression)
        result = result.replacingOccurrences(of: "(?i)<(p|div|li|tr|h[1-6])[^>]*>", with: "", options: .regularExpression)

        // 3. Suppression des balises scripts et styles
        result = result.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "", options: .regularExpression)

        // 4. Suppression de toutes les balises HTML restantes
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

        // 5. Décodage des entités résiduelles qui auraient pu se trouver à l'intérieur du texte
        result = result.decodingHTMLEntities()

        // 6. Nettoyage des espaces insécables et normalisation des retours à la ligne
        result = result.replacingOccurrences(of: "\u{00A0}", with: " ")
        result = result.replacingOccurrences(of: "\r\n", with: "\n")
        result = result.replacingOccurrences(of: "\r", with: "\n")

        // 7. Nettoyage des sauts de ligne multiples consécutifs (max 2)
        result = result.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)

        // 8. Trim de chaque ligne individuelle
        let lines = result.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        result = lines.joined(separator: "\n")

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func decodingHTMLEntities() -> String {
        guard self.contains("&") else { return self }

        var text = self

        if let regex = try? NSRegularExpression(pattern: "&#x?[0-9a-fA-F]+;", options: [.caseInsensitive]) {
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                guard let range = Range(match.range, in: text) else { continue }
                let entity = text[range]
                let isHex = entity.lowercased().hasPrefix("&#x")
                let digitsStart = entity.index(entity.startIndex, offsetBy: isHex ? 3 : 2)
                let digitsEnd = entity.index(before: entity.endIndex)
                guard digitsStart < digitsEnd else { continue }
                let digits = entity[digitsStart..<digitsEnd]
                if let code = UInt32(digits, radix: isHex ? 16 : 10),
                   let scalar = Unicode.Scalar(code) {
                    text.replaceSubrange(range, with: String(Character(scalar)))
                }
            }
        }

        let namedEntities: [String: String] = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&#39;": "'", "&nbsp;": " ",
            "&eacute;": "é", "&egrave;": "è", "&ecirc;": "ê", "&euml;": "ë",
            "&agrave;": "à", "&acirc;": "â", "&auml;": "ä",
            "&ccedil;": "ç",
            "&icirc;": "î", "&iuml;": "ï",
            "&ocirc;": "ô", "&ouml;": "ö",
            "&ugrave;": "ù", "&ucirc;": "û", "&uuml;": "ü",
            "&Eacute;": "É", "&Egrave;": "È", "&Ecirc;": "Ê",
            "&Agrave;": "À", "&Acirc;": "Â",
            "&Ccedil;": "Ç",
            "&Ocirc;": "Ô",
            "&Ugrave;": "Ù",
            "&oelig;": "œ", "&OElig;": "Œ",
            "&laquo;": "«", "&raquo;": "»",
            "&hellip;": "…",
            "&rsquo;": "’", "&lsquo;": "‘",
            "&ndash;": "–", "&mdash;": "—",
            "&euro;": "€"
        ]

        for (entity, replacement) in namedEntities where text.contains(entity) {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }

        return text
    }
}
