# MACnative

**MACnative** est une application macOS qui fait tourner les versions récentes de macOS sur les
vieilles machines Intel — **sans OpenCore et sans rien imiter au démarrage**.

La philosophie est différente des chargeurs de démarrage : là où OpenCore injecte des correctifs
à chaque boot, MACnative travaille **avant** l'installation. Vous fournissez l'installateur macOS
officiel que vous avez téléchargé, et MACnative le **traduit pour votre machine** : il corrige les
vérifications de board-id, de modèle, d'architecture (x86_64 / i386) et de mémoire directement
dans les fichiers d'installation, puis vous rend un **fichier d'installation propre et adapté**
(clé USB démarrable, image .dmg ou .iso).

Résultat : une installation simple, sans kexts injectés au boot ni plantage lié au chargeur.

---

## Fonctionnement en 4 étapes

| Étape | Ce que fait MACnative |
|---|---|
| **1. Installateur** | Vous choisissez votre installateur macOS : `Install macOS ….app` (App Store), image `.dmg`/`.iso`, ou `InstallAssistant.pkg`. L'original n'est **jamais modifié** : tout le travail se fait sur une copie. |
| **2. Machine** | MACnative identifie votre Mac : modèle (`hw.model`), board-id (`ioreg`), architecture (`x86_64` / `i386`), RAM, GPU. |
| **3. Traduction** | Le moteur de traduction adapte l'installateur à votre machine : vérifications matérielles neutralisées, modèle et board-id ajoutés aux listes officielles, architectures Intel 64/32 bits acceptées (voir [docs/PATCHES.md](docs/PATCHES.md)). |
| **4. Export** | Vous récupérez un installateur propre : **clé USB démarrable**, **fichier `.dmg`** ou **`.iso` gravable**, nommé `MACnative-<version>-<modèle>`, avec un rapport détaillé `RAPPORT-MACnative.txt`. |

## Prérequis

- Un **Mac Intel** (Core 2 Duo ou plus récent) sous macOS 12 Monterey minimum
- L'installateur macOS officiel de la version souhaitée (téléchargeable sur
  l'App Store ou sur les pages de support Apple)
- 16 Go d'espace libre minimum
- Une clé USB de 16 Go minimum (seulement pour l'export « clé USB démarrable »)
- Les droits administrateur (pour formater la clé et rendre le volume démarrable)

## Compilation

Avec Swift 5.7 ou plus récent (Xcode 14+) :

```bash
swift build -c release
swift run macnative detect
swift run MACnativeApp          # interface graphique
```

Ou ouvrez le paquet dans Xcode (`File > Open…`) et lancez le schéma **MACnativeApp**.

## Interface en ligne de commande

```bash
macnative detect                                   # profil de la machine
macnative inspect "Install macOS Monterey.app"     # analyse d'un installateur
macnative translate "Install macOS Monterey.app"   # traduit l'installateur
sudo macnative export InstallAssistant.pkg \
     --format usb --usb disk3 --yes                # traduit + écrit la clé USB
```

Formats d'export : `dmg` (défaut), `iso`, `usb`.

## Versions d'installateurs prises en charge

| Installateur | Méthode de traduction |
|---|---|
| macOS 10.13 High Sierra → 10.15 Catalina | Patch de `distribution`, `InstallInfo.plist`, `PlatformSupport.plist` dans `InstallESD.dmg` / `BaseSystem.dmg`, puis support démarrable via `asr` + `bless` |
| macOS 11 Big Sur → 15 Sequoia (et 26 Tahoe) | Patch de `distribution` et des listes de machines dans `SharedSupport.dmg`, puis support créé avec `createinstallmedia` |

## Sécurité

- L'installateur original est toujours copié avant modification.
- Tout effacement de disque exige une **confirmation explicite** (case à cocher dans l'app,
  `--yes` en ligne de commande) et les disques système (`disk0`, `disk1`) sont **refusés**.
- Les opérations sensibles (formatage, `asr`, `bless`) passent par l'invite administrateur macOS.

## Limites connues

- Sur certaines machines très anciennes (GPU non Metal : Intel HD 3000, Nvidia 9400M/320M, etc.),
  l'accélération graphique nécessite des correctifs **après** l'installation ; c'est une
  feuille de route de MACnative (module de post-installation prévu).
- Les Mac PowerPC et les Mac Intel 32 bits sans support 64 bits ne peuvent pas exécuter
  les versions récentes de macOS, quel que soit l'adaptateur.
- MACnative ne contourne aucune protection de licence ni d'activation : il ne touche qu'aux
  vérifications de compatibilité matérielle.

## Licence

À définir (projet personnel).
