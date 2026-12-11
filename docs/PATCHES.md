# Ce que MACnative modifie exactement dans l'installateur

Ce document décrit précisément les « traductions » appliquées à un installateur macOS officiel.
L'objectif est unique : **faire accepter l'installateur par une machine qu'il refuse a priori**
(board-id absent des listes, modèle non supporté, restriction d'architecture, RAM minimale),
sans toucher au chargeur de démarrage ni injecter de kext au boot.

## 1. Fichiers `distribution` (scripts d'installation)

Les installateurs macOS contiennent un ou plusieurs fichiers nommés `distribution`
(plist XML contenant du JavaScript d'installation). Ce sont eux qui refusent la machine.

MACnative :

| Élément | Avant | Après |
|---|---|---|
| `installation-check` | `function installationCheck() { return HardwareCheck(...) }` — rejette board-id / modèle / RAM inconnus | `function installationCheck(machineCheck) { return true; }` |
| `volume-check` | `function volumeCheck() { ... }` — peut rejeter le volume cible | `function volumeCheck(mountpoint) { return true; }` |
| `requirements` | Table de conditions supplémentaires | Supprimé |
| `auxiliary-script` | Script auxiliaire de vérification | Supprimé |
| `options.allow-external-scripts` | `true` (permet l'appel de vérifications externes) | `false` |

## 2. `InstallInfo.plist`

Fichier présent à la racine de `InstallESD.dmg` (ère 10.13–10.15) et dans `SharedSupport.dmg` :

- **`Supported Machine Models`** : le modèle détecté (ex. `MacBookPro8,2`) est ajouté au tableau.
- **`MachineSupported`** : entrée du modèle forcée à `true` (si le dictionnaire existe).
- **`SUSMachineModels`** : le modèle est ajouté au tableau (si présent).

## 3. `PlatformSupport.plist`

Fichier de la plate-forme listant les board-ids officiellement supportés :

- **`SupportedBoardIDs`** : le board-id de la machine (lu via `ioreg`, ex. `Mac-942C55AA58197631`)
  est ajouté au tableau.
- **`SupportedModelIdentifiers`** : l'identifiant de modèle est ajouté au tableau.

## 4. Architecture x86_64 / i386

- Les vérifications de génération de processeur sont neutralisées avec les vérifications
  matérielles (les fonctions `installation-check` les contiennent).
- La copie traduite porte la mention explicite `MACnativeTranslatedArchitectures = [x86_64, i386]`
  et un fichier `architectures-traduites.txt` est généré dans le dossier de travail.

## 5. Méthode de travail (aucune modification de l'original)

1. L'app d'installation originale est **copiée** dans un dossier de travail temporaire.
2. Les images internes (`InstallESD.dmg`, `BaseSystem.dmg`, `SharedSupport.dmg`) sont montées
   **avec un fichier shadow** (`hdiutil attach -readwrite -shadow`) : les corrections sont
   écrites dans le shadow, jamais dans l'original.
3. Les images corrigées sont **reassemblées en DMG propres** (`hdiutil convert -shadow`),
   qui remplacent les originaux **uniquement dans la copie de travail**.
4. Un rapport `RAPPORT-MACnative.txt` documente chaque modification, et le même rapport
   est déposé à la racine du support d'installation final.

## 6. Construction du support final

- **Ère 10.13–10.15** : `asr restore` de `BaseSystem.dmg` sur la clé, copie des paquets de
  `InstallESD.dmg` dans `System/Installation/Packages`, puis `bless` du volume.
- **Ère 11+ (Big Sur et suivantes)** : `createinstallmedia --volume <volume> --nointeraction`
  à partir de la copie traduite (dont `SharedSupport.dmg` est déjà corrigé).

## Ce que MACnative ne fait pas (volontairement)

- Aucun kext injecté au démarrage, aucun flag de boot modifié (pas de NVRAM/`csrutil`).
- Aucune signature Apple supprimée des composants système installés.
- Aucun contournement de configuration matérielle post-installation (GPU anciens…) :
  voir le README pour la feuille de route du module de post-installation.
