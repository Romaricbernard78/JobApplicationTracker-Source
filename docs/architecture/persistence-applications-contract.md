# Contrat du module métier Persistence.Applications

**Statut :** contrat de référence pour une implémentation progressive ; première tranche ajoutée, non encore validée à l'exécution Windows  
**Branche :** `migration/schema2-integration`  
**Périmètre :** opérations métier Applications et preuves LinkedIn externes  
**Hors périmètre :** initialisation du schéma, choix TEST/PROD, WPF, archives physiques, extraction et orchestration Engine

## 1. Décision d'architecture

Le provider `Modules/Persistence/SQLite/SQLite.psm1` reste une couche technique générique. Il ne connaît ni les candidatures, ni LinkedIn, ni les règles de doublons.

Le futur module métier proposé est :

`Modules/Persistence/Applications/Applications.psm1`

Il utilise le provider SQLite et porte les règles métier actuellement dispersées dans `SuiviCandidatures.ps1`.

Ce module est un **module applicatif importé par le host après sélection et validation de l'environnement DB**. Il n'est pas déclaré comme service Engine dans `Core/module-registry.json` à ce stade. Le démarrage Engine précède actuellement le chargement de la configuration et la sélection du chemin DB ; l'enregistrer comme service Engine risquerait donc de lui fournir un chemin absent ou incorrect.

Le GUI reste responsable du workflow, de l'affichage, de la confirmation humaine et des fichiers. Engine/AnalysisJob restent responsables de l'analyse. La persistance métier est appelée après le merge et après les décisions nécessaires.

## 2. Dépendances et injection du chemin

### 2.1 Dépendances

- PowerShell 7.
- Le module provider `Modules/Persistence/SQLite/SQLite.psm1`.
- PSSQLite chargé par le host avant les appels au provider.
- Une base SQLite existante et explicitement désignée.

Le module métier ne doit pas démarrer WPF, appeler `Initialize-Database`, créer une base, modifier le choix d'environnement, ni lire un chemin global tel que `$script:DbPath`.

### 2.2 Règle de chemin

Chaque commande publique reçoit obligatoirement `-DatabasePath`. Le chemin est transmis au provider, qui le résout et refuse un fichier absent. Il n'existe aucun chemin par défaut, aucune création implicite et aucun fallback vers PROD.

Le host est le seul composant qui connaît `DatabaseEnvironment`, `TestDbPath` et `DbPath`. Après `Load-AppConfig` et validation de l'environnement, il transmet le chemin retenu au workflow.

Les tests d'écriture continuent d'imposer exclusivement le fichier existant `Database/candidatures_test.db`. Aucun test ne doit initialiser, supprimer ou recréer cette base.

## 3. Contrat public proposé

Les noms ci-dessous sont des noms cibles, pas des fonctions déjà implémentées.

| Commande | Entrées principales | Résultat attendu |
|---|---|---|
| `Find-JatApplicationDuplicate` | `DatabasePath`, `Data`, `ExcludeId=0` | Une candidature correspondante ou `$null` |
| `Find-JatPotentialApplicationDuplicate` | `DatabasePath`, `Data`, `ExcludeId=0` | Une candidature potentiellement incomplète ou `$null` |
| `Add-JatApplication` | `DatabasePath`, `Data` | Objet résultat contenant l'ID créé |
| `Update-JatExistingApplication` | `DatabasePath`, `ApplicationId`, `Data` | Objet résultat indiquant les champs complétés |
| `Save-JatLinkedInExternalEvidence` | `DatabasePath`, `Evidence`, `ArchivedHtmlPath` | Objet résultat avec ID et état de l'évidence |
| `Confirm-JatLinkedInEvidenceAssociation` | `DatabasePath`, `ApplicationId`, `AnnouncementLinkId`, `LinkedInData`, `LinkedInUrlFallback`, `HumanConfirmed` | Objet résultat de l'association confirmée |

Toutes les commandes lèvent une exception en cas d'erreur d'accès DB, de validation, de conflit ou d'échec transactionnel. Une erreur ne doit jamais être convertie silencieusement en ID zéro ou en succès apparent.

### 3.1 Données candidature

Le paramètre `Data` reprend le contrat métier actuellement utilisé :

- `Company`
- `JobTitle`
- `Location`
- `Reference`
- `PublishedDate`
- `CandidateDate`
- `Source`
- `Status`
- `RefusalBy`
- `ImportMethod`
- `HtmlFilePath`
- `ApplyUrl`
- `LinkedInUrl`
- `Republished`
- `Clic_postuler`

Les champs non fournis ne sont pas inventés. Le workflow continue de fournir le statut initial `To review` et la date de candidature. La colonne historique `ApplicationDate`, lorsqu'elle existe dans une base héritée, reste alimentée avec `CandidateDate` pour compatibilité. Son absence est normale dans le schéma actuel.

Aucun champ Contract, Salary ou URL générique n'est ajouté au contrat.

### 3.2 Résultats

Les opérations d'écriture retournent des objets explicites, par exemple :

- création : `Success`, `ApplicationId`, `Created`;
- enrichissement : `Success`, `ApplicationId`, `UpdatedFields`;
- preuve : `Success`, `AnnouncementLinkId`, `Outcome` (`CreatedPending`, `RefreshedPending`, `AlreadyPending`, `AlreadyLinked`);
- association : `Success`, `ApplicationId`, `AnnouncementLinkId`, `Company`, `Source`.

Ces formes sont indicatives ; les noms finaux doivent être figés dans les tests de contrat avant l'implémentation.

## 4. Règles par opération

### 4.1 Recherche de doublon exact

Conserver la règle historique : comparaison exacte des six champs `Company`, `JobTitle`, `Location`, `Reference`, `PublishedDate`, `Source`, après Trim, sans distinction de casse (OrdinalIgnoreCase). Le nom de fichier HTML ne participe pas à l'identité. `ExcludeId` exclut une ligne précise.

La commande est en lecture seule et retourne la première correspondance selon un ordre déterministe explicite (à fixer pendant l'implémentation, idéalement `ORDER BY Id`). Elle ne crée ni ne fusionne aucune ligne.

### 4.2 Recherche de doublon potentiel

Conserver la règle historique : même `JobTitle` et même `Source` (comparaison Trim / OrdinalIgnoreCase), avec au moins un champ incomplet parmi `Company`, `Location`, `Reference`, `PublishedDate` dans la nouvelle donnée ou dans la ligne existante. `ExcludeId` est respecté.

La commande ne décide jamais de l'enrichissement. Le workflow demande explicitement à l'utilisateur s'il souhaite enrichir l'enregistrement trouvé.

### 4.3 Création de candidature

L'INSERT et la récupération de l'ID doivent être atomiques sur une même connexion et dans une même transaction. Ne plus faire un INSERT suivi d'un SELECT par combinaison de champs : deux candidatures concurrentes peuvent partager ces valeurs et le SELECT peut retourner le mauvais ID.

Utiliser l'ID SQLite généré sur la même connexion (par exemple `last_insert_rowid()`) avant le commit. Si l'INSERT, la lecture de l'ID ou le commit échoue, rollback et exception. Une seule candidature est créée.

### 4.4 Enrichissement

Compléter uniquement les champs actuellement vides : `Company`, `Location`, `Reference`, `PublishedDate`, `ApplyUrl`, `LinkedInUrl`. Pour chacun, NULL ou chaîne vide après Trim est considéré vide. Une valeur déjà renseignée ne doit jamais être remplacée.

Ne pas changer JobTitle, Source, CandidateDate, Status, ImportMethod ou HtmlFilePath par cette opération. Retourner un objet `Success`, `ApplicationId`, `Updated` et `UpdatedFields` (liste des seuls champs effectivement complétés). Si aucun champ n'est complété, retourner `Updated=false` et une liste vide sans modifier `UpdatedAt`. Une candidature inexistante provoque une erreur explicite. L'ensemble lecture/enrichissement est exécuté dans une transaction provider afin de ne pas séparer la vérification des champs vides de leur mise à jour.

### 4.5 Enregistrement de la preuve LinkedIn en attente

Cette commande `Save-JatLinkedInExternalEvidence` ne fait qu'enregistrer ou rafraîchir une preuve. Son API reçoit `DatabasePath`, `Evidence` et `ArchivedHtmlPath`. Elle ne lie jamais une preuve à une candidature et ne reçoit donc pas de paramètre `Application`.

Règles :
- `SecondarySource='LinkedIn'`;
- `RelationshipType='ExternalJobListing'`;
- état initial `Pending`;
- `ApplicationId=NULL`;
- conserver `PartnerUrl`, `PartnerUrlKey`, `SecondaryUrl` et `EvidenceHtmlPath`;
- si une preuve Pending existe déjà sans application, rafraîchir les métadonnées manquantes selon la règle historique COALESCE, sans remplacer le premier chemin d'archive ;
- si la preuve est déjà liée, ne pas la modifier ;
- ne jamais créer une seconde candidature.

Le traitement d'une clé qui correspond à plusieurs lignes existantes doit être explicite : retourner un conflit et ne modifier aucune ligne, plutôt que choisir arbitrairement une ligne. Ajouter un test de données ambiguës.

**Concurrence :** l'opération démarre une transaction avec `Start-JatSQLiteTransaction` avant la lecture de la clé. Le comportement de verrouillage immédiat de `BeginTransaction()` a été observé et validé par le test provider de contention. Cela sérialise les écritures concurrentes avant le couple SELECT/INSERT dans le provider actuel. L'index de schéma reste non unique ; aucune contrainte ni DDL n'est ajoutée ici. Le test métier vérifie l'ambiguïté historique en retournant un conflit sans mutation.

### 4.6 Confirmation de l'association LinkedIn

Cette opération `Confirm-JatLinkedInEvidenceAssociation` reçoit `DatabasePath`, `ApplicationId`, `AnnouncementLinkId`, `LinkedInData`, `LinkedInUrlFallback` facultatif et `HumanConfirmed` obligatoire. Elle est appelée uniquement après une réponse positive explicite de l'utilisateur dans le workflow. Le paramètre obligatoire `-HumanConfirmed` est une garde contre un appel accidentel ; il ne remplace pas la confirmation UI et ne constitue pas un mécanisme de sécurité autonome.

Dans une seule transaction :
1. vérifier que la candidature cible existe ;
2. refuser une source vide ou `LinkedIn` ;
3. compléter uniquement `Company`, `Location` et `LinkedInUrl` s'ils sont vides ;
4. retrouver les valeurs finales nécessaires à l'évidence ;
5. lier uniquement une ligne `AnnouncementLinks` de source secondaire LinkedIn, d'état `Pending` ou `Linked`, et non attribuée ou déjà attribuée à cette même candidature ;
6. renseigner `ApplicationId`, `PrimarySource`, `PartnerName`, passer à `Linked` ;
7. vérifier qu'une seule ligne d'évidence a été liée, puis commit.

Si la preuve est absente, d'un autre type, déjà affectée à une autre candidature, ou si une étape échoue : rollback complet et exception. Une nouvelle tentative sur la même candidature doit rester idempotente. Les deux chemins d'archives restent inchangés.

Le refus de l'utilisateur ne doit jamais appeler cette commande : la preuve demeure Pending et non attribuée.

## 5. Frontières transactionnelles

| Opération | Transaction | Effets attendus |
|---|---|---|
| Recherche de doublons | Non, lecture seule | Aucun |
| Création candidature | Oui | INSERT + récupération ID atomiques |
| Enrichissement | Oui | UPDATE conditionnel des seuls champs vides |
| Sauvegarde preuve Pending | Oui | Lecture + INSERT/UPDATE cohérents |
| Confirmation association | Oui | Enrichissement + liaison de preuve atomiques |

Le provider ferme et libère la connexion à la fin de chaque transaction. Toute exception pendant une commande transactionnelle provoque le rollback automatique prévu par le provider. Le module métier reste responsable d'appeler explicitement Commit ou Rollback dans un bloc try/catch/finally.

Les transactions n'incluent pas les fichiers HTML. Le système de fichiers et SQLite ne partagent pas de transaction distribuée : le workflow archive les fichiers et passe leurs chemins au module métier. Une erreur DB ne doit pas conduire le module à supprimer ou déplacer une archive.

## 6. Répartition des responsabilités

### Host / GUI
- charge PSSQLite et le provider ;
- sélectionne TEST/PROD via la configuration existante ;
- valide et injecte le chemin DB explicite ;
- importe le module métier après initialisation de la configuration ;
- gère les dialogues et confirmations ;
- gère les archives physiques ;
- appelle les commandes métier après le merge et au bon moment du workflow.

### Engine / AnalysisJob / RecordMerger
- analyse et retourne des données structurées ;
- ne crée pas de candidature ;
- ne confirme aucune association utilisateur ;
- ne choisit pas le chemin de base ;
- le callback Engine `Persist` reste hors de ce flux métier : il ne doit pas être utilisé pour contourner le merge ou la confirmation humaine.

### Persistence.Applications
- applique les règles métier SQL décrites ici ;
- utilise exclusivement le chemin injecté ;
- gère transactions, validations, conflits et résultats ;
- ne dépend ni de WPF, ni du contenu HTML brut, ni de l'arborescence d'archives.

### Persistence.SQLite
- reste un provider technique ;
- ne connaît pas les règles métier ;
- ne sélectionne aucun environnement ;
- ne crée pas implicitement de base.

## 7. Plan de tests avant remplacement du code historique

Créer des tests isolés du module métier, sans dot-source du point d'entrée WPF. Ils doivent utiliser exclusivement le fichier TEST existant, avec marqueurs uniques et nettoyage limité aux lignes créées par le run.

### Tests de contrat et provider
- chemin DB obligatoire, fichier absent refusé, aucun fichier créé ;
- transmission des paramètres SQL ;
- commit, rollback, rollback automatique sur erreur ;
- réutilisation d'un contexte fermé refusée ;
- transaction active et connexion libérées après succès/échec.

### Tests métier
1. doublon exact : six champs, Trim/casse, ExcludeId ;
2. doublon potentiel : titre/source et champs incomplets ;
3. création : ID retourné par la même transaction, une seule ligne ;
4. enrichissement : champs vides complétés, champs existants préservés ;
5. preuve LinkedIn : création Pending, refresh idempotent, premier chemin d'archive préservé ;
6. preuve déjà liée : aucune modification ;
7. clé ambiguë : conflit, aucune modification ;
8. refus humain : aucune commande d'association appelée, preuve Pending ;
9. confirmation : cible externe acceptée, cible LinkedIn refusée ;
10. association : Company/Location/LinkedInUrl uniquement si vides, deux chemins d'archives préservés ;
11. preuve affectée à une autre candidature : rollback intégral ;
12. répétition de la confirmation sur la même cible : résultat idempotent ;
13. erreur injectée à chaque étape critique : rollback et ressources libérées ;
14. concurrence sur une même PartnerUrlKey, uniquement après définition du mécanisme de verrouillage/contrainte.

Le test métier existant `Tests/Persistence/Test-PersistenceBusiness.ps1` constitue le comportement de référence initial (9 scénarios validés), mais il teste encore les fonctions extraites de `SuiviCandidatures.ps1`. Il faudra créer une suite dédiée au nouveau module et conserver une phase de comparaison/parité avant suppression des anciennes fonctions.

## 8. Migration progressive

1. Implémenter le module métier à côté des fonctions historiques, sans changer le flux GUI.
2. Ajouter les tests du module et reproduire les 9 scénarios métier validés, puis les nouveaux cas de conflit/ID/rollback.
3. Exécuter les tests provider et métier sur la base TEST existante ; aucune écriture PROD.
4. Comparer les résultats nouveau module / fonctions historiques sur des fixtures identiques.
5. Basculer une opération à la fois dans le GUI, avec fallback historique disponible.
6. Valider les scénarios Windows réels et les archives.
7. Supprimer les anciennes fonctions uniquement après parité démontrée et revue.
8. Ne pas désactiver `NeedsLegacyFallback` dans le cadre de ce chantier de persistance.

## 9. Points restant à décider avant implémentation

- API finale du résultat des opérations (noms/propriétés et erreurs typées).
- Stratégie de concurrence pour `Save-JatLinkedInExternalEvidence` et existence éventuelle de doublons historiques sur `PartnerUrlKey`.
- Support exact de `BEGIN IMMEDIATE` par la version actuelle de PSSQLite/provider, à vérifier expérimentalement sans écrire dans PROD.
- Ordre de chargement/import du module métier dans le host après `Load-AppConfig`.
- Comportement souhaité si une création de candidature est relancée après un commit réussi mais avant que le GUI ait reçu l'ID (clé d'idempotence applicative éventuelle).

**Aucun code de production n'est modifié par ce document. Aucune base, archive ou configuration locale n'est touchée.**


## 10. État de l'implémentation progressive

Première tranche ajoutée à côté du code historique :
- Find-JatApplicationDuplicate
- Find-JatPotentialApplicationDuplicate
- Add-JatApplication

Ces trois commandes sont exposées par Modules/Persistence/Applications/Applications.psm1. Le module importe le provider par chemin relatif, reçoit DatabasePath explicitement et ne sélectionne aucun environnement. Les recherches conservent les comparaisons historiques Trim / OrdinalIgnoreCase et un ordre déterministe Id ASC. La création utilise une transaction provider, détecte la présence éventuelle de la colonne héritée ApplicationDate, puis récupère last_insert_rowid() sur la même connexion avant commit.

Test dédié ajouté : Tests/Persistence/Test-PersistenceApplications-FirstTranche.ps1. Il exige -ExecuteWrites pour lancer les scénarios avec écriture, impose le chemin exact Database/candidatures_test.db, crée une ligne marquée par GUID et ne nettoie que l'ID créé par le test. Il couvre la création/ID, doublon exact, ExcludeId et doublon potentiel. Le test doit encore être exécuté sur Windows avant de considérer cette tranche validée.

Non implémenté dans cette tranche : enrichissement, sauvegarde de preuve LinkedIn, confirmation d'association et tests de parité complets. Les fonctions historiques et le flux GUI restent inchangés.


### 10.1 Deuxième tranche : enrichissement d'une candidature existante

La commande `Update-JatExistingApplication` est maintenant implémentée dans `Modules/Persistence/Applications/Applications.psm1`, à côté des trois commandes de la première tranche. Elle reçoit `DatabasePath`, `ApplicationId` et `Data`, ouvre une transaction, vérifie l'existence de la cible, puis ne met à jour que les champs autorisés qui sont vides en base et non vides dans les données entrantes. Les valeurs entrantes sont Trim. Si aucun champ n'est à compléter, aucune instruction UPDATE n'est exécutée.

Le test dédié `Tests/Persistence/Test-PersistenceApplications-Update.ps1` impose le fichier TEST existant, refuse PROD et exige `-ExecuteWrites`. Il crée une fixture unique, vérifie l'enrichissement sélectif, la préservation des champs existants et non ciblés, l'idempotence séquentielle, le rejet d'un ID inexistant, puis supprime uniquement sa fixture. Ce test n'a pas encore été exécuté sur le poste Windows ; aucune validation runtime de cette deuxième tranche n'est revendiquée.


### 10.2 Troisième tranche : preuve LinkedIn en attente

La commande `Save-JatLinkedInExternalEvidence` est ajoutée au module. Elle exige une clé normalisée et une PartnerUrl, démarre la transaction provider avant la recherche, et limite les lignes candidates à `SecondarySource='LinkedIn'` et `RelationshipType='ExternalJobListing'`. Une clé ambiguë (plus d'une ligne) provoque une exception et un rollback. Une ligne déjà liée ou non Pending est laissée intacte. Une seule ligne Pending non attribuée peut être complétée avec les métadonnées manquantes ; les valeurs existantes et le premier EvidenceHtmlPath sont préservés. Si aucune ligne n'existe, une ligne Pending non attribuée est insérée et son ID est récupéré dans la même transaction. Aucun fichier archive n'est créé ou modifié par cette commande.

Test dédié : `Tests/Persistence/Test-PersistenceApplications-LinkedInEvidence.ps1`. Il vérifie la création Pending, le rafraîchissement sélectif, la protection des preuves liées/non Pending et le conflit sur clé ambiguë. Le test n'a pas encore été exécuté sur Windows.


### 10.3 Quatrième tranche : confirmation d'association

La commande `Confirm-JatLinkedInEvidenceAssociation` est ajoutée au module. Elle exige `HumanConfirmed=true`, ouvre une transaction provider, vérifie la candidature (existence, source non vide et différente de LinkedIn), vérifie l'évidence par ID (source LinkedIn, relation ExternalJobListing, statut Pending ou Linked, non attribuée ou déjà attribuée à la même candidature), puis complète uniquement Company, Location et LinkedInUrl vides. Elle relit Company/Source finaux et lie l'évidence en une seule transaction. Une cible ou évidence invalide provoque rollback complet. Une répétition sur la même candidature reste permise et idempotente pour les champs métier.

Test ajouté : `Tests/Persistence/Test-PersistenceApplications-Association.ps1`. Il vérifie la garde de confirmation, la liaison réussie, la préservation des champs déjà renseignés, l'idempotence, le rejet d'une candidature LinkedIn, d'une preuve attribuée ailleurs, d'une source/relation/statut incorrects, le rollback des enrichissements si la validation de preuve échoue et les identifiants absents. Test non encore exécuté sur Windows.
