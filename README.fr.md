# Tembra

**Soyez présent. Gardez le fil.**

Tembra enregistre vos rendez-vous et réunions sur iPhone et sur Mac, puis les transcrit et distingue les voix, directement sur l’appareil. Vos séances restent sur vos appareils et dans votre propre iCloud : pas de compte, pas de serveur de l’éditeur.

<p>
  <img src="screenshots/01-recording.png" width="250" alt="Enregistrement d’une séance">
  <img src="screenshots/02-transcript.png" width="250" alt="Transcription avec intervenants">
  <img src="screenshots/04-library.png" width="250" alt="Bibliothèque des séances">
</p>

- **iPhone** : [App Store](https://apps.apple.com/app/id6839735492), gratuite avec un bandeau publicitaire et un achat unique « Supprimer la publicité ».
- **Mac** : [téléchargement sur xprn.dev](https://xprn.dev/fr/tembra/mac), notarisée, hors Mac App Store.
- [Politique de confidentialité](https://xprn.dev/fr/tembra/privacy) · [Assistance](https://xprn.dev/fr/tembra/support) · [English](README.md)

## Fonctions

- **Capture immédiate** : démarrage et arrêt depuis l’app, le bouton Action ou le centre de contrôle. Pause et reprise, interruptions gérées, enregistrement inachevé récupéré au lancement suivant.
- **Transcription sur l’appareil** avec la reconnaissance vocale d’Apple (SpeechAnalyzer), lancée seulement à votre demande. Les corrections sont conservées en versions et s’exportent en texte UTF-8.
- **Distinction de deux à quatre voix** avec [FluidAudio](https://github.com/FluidInference/FluidAudio) et le modèle Community-1, elle aussi sur l’appareil. Intervenants renommables, réattribuables et fusionnables.
- **Bibliothèque** : liste chronologique, recherche sans casse ni accents, renommage, lecture, export audio.
- **Sauvegarde et synchronisation iCloud** entre iPhone et Mac, par le conteneur iCloud Drive de l’app : audio dédupliqué par SHA-256, métadonnées versionnées, restauration sans écrasement ni doublon.
- **Verrou Face ID / Touch ID** facultatif, aperçu masqué dans le sélecteur d’apps.
- **App Mac compagnon** : elle partage le noyau de l’iPhone, enregistre depuis la barre des menus et peut rédiger un compte rendu avec ChatGPT grâce à votre propre abonnement, par le moteur Codex livré avec l’app ChatGPT pour Mac. Tembra vérifie que ce moteur est signé par OpenAI, le lance dans un espace séparé sans aucun outil et demande votre accord avant chaque envoi. L’audio n’est jamais envoyé.
- **Langues** : français, anglais, allemand, italien, espagnol, portugais du Brésil et du Portugal.

## Prérequis

- iOS 26 ou plus récent sur iPhone, macOS 26 ou plus récent sur Mac.
- Pour compiler : Xcode 27. [XcodeGen](https://github.com/yonaskolb/XcodeGen) n’est utile qu’après une modification de `project.yml` ; le projet généré est fourni.

## Compiler

```sh
# App iPhone, simulateur, sans signature
xcodebuild -project Tembra.xcodeproj -scheme Tembra -sdk iphonesimulator -configuration Debug \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build

# App Mac et ses tests (aucune fenêtre ne s’ouvre)
xcodebuild -project Tembra.xcodeproj -scheme TembraMac -destination 'platform=macOS' \
  -derivedDataPath build-mac CODE_SIGNING_ALLOWED=NO test

# Tests du noyau
swift test
```

Les identifiants (`ch.joey.tembra…`), le conteneur iCloud et l’équipe de développement de `project.yml` sont ceux de l’app publiée. Pour lancer Tembra sur vos propres appareils, remplacez-les par les vôtres, puis lancez `xcodegen generate`.

Les tests Mac des vrais moteurs font prononcer une courte phrase française par la synthèse vocale du système, la transcrivent et séparent les voix. Le premier lancement télécharge le modèle français d’Apple et les modèles Community-1 (environ 25 Mo).

## Licence

Tembra est publié sous [licence MIT](LICENSE). Les composants tiers gardent leurs propres licences, réunies dans [`Tembra/Resources/Licenses/ThirdPartyNotices.txt`](Tembra/Resources/Licenses/ThirdPartyNotices.txt) et consultables dans l’app (Réglages → Aide → Licences des composants) : FluidAudio (Apache 2.0), le modèle Community-1 (CC BY 4.0), les SDK Google Mobile Ads et UMP sur iPhone, entre autres.

ChatGPT est une marque d’OpenAI. Tembra n’est ni affilié à OpenAI ou Apple, ni approuvé par eux.
