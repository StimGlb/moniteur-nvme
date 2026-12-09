#!/usr/bin/env bash
# install.sh — installe le collecteur SMART (root) et son timer.
# Usage : sudo ./install.sh            (installe ou met à jour)
#         sudo ./install.sh --retirer  (désinstalle ; garde l'historique)
set -euo pipefail
cd "$(dirname "$0")"
[[ $EUID -eq 0 ]] || { echo "À lancer avec sudo : sudo ./install.sh"; exit 1; }

if [[ ${1:-} == --retirer ]]; then
  systemctl disable --now nvme-sante.timer 2>/dev/null || true
  rm -f /etc/systemd/system/nvme-sante.{service,timer} /usr/local/sbin/nvme-sante /run/nvme-sante.json
  systemctl daemon-reload
  echo "✓ Retiré (historique conservé dans /var/lib/nvme-sante/)."
  exit 0
fi

command -v nvme >/dev/null || { echo "• Installation de nvme-cli…"; apt-get install -y -q nvme-cli; }
[[ -e /dev/nvme0 ]] || echo "⚠ Aucun /dev/nvme0 : le collecteur ne tournera pas tant qu'aucun SSD NVMe n'est détecté."

install -m 755 nvme-sante /usr/local/sbin/nvme-sante
install -m 644 systemd/nvme-sante.service systemd/nvme-sante.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now nvme-sante.timer
systemctl start nvme-sante.service
echo "✓ Collecteur installé, premier relevé : /run/nvme-sante.json"
echo "  Tableau de bord : $(pwd)/nvme-moniteur.sh"
