         import Foundation

/// Configuration de ton serveur perso (Node.js + ngrok, voir le dossier
/// `apns-server` séparé), utilisé pour :
/// 1) l'envoi des notifications push APNs (voir `TrafficNotificationService`),
/// 2) le relais des appels à l'API PRIM (voir `IDFMService`), pour ne
///    JAMAIS embarquer ta clé PRIM_API_KEY dans le binaire distribué sur
///    l'App Store — l'app appelle ton serveur, qui relaie vers PRIM avec sa
///    propre clé, gardée uniquement dans le `.env` de la machine qui héberge
///    le serveur.
///
/// `apiKey` n'a rien à voir avec la clé PRIM : c'est un secret partagé
/// entre CETTE app et TON serveur, qui sert juste à empêcher n'importe qui
/// d'utiliser ton serveur comme relais gratuit vers PRIM ou comme
/// passerelle d'envoi de push. Elle reste techniquement visible dans le
/// binaire (comme tout secret client-side), mais contrairement à la clé
/// PRIM : elle n'est facturée/quotée par aucun tiers, et se change en 30
/// secondes dans le `.env` du serveur si jamais elle fuite.
///
/// ⚠️ Pour ton propre build : remplace les deux valeurs ci-dessous par
/// celles de ton propre serveur (voir `apns-server/.env.example`). Ne
/// commite jamais tes vraies valeurs si ce fichier est suivi par git —
/// utilise plutôt une variable d'environnement de build, un fichier de
/// config non versionné (xcconfig ignoré), ou une valeur injectée par ton
/// CI/CD.
enum AppServerConfig {
    // Doit correspondre exactement à API_KEY dans le .env du serveur.
    static let apiKey = "REPLACE_WITH_YOUR_SHARED_API_KEY"

    // URL publique de ton serveur (ngrok ou autre). Si tu changes de
    // domaine ou de machine, c'est le seul endroit à modifier.
    static let baseURL = "https://your-server-url.example.com"
}
