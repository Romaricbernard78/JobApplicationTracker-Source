# Architecture modulaire JAT — migration vers le modèle maître/enfants

## Objectif

Faire évoluer l'application sans interrompre le fonctionnement existant et sans toucher aux bases de données ni aux archives de candidatures.

Le moteur central (Engine) reste le seul orchestrateur. Il sélectionne les modules maîtres, contrôle l'exécution des modules enfants, centralise les échanges d'informations entre domaines et transmet les résultats à l'interface.

## Architecture cible

- **Core / Engine** : cycle de vie, orchestration, échanges inter-modules, gestion des erreurs, reprise après validation et persistance via le callback du noyau.
- **Core / ModulePlanner** : analyse les caractéristiques de la capture et produit un plan composé de modules maîtres uniquement.
- **Core / ModuleManager** : charge et valide le registre, vérifie les relations maître/enfant et résout les chemins.
- **Core / Contracts** : contrats communs des résultats, requêtes de service et demandes de validation.
- **Master.Extraction** : coordonne les modules d'extraction spécialisés.
- **Master.Association** : coordonne les recherches d'association, en privilégiant les URL stables et en utilisant la comparaison de contenu comme solution secondaire.
- **Interface.GUI** : interface utilisateur et points de validation. Elle ne réalise pas elle-même les extractions.
- **Communication.Chrome** : communication bidirectionnelle avec l'extension. La capture de page reste effectuée par l'extension Chrome.
- **Modules enfants** : traitements spécialisés, sans accès direct à SQLite et sans décision d'association automatique.

## Règles d'architecture

1. L'Engine appelle les maîtres, pas les enfants métier directement.
2. Un maître appelle uniquement ses enfants déclarés dans le registre.
3. Les échanges entre deux maîtres passent par l'Engine. Un maître ne charge jamais directement un autre maître.
4. Une dépendance technique (Dependencies) n'est pas une relation hiérarchique. La hiérarchie est décrite par Role, ParentId et ChildModules.
5. Les modules retournent des données conformes aux contrats. Ils ne modifient pas la base SQLite.
6. L'Engine conserve les résultats par identifiant de module et les met à disposition des étapes suivantes.
7. Une décision humaine suspend le traitement. L'Engine doit pouvoir reprendre avec le même identifiant de traitement et les résultats déjà produits.
8. Une capture ne doit pas démarrer un deuxième traitement interactif tant que le précédent attend une validation.
9. Les maîtres sont exécutés séquentiellement par défaut. Le parallélisme ne sera introduit que pour des enfants indépendants et après tests.
10. Aucune association LinkedIn / site employeur n'est automatique. Les résultats restent des candidats tant que l'utilisateur n'a pas confirmé.
11. Les deux archives HTML sont préservées lors d'une association confirmée.
12. La persistance reste sous la responsabilité du noyau et de son callback.

## Registre hiérarchique — schéma 2

Chaque entrée du registre possède les champs historiques Id, Name, Type, Path, Enabled, Priority et Dependencies.

Le schéma 2 ajoute :

- Role: Master, Child ou Service.
- ParentId: obligatoire pour Child, interdit pour les autres rôles.
- ChildModules: liste facultative des identifiants enfants déclarés par un Master.

Type décrit le domaine fonctionnel (Extraction, Association, Interface, Communication). Role décrit la place du module dans l'architecture.

Les registres schéma 1 restent acceptés pendant la migration afin de préserver la compatibilité.

## Cycle d'une capture

1. L'extension Chrome capture la page.
2. Communication.Chrome transmet la référence de capture à l'application.
3. L'Engine vérifie et normalise le contexte de capture.
4. Le ModulePlanner identifie la source, les indices et les traitements nécessaires.
5. Le plan contient les maîtres activés et leurs raisons de sélection.
6. L'Engine appelle Master.Extraction, puis les autres maîtres nécessaires.
7. Les maîtres exécutent leurs enfants via un mécanisme contrôlé par l'Engine.
8. Les résultats sont agrégés et présentés par Interface.GUI.
9. Si une validation est requise, le traitement passe à l'état AwaitingUser; aucun nouveau traitement interactif n'est lancé.
10. La réponse utilisateur revient à l'Engine, qui reprend le traitement.
11. Le noyau vérifie les données et déclenche la persistance autorisée.
12. Le traitement se termine et libère ses ressources.

## Migration prévue

### Étape 1 — registre et gestionnaire de modules
- Accepter les schémas 1 et 2.
- Valider les rôles et les liens maître/enfant.
- Exposer les fonctions de recherche des enfants.
- Ajouter des tests indépendants sans dépendance Pester.

### Étape 2 — contrats et planificateur
- Ajouter les contrats d'échange et de validation.
- Faire sélectionner des maîtres par le planificateur.
- Conserver les règles de sélection existantes pendant la transition.

### Étape 3 — moteur hiérarchique
- Exécuter les maîtres dans le Runspace isolé.
- Fournir aux maîtres un point d'entrée contrôlé pour leurs enfants.
- Centraliser les résultats et les demandes inter-maîtres.
- Supprimer les traitements spéciaux codés en dur dans l'Engine, notamment le transfert spécifique LinkedIn.

### Étape 4 — maîtres métier
- Créer Master.Extraction et Master.Association.
- Déplacer l'orchestration LinkedIn / source externe dans ces maîtres.
- Garder les modules spécialisés comme enfants.

### Étape 5 — interface et extension Chrome
- Isoler le traitement IPC existant dans Communication.Chrome.
- Définir les messages et réponses versionnés.
- Extraire progressivement les responsabilités d'interface dans Interface.GUI sans réécrire en bloc les plus de 5 000 lignes de l'application WPF.
- Préserver l'exécution des événements WPF sur le Dispatcher UI.

### Étape 6 — cycle interactif et persistance
- Ajouter les états Running, AwaitingUser, Resuming, Completed, Failed, Cancelled.
- Empêcher deux captures interactives concurrentes.
- Reprendre après validation sans réexécuter inutilement les étapes déjà terminées.
- Garantir qu'aucune persistance n'a lieu avant validation requise.

### Étape 7 — validation de bout en bout
- Tests unitaires du registre, du planificateur, des contrats et de l'Engine.
- Tests d'intégration avec captures HTML synthétiques.
- Scénario LinkedIn + site employeur, y compris le cas Bouygues / Intervieweb déjà utilisé.
- Tests de refus, de validation, d'annulation, d'échec de module et de libération du Runspace.
- Vérification explicite de l'absence de toute écriture dans la base PRODUCTION.

## Scénarios de recette à réaliser ensemble

1. Capture LinkedIn seule : extraction correcte, aucune association inventée.
2. Capture d'un site employeur seul : sélection du bon maître et extraction générique/spécialisée.
3. LinkedIn + capture externe Intervieweb : extraction, comparaison URL, puis comparaison de contenu si nécessaire.
4. Candidat de correspondance par contenu : dialogue de confirmation obligatoire.
5. Refus de l'association : aucun lien créé et archives conservées.
6. Confirmation : informations manquantes complétées sans écraser les informations existantes.
7. Deuxième capture pendant une validation en attente : elle est mise en attente ou refusée proprement, jamais traitée en parallèle.
8. Extension indisponible ou message IPC invalide : message d'erreur contrôlé, interface utilisable.
9. Échec d'un enfant : diagnostic explicite, aucun résultat partiel non validé persisté.
10. Fin, annulation ou fermeture : timer, communication et Runspace libérés.

## Règles de sécurité de migration

- Travail sur une branche dédiée, sans modification de main pendant le développement.
- Aucun accès aux bases SQLite ou aux archives de production pendant les tests.
- Les tests utilisent des répertoires temporaires et des données HTML synthétiques.
- Chaque étape doit être testée avant de passer à la suivante.
- Aucun ancien module ou fichier ne sera supprimé tant que son remplacement n'aura pas été validé.
