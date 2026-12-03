# Communication avec l’extension Chrome

## État de l’implémentation

Le module applicatif `Communication.Chrome` est un service du noyau. Il démarre un serveur nommé Windows Pipe local, limité à la session de l’utilisateur courant. Le service ne réalise pas la capture des pages : cette responsabilité appartient à l’extension Chrome.

Le flux applicatif actuellement implémenté est le suivant :

1. Le moteur démarre `Communication.Chrome`.
2. Un composant externe autorisé à utiliser le pipe se connecte comme client et transmet un message JSON.
3. Le service vérifie que le message n’est pas vide, qu’il respecte la limite de taille et que la file n’est pas pleine.
4. Le service place le message dans une file d’attente.
5. Le GUI récupère les messages au moyen du callback fourni par le moteur.
6. Le GUI transmet les opérations nécessaires au noyau via `SubmitEngineRequest`.

Le module de communication ne connaît donc ni les règles de capture ni les règles métier d’extraction et d’association.

## Contrat de transport actuel

- Nom du pipe par défaut : `JobApplicationTracker_<SID utilisateur normalisé>`.
- Transport : Windows Named Pipes, mode octet.
- Accès : `PipeOptions.CurrentUserOnly`.
- Une connexion transporte un message JSON terminé par un saut de ligne.
- Une connexion est traitée pour un seul message, puis fermée.
- Taille maximale d’un message : 1 Mio.
- Capacité maximale de la file : 100 messages.
- Le message doit être un objet JSON et contenir une propriété `action` non vide.
- Accusé de réception positif : `{"status":"queued"}`.
- Les erreurs de transport renvoient un objet JSON avec `status: "error"` et un message explicatif.

Exemple de message minimal :

```json
{"action":"capture","path":"C:\\captures\\annonce.htm"}
```

La propriété `path` de cet exemple n’est pas imposée par le transport : elle doit être définie par le contrat fonctionnel partagé avec le composant externe.

## Limite importante : le pont avec Chrome n’est pas livré ici

Le JavaScript d’une extension Chrome ne peut pas ouvrir directement un Windows Named Pipe. Il faut donc un composant intermédiaire exécuté sur Windows pour relier l’extension au pipe applicatif. Deux solutions envisageables sont :

- un hôte Native Messaging déclaré dans le manifeste de l’extension ;
- un petit service local HTTP/WebSocket qui relaie les messages vers le pipe.

Aucun de ces ponts, ni le code source de l’extension Chrome, n’est inclus dans cette implémentation applicative. Le fonctionnement de bout en bout avec Chrome n’est donc pas encore validé.

## Sens des échanges

À ce stade, le transport reçoit des messages externes et les remet au GUI. L’accusé `queued` confirme uniquement la mise en file : il ne confirme ni le traitement de la capture ni son enregistrement.

La fonction applicative `Send-JatEngineChromeMessage` utilise actuellement le même pipe pour injecter un message dans la file consommée par le GUI. Malgré son nom, elle ne constitue pas un canal sortant vers l’extension Chrome.

Un véritable échange bidirectionnel — notamment une réponse métier du GUI vers l’extension — nécessitera un protocole complémentaire avec identifiant de corrélation, réponse différée et gestion des délais/erreurs. Il ne faut pas considérer cette capacité comme implémentée aujourd’hui.

## Responsabilités

| Composant | Responsabilité |
| --- | --- |
| Extension Chrome (externe) | Détecter la page et effectuer la capture selon son propre code |
| Pont Windows (à intégrer) | Relayer les messages entre l’extension et le Named Pipe |
| `Communication.Chrome` | Transport IPC local, validation minimale et mise en file |
| `Engine` | Démarrage/arrêt des services et routage des demandes vers le noyau |
| `Interface.GUI` | Interaction utilisateur et transmission des demandes au noyau |
| Modules métier | Extraction, analyse et association des annonces |

## Critères de validation de l’intégration complète

L’intégration ne pourra être déclarée terminée qu’après avoir :

1. récupéré le code et le manifeste réels de l’extension ;
2. choisi le mécanisme de pont compatible avec cette extension ;
3. défini précisément les messages, leurs identifiants et les réponses attendues ;
4. testé une capture réelle depuis Chrome jusqu’au GUI ;
5. vérifié le comportement en cas de doublon, de file pleine, de fermeture de l’application et de délai dépassé ;
6. testé, si nécessaire, le trajet retour de l’application vers l’extension.
