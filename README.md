# Transports IDF

App iOS (SwiftUI) pour suivre en temps réel les lignes, arrêts et
perturbations du réseau Île-de-France Mobilités, avec Live Activities et
notifications push pour les alertes de trafic.

## Avant de compiler

Ce projet ne contient aucun secret : la clé de l'API PRIM reste côté
serveur (voir le dépôt `transports-idf-server` séparé), et l'app ne parle qu'à ton
propre serveur.

1. **Team ID / signature** : dans `Transports IDF.xcodeproj`, remplace
   `YOUR_TEAM_ID` par ton propre Team ID Apple Developer (Signing &
   Capabilities dans Xcode fait ça automatiquement si tu sélectionnes ton
   compte).
2. **Bundle ID** : change `com.dono.Transports-IDF` (et son équivalent
   pour l'extension Live Activity) par un identifiant qui t'appartient.
3. **Serveur** : déploie le serveur du dossier `apns-server`, puis
   renseigne son URL et sa clé API partagée dans
   `Core/AppServerConfig.swift` (voir les commentaires dans ce fichier —
   ne commite jamais tes vraies valeurs).

## Structure du projet

- `App/` — point d'entrée SwiftUI, écran de démarrage, navigation.
- `Core/` — services transverses (notifications, Live Activities,
  formattage, config serveur).
- `Features/` — écrans par fonctionnalité (Départs, Favoris, Carte,
  Itinéraires, Trafic, Widget).
- `Models/` — modèles de données et persistance (SwiftData).
- `Services/` — accès réseau (API PRIM via le serveur relais, géoloc).
- `LiveActivityWidget/` — extension Live Activity / Widget.
- `Resources/` — logos des lignes et fichiers de confidentialité Apple.

## Licence

Ce projet est distribué sous licence MIT — voir `LICENSE`.
