# moniteur-nvme

Surveillance d'un SSD NVMe sur Raspberry Pi 5 (HAT M.2), dans le terminal.

Écrit pour un Kingston NV3 1 To en PCIe Gen 3 ; fonctionne avec n'importe quel SSD NVMe
vu comme `nvme0` (ajuster `TBW` dans `nvme-moniteur.sh` selon l'endurance garantie du modèle).

```
KINGSTON SNV3S1000G · 1,0 To · firmware ETFKIN.7 · live
Lien PCIe     Gen 3 · 8.0 GT/s ×1   (max du SSD : 16.0 GT/s ×4)
Erreurs AER   corrigées 0 · non fatales 0 · fatales 0
Température    36 °C █████████░░░  capteurs 36 / 40 °C   seuils 75 / 80 °C
Activité      lecture 0,0 o/s · écriture 2,0 Mo/s · 27 IOPS · occupé 0 %
Cache HMB     actif · 64 Mo empruntés à la RAM

Santé SMART   relevé il y a 1 min, toutes les 10 min
  Alerte critique   aucune
  Usure             ░░░░░░░░░░░░░░░░░░░░   0 %   réserve 100 % (seuil 10 %)
  Écrit             66,0 Go sur 320 To garantis (0,02 %)
  …
```

## Deux morceaux

| Fichier | Rôle | Droits |
|---|---|---|
| `nvme-sante` | Relève la santé SMART (`nvme smart-log`), les seuils de température et `BOOT_ORDER`. Écrit `/run/nvme-sante.json` et une ligne par jour dans `/var/lib/nvme-sante/historique.csv` | root, toutes les 10 min (`nvme-sante.timer`) |
| `nvme-moniteur.sh` | Tableau de bord rafraîchi toutes les 2 s | utilisateur |

Le moniteur lit en direct, sans root : lien PCIe et compteurs AER (`/sys/bus/pci/devices/…`),
températures (`hwmon`), débits et IOPS (`/sys/block/nvme0n1/stat`), HMB, espace, TRIM,
ordre de démarrage, journal noyau. Seul le SMART passe par le relevé du collecteur.

## Installation

```sh
git clone github-stimglb:StimGlb/moniteur-nvme.git ~/Dev/moniteur-nvme
sudo ~/Dev/moniteur-nvme/install.sh        # nvme-cli + collecteur + timer
~/Dev/moniteur-nvme/nvme-moniteur.sh       # tableau de bord
```

Après une modification de `nvme-sante` ou des unités systemd, relancer `sudo ./install.sh`
(le collecteur est **copié** dans `/usr/local/sbin`). Désinstaller : `sudo ./install.sh --retirer`.

## Touches

`q` quitter · `j` journal noyau NVMe/PCIe · `h` historique d'usure · `s` relevé SMART complet (JSON)

## Ce qui est surveillé

- **Lien PCIe** : génération et largeur ; une retombée sous 8 GT/s trahit une nappe qui fatigue.
- **Erreurs AER** corrigées, non fatales, fatales.
- **Températures** composite et capteurs, avec les seuils du SSD (`wctemp` / `cctemp`).
- **SMART** : avertissement critique (décodé), usure, réserve, données écrites face au TBW,
  rythme d'écriture et endurance restante (après un jour d'historique), heures, cycles,
  arrêts brutaux, erreurs média, journal d'erreurs, temps en surchauffe, bridages thermiques.
- **HMB** (Host Memory Buffer) pour les SSD sans DRAM : voir `nvme.max_host_mem_size_mb` dans `cmdline.txt`.
- **Espace** de `/` et `/boot/firmware`, **TRIM** (`fstrim.timer`), **ordre de démarrage**, présence de la SD de secours.

## Alertes au démarrage du terminal

Le résumé zsh `~/Tools/terminal-brief.zsh` (hors de ce dépôt) lit le même `/run/nvme-sante.json`
et n'affiche une ligne que si quelque chose cloche (démarrage sur la SD, lien dégradé, AER,
température, SMART, relevé absent ou périmé).
