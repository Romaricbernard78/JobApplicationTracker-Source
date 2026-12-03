# Communication avec l’extension Chrome

## Composants présents dans le dépôt

L’intégration Chrome existe déjà dans le dépôt, sous `ChromeExtension/ChromeExtension_JobTracker`. Elle comprend :

- l’extension Chrome Manifest V3 (`manifest.json`, `popup.html`, `popup.js`) ;
- l’hôte Native Messaging Windows (`NativeMessagingHost.cs`) ;
- le script d’installation et de compilation (`Install-NativeMessagingHost.ps1`) ;
- le module applicatif `Modules/Communication/Chrome/Chrome.psm1`.

Le module `Communication.Chrome` reste un service du noyau : il ne capture pas les pages et ne contient pas de logique métier. La capture est effectuée par l’extension ; l’hôte Native Messaging fait le relais local vers le Named Pipe ; le GUI consomme ensuite la demande via le callback fourni par le moteur.

## Flux de capture réellement implémenté

1. L’utilisateur clique sur l’action de l’extension Chrome.
2. `popup.js` lit l’onglet HTTP/HTTPS actif et sérialise le DOM. Le code conserve les blocs JSON-LD, retire les scripts exécutables, nettoie plusieurs champs personnels et sérialise les Shadow DOM ouverts accessibles.
3. L’extension ajoute les métadonnées `jat-source-url` et `jat-captured-at`, puis enregistre le HTML dans le sous-dossier Chrome Downloads `JobApplicationTracker`.
4. L’extension attend la fin effective du téléchargement et récupère le chemin local du fichier.
5. Elle appelle `chrome.runtime.sendNativeMessage` avec le nom d’hôte `com.jobapplicationtracker.bridge` et le message `{ action: "capture", path: "..." }`.
6. `NativeMessagingHost.cs` lit le protocole Native Messaging (longueur binaire sur 4 octets, puis JSON UTF-8), vérifie l’action, le chemin autorisé et l’extension `.htm/.html`.
7. L’hôte se connecte au Named Pipe `JobApplicationTracker_<SID utilisateur normalisé>` et transmet le message JSON sur une ligne.
8. Si le pipe n’est pas disponible, l’hôte démarre le script PowerShell configuré après quelques tentatives, puis réessaie la connexion.
9. `Communication.Chrome` reçoit le message, contrôle sa taille et la capacité de la file, puis répond `{"status":"queued"}`. Pendant l’arrêt de l’application, le service refuse les nouvelles captures avec `{"status":"shutting_down"}`.
10. Le GUI récupère la demande et la transmet au moteur. L’analyse métier reste ensuite orchestrée par les modules maîtres.

Si le Native Messaging Host est indisponible ou échoue, l’extension conserve le fichier HTML téléchargé et affiche l’erreur à l’utilisateur.

## Contrats et paramètres à maintenir cohérents

| Élément | Valeur / règle |
| --- | --- |
| Native Messaging host name | `com.jobapplicationtracker.bridge` |
| Named Pipe | `JobApplicationTracker_<SID utilisateur normalisé>` |
| Action actuelle | `capture` |
| Chemin transmis | Chemin absolu du HTML téléchargé |
| Dossier de téléchargement attendu | Dossier `JobApplicationTracker` configuré dans l’installateur |
| Extensions de fichier autorisées par l’hôte | `.htm`, `.html` |
| Taille maximale d’un message Native Messaging | 1 Mio |
| Taille maximale d’un message Named Pipe | 1 Mio |
| Capacité de la file applicative | 100 messages |
| Accusé positif | `{"status":"queued"}` |
| Arrêt en cours | `{"status":"shutting_down"}` ; la capture n’est pas mise en file |

L’installateur génère `host-config.json` avec le chemin du script principal, le dossier de téléchargement autorisé et le chemin de `pwsh.exe`. Il compile ensuite `NativeMessagingHost.cs`, génère le manifeste Native Messaging avec l’ID réel de l’extension dans `allowed_origins`, puis enregistre ce manifeste dans la clé Chrome du registre utilisateur.

## Limites fonctionnelles connues

- Le contenu des Shadow DOM fermés n’est pas accessible à l’extension et peut donc manquer dans la capture.
- Le nettoyage des données personnelles couvre des champs et paramètres identifiés par le code ; il ne constitue pas une garantie d’anonymisation exhaustive.
- L’accusé `queued` confirme uniquement la mise en file dans l’application. Il ne garantit pas que l’analyse soit terminée ni que la capture ait été enregistrée en base.
- Le pump GUI ne dépile aucune capture tant qu’une fenêtre modale ou une MessageBox est ouverte. Le dialogue d’import possède en plus un verrou de cycle de vie explicite ; les captures reçues pendant l’import restent en file et sont reprises après fermeture du dialogue.
- À la fermeture, l’application fige d’abord l’entrée Chrome, puis identifie les chemins encore en file. Le nettoyage des fichiers temporaires `.htm` et `.html` préserve ces captures en attente ; elles restent disponibles dans le dossier de téléchargement après fermeture.
- Le transport actuel est principalement entrant (extension vers application). `Send-JatEngineChromeMessage` pousse un message dans la file consommée par le GUI ; ce n’est pas une réponse sortante vers Chrome.
- Le protocole actuel ne définit pas d’identifiant de corrélation ni de réponse métier différée vers l’extension. Une communication réellement bidirectionnelle demandera une évolution explicite du protocole.

## Validation à effectuer sur une installation réelle

Les tests d’architecture du dépôt vérifient le démarrage du service, le Named Pipe en conditions réelles de test, la mise en file, l’instantané non destructif des captures en attente, le gel de l’entrée à l’arrêt et le routage GUI/moteur. Un test Windows supplémentaire compile `NativeMessagingHost.cs`, lui transmet un vrai message Native Messaging encadré par sa longueur binaire, vérifie le relais Named Pipe et contrôle le rejet d’un chemin hors du dossier autorisé. Ces tests ne remplacent pas un test réel dans Chrome avec l’extension déployée et le Native Messaging Host inscrit dans le registre.

La validation de bout en bout doit notamment couvrir :
1. l’installation de l’extension non empaquetée et la récupération de son ID ;
2. l’exécution de `Install-NativeMessagingHost.ps1` avec cet ID et les chemins réels de l’application et du dossier de téléchargement ;
3. une capture Chrome avec l’application déjà ouverte ;
4. une capture Chrome alors que l’application est fermée, afin de vérifier son démarrage automatique ;
5. les erreurs de téléchargement, de Native Messaging, de pipe indisponible et de file pleine ;
6. la prise en charge effective de la capture par le GUI et le lancement de l’analyse ;
7. une capture reçue pendant qu’un dialogue d’import ou une MessageBox est ouvert, puis son traitement après fermeture du dialogue.
