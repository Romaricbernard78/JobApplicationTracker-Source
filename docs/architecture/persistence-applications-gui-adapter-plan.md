# Plan d'adaptation du host GUI — Persistence.Applications

Date : 31/12/2026  
Branche : `migration/schema2-integration`  
Statut : conception uniquement — aucun changement du code de production.

## 1. Objectif et limites

Raccorder progressivement `Modules/Persistence/Applications/Applications.psm1` au host WPF, après validation du choix d'environnement et du chemin SQLite. Le GUI reste propriétaire des dialogues, de la confirmation humaine, des archives physiques et de l'orchestration. Le module métier reste propriétaire des opérations SQL explicitement couvertes par son contrat.

Hors périmètre : migration Engine/AnalysisJob, retrait de `NeedsLegacyFallback`, changement de schéma, migration globale des écritures, opérations France Travail/Hellowork et Davidson, déplacement/suppression d'archives, refonte WPF.

## 2. Initialisation et adaptateur

- Importer le module métier après `Load-AppConfig`, lorsque `$script:DbPath` est déterminé, et après vérification que le fichier attendu existe.
- Ne pas l'enregistrer comme service Engine : Engine démarre avant la sélection TEST/PROD.
- Conserver un chemin explicite dans une variable host dédiée (par exemple `$script:ApplicationsDatabasePath`) et le passer à chaque commande. Ne pas faire dépendre le module d'un global ou d'un basculement d'environnement interne.
- Importer le module avec `-ErrorAction Stop`. Si l'import échoue, conserver le workflow historique et journaliser clairement l'échec ; ne pas basculer silencieusement entre DB.
- L'adaptateur host doit vérifier les résultats structurés et propager les exceptions. Il ne doit pas masquer une erreur SQLite comme un succès.

## 3. Contrats de retour à respecter

| Commande | Retour documenté | Traitement host |
|---|---|---|
| `Find-JatApplicationDuplicate` | ligne correspondante ou `$null` | conserver les branches d'avertissement/blocage actuelles |
| `Find-JatPotentialApplicationDuplicate` | ligne correspondante ou `$null` | conserver la confirmation WPF actuelle |
| `Add-JatApplication` | objet `Success, ApplicationId, Created` | exiger `Success -eq $true` et un ID positif ; ne pas comparer l'objet à zéro |
| `Update-JatExistingApplication` | objet `Success, ApplicationId, Updated, UpdatedFields` | vérifier `Success`; garder le message GUI et les archives inchangés |
| `Save-JatLinkedInExternalEvidence` | objet `Success, Action, AnnouncementLinkId, Status` | vérifier `Success` et ID positif ; supprimer le SELECT de relecture seulement après parité validée |
| `Confirm-JatLinkedInEvidenceAssociation` | objet `Success, ApplicationId, AnnouncementLinkId, UpdatedFields` | appeler uniquement après le clic explicite Oui ; fournir `HumanConfirmed = $true` à cet endroit uniquement |

Les fonctions lèvent des exceptions sur les échecs de validation/SQL. Les exceptions doivent être prises au même niveau que les `try/catch` GUI actuels afin de préserver les messages et le comportement de reprise.

## 4. Ordre de bascule proposé

### Phase A — lectures de doublons

1. Ajouter des tests de parité entre anciennes fonctions et nouvelles commandes, sur des jeux de données temporaires isolés : zéro résultat, une correspondance, plusieurs correspondances, espaces/casse, ExcludeId, champs incomplets et champs complets.
2. Attention : les requêtes legacy ne définissent pas d'ordre SQL, alors que le nouveau module trie par `Id ASC`. Décider explicitement du comportement attendu si plusieurs lignes correspondent ; ne pas considérer la parité comme acquise avant test.
3. Remplacer ensuite les appels des parcours d'import principal et d'ajout manuel. Pour le parcours d'édition, remplacer uniquement les deux lectures de doublons ; conserver `Update-ApplicationFields`, qui n'est pas couverte par le contrat Persistence.Applications.

### Phase B — création d'une candidature

1. Dans le parcours d'import principal, remplacer `Add-Application` par `Add-JatApplication` via l'adaptateur.
2. Adapter le consommateur du retour : lire `.Success` et `.ApplicationId`; préserver la branche d'échec actuelle.
3. Couvrir les associations LinkedIn post-création avec tests d'intégration GUI/host avant de considérer la phase validée.
4. Le parcours d'ajout manuel a une contrainte distincte : le HTML est déplacé vers l'archive avant l'insertion. Ne pas le basculer dans cette phase sans définir et tester la conduite à tenir si l'insertion échoue après le déplacement (restauration du fichier, conservation de l'archive ou procédure de reprise). Le module métier ne gère pas les fichiers.

### Phase C — enrichissement et preuve LinkedIn

1. Remplacer `Update-ExistingApplication` dans le seul parcours d'enrichissement d'import par `Update-JatExistingApplication`. Ne pas confondre avec `Update-ApplicationFields` utilisé par l'édition manuelle.
2. Remplacer `Save-LinkedInExternalEvidence` par `Save-JatLinkedInExternalEvidence`, puis consommer directement `AnnouncementLinkId`.
3. Remplacer la confirmation par `Confirm-JatLinkedInEvidenceAssociation` après la confirmation WPF uniquement. Garder la preuve Pending en cas de refus.
4. Tester les deux branches de confirmation : association vers une candidature existante et association vers la candidature nouvellement créée. Préserver les deux chemins d'archives.

## 5. Parcours spécialisés à conserver hors bascule générique

- France Travail/Hellowork : `Save-FranceTravailPartnerEvidence` et recherche spécialisée du partenaire.
- Davidson : fonctions `Save-LinkedInDavidsonEvidence` / `Link-PendingLinkedInEvidence`.
- Cibles externes spécialisées : `Find-ExternalLinkedInTargetApplication` et autres règles de découverte/association.
- Édition manuelle des champs : `Update-ApplicationFields`.
- Initialisation et migration de schéma : `Initialize-Database`.

Ces parcours ne doivent pas être redirigés vers les commandes génériques sans audit de leur contrat métier propre.

## 6. Matrice minimale de tests avant chaque bascule

- Tests de contrat host : chemin DB explicite, fichier absent refusé, module/provider indisponible, erreur SQL propagée, résultat nul/objet mal formé refusé.
- Doublons : comparer ancien/nouveau, y compris plusieurs correspondances et ExcludeId.
- Création : ID positif, échec sans faux succès, champs et valeurs par défaut préservés.
- Enrichissement : champs vides complétés, champs existants préservés, idempotence.
- Evidence : Pending créé/rafraîchi, premier chemin d'archive préservé, déjà liée/non Pending inchangée, ambiguïté refusée.
- Association : refus humain laisse Pending, Oui appelle la commande, cible LinkedIn refusée, conflit et rollback, répétition idempotente.
- Archives : vérifier que les deux chemins restent présents et inchangés.
- TEST/PROD : tests automatisés exclusivement sur `candidatures_test.db`; aucune initialisation/réinitialisation. Aucun test sur PROD.

## 7. Critères d'acceptation et garde-fous

Une phase est acceptée uniquement après :
1. revue du diff ;
2. tests unitaires/contrat pertinents ;
3. exécution Windows communiquée par l'utilisateur sur la base TEST ;
4. vérification de l'état de la DB et du nettoyage des fixtures ;
5. mise à jour de la fiche de suivi.

Aucune suppression des fonctions historiques avant parité démontrée. `NeedsLegacyFallback` reste activé. Aucune bascule automatique vers PROD, aucune écriture DB par l'assistant, aucune modification du GUI avant validation explicite de la phase de conception.

## 8. Prochaine action

Avant le premier changement de code, définir les tests de parité des deux commandes de doublons et résoudre le cas des correspondances multiples. Ensuite seulement, proposer un petit adaptateur host et un premier changement limité aux lectures de doublons de l'import principal, avec fallback historique contrôlé.
