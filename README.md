# Transports IDF

App iOS (SwiftUI) pour suivre en temps réel les lignes, arrêts et
perturbations du réseau Île-de-France Mobilités, avec Live Activities et
notifications push pour les alertes de trafic.

# Lien vers l'exemple de serveur : https://github.com/Donovan3692/transports-idf-server

## Avant de compiler

Ce projet ne contient aucun secret : la clé de l'API PRIM reste côté
serveur (voir le dépôt `transports-idf-server` séparé), et l'app ne parle qu'à votre
propre serveur.

1. **Team ID / signature** : dans `Transports IDF.xcodeproj`, remplacez
   `YOUR_TEAM_ID` par votre propre Team ID Apple Developer (Signing &
   Capabilities dans Xcode fait ça automatiquement si vous sélectionnez votre
   compte).
2. **Bundle ID** : change `com.dono.Transports-IDF` (et son équivalent
   pour l'extension Live Activity) par un identifiant qui vous appartient.
3. **Serveur** : déployez le serveur du dossier `apns-server`, puis
   renseignez son URL et sa clé API partagée dans
   `Core/AppServerConfig.swift` (voir les commentaires dans ce fichier —
   ne commitez jamais vos vraies valeurs).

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

## Confidentialité
https://github.com/Donovan3692/transports-idf-confidentialite
