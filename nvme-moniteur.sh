#!/usr/bin/env bash
# nvme-moniteur.sh — tableau de bord temps réel du SSD NVMe du Pi 5 (terminal).
# Temps réel (sans root) : lien PCIe, erreurs AER, températures, débits, HMB, espace, TRIM, journal noyau.
# Santé SMART : lue dans /run/nvme-sante.json, écrit toutes les 10 min par nvme-sante.timer (root).
# Touches : q quitter · j journal NVMe/PCIe · h historique d'usure · s relevé SMART complet
# Lancé depuis PiTray (Disques > Moniteur NVMe), ou en SSH / console. Dépôt : StimGlb/moniteur-nvme.

set -u
INTERVAL=2
DISK=nvme0n1
CTRL=/sys/class/nvme/nvme0
PCI=$(readlink -f "$CTRL/device")
SANTE=/run/nvme-sante.json
HISTO=/var/lib/nvme-sante/historique.csv
TBW=320          # Endurance garantie du Kingston NV3 1 To, en To écrits
UNITE=512000     # Une « data unit » SMART = 1000 secteurs de 512 octets

R=$'\e[31m' J=$'\e[33m' V=$'\e[32m' G=$'\e[1m' D=$'\e[2m' N=$'\e[0m'

col() { awk -v v="$1" -v o="$2" -v r="$3" 'BEGIN{exit !(v>=r)}' && { printf %s "$R"; return; }
        awk -v v="$1" -v o="$2" 'BEGIN{exit !(v>=o)}' && { printf %s "$J"; return; }
        printf %s "$V"; }
# Rouge si la valeur est non nulle
zero() { (( $1 == 0 )) && printf '%s%s%s' "$V" "$1" "$N" || printf '%s%s%s' "$R" "$1" "$N"; }
bar() { local p=${1%.*} w=$2 f i s=""; (( p > 100 )) && p=100; (( p < 0 )) && p=0; f=$(( p * w / 100 ))
        for ((i=0; i<w; i++)); do (( i == f )) && s+=$D; (( i < f )) && s+='█' || s+='░'; done
        printf '%s%s' "$s" "$N"; }
# 66100000000 → « 66,1 Go » (unités décimales, comme les fabricants)
taille() { numfmt --to=si --round=nearest --format=%.1f "$1" 2>/dev/null | sed -E 's/\./,/; s/([0-9])([kKMGTP]?)$/\1 \2o/; s/ ko$/ ko/; s/ k/ k/'; }
debit() { echo "$(taille "$1")/s"; }
temp_c() { awk '{printf "%.0f", $1/1000}' "$1" 2>/dev/null; }

# --- Données fixes ---
MODELE=$(tr -s ' ' <"$CTRL/model" | sed 's/ *$//')
FIRMWARE=$(tr -d ' ' <"$CTRL/firmware_rev")
CAPA=$(( $(<"/sys/block/$DISK/size") * 512 ))
MAXLIEN="$(sed 's/ PCIe//' "$PCI/max_link_speed") ×$(<"$PCI/max_link_width")"
HWMON=$(echo "$CTRL"/hwmon*)
# Messages noyau qui concernent le SSD ou son lien PCIe (pas les claviers/souris dont le chemin contient « .pcie »)
MOTIF_NOYAU='nvme|pcieport|brcm-pcie|pci 0001:|AER'

# Génération PCIe à partir du débit du lien
gen() { case $1 in 2.5*) echo 1 ;; 5.0*) echo 2 ;; 8.0*) echo 3 ;; 16.0*) echo 4 ;; *) echo "?" ;; esac; }

# Compteurs AER : total d'une catégorie
aer() { awk '/^TOTAL/{print $2; f=1} END{if(!f) print 0}' "$PCI/aer_dev_$1" 2>/dev/null || echo 0; }

# Débits : /sys/block/<disque>/stat → lectures, secteurs lus, écritures, secteurs écrits, temps occupé (ms)
read_stat() { awk '{print $1, $3, $5, $7, $10}' "/sys/block/$DISK/stat"; }
read -r r0 sr0 w0 sw0 t0 < <(read_stat)
pic_l=0 pic_e=0

# Santé SMART : relue seulement quand le fichier change
sante_mtime=0
lire_sante() {
  [[ -r $SANTE ]] || { s_err="pas de relevé ($SANTE absent) : nvme-sante.timer est-il actif ?"; return; }
  local m; m=$(stat -c %Y "$SANTE"); (( m == sante_mtime )) && return; sante_mtime=$m
  eval "$(python3 -I - "$SANTE" "$HISTO" "$UNITE" <<'PY'
import csv, datetime, json, shlex, sys
fichier, histo, unite = sys.argv[1], sys.argv[2], int(sys.argv[3])
d = json.load(open(fichier))
out = {"s_err": d.get("erreur") or "", "s_releve": d.get("releve", "")}
s = d.get("smart") or {}
if s:
    out.update(s_cw=s["critical_warning"], s_usure=s["percent_used"], s_reserve=s["avail_spare"],
               s_seuil_res=s["spare_thresh"], s_ecrit=s["data_units_written"] * unite,
               s_lu=s["data_units_read"] * unite, s_heures=s["power_on_hours"], s_cycles=s["power_cycles"],
               s_brutaux=s["unsafe_shutdowns"], s_media=s["media_errors"], s_errlog=s["num_err_log_entries"],
               s_t_alerte=s["warning_temp_time"], s_t_crit=s["critical_comp_time"],
               s_bridage=s.get("thm_temp1_trans_count", 0) + s.get("thm_temp2_trans_count", 0))
    seuils = d.get("seuils") or {}
    out.update(s_alerte_c=seuils.get("alerte_c", 75), s_crit_c=seuils.get("critique_c", 80),
               s_boot=d.get("boot_order") or "?")
    # Rythme d'écriture : depuis la première ligne de l'historique
    try:
        lignes = list(csv.DictReader(open(histo)))
        p = lignes[0]
        jours = (datetime.date.today() - datetime.date.fromisoformat(p["date"])).days
        if jours >= 1:
            out["s_par_jour"] = (s["data_units_written"] - int(p["ecrit_unites"])) * unite // jours
        out["s_depuis"] = datetime.date.fromisoformat(p["date"]).strftime("%d/%m/%Y")
    except (OSError, IndexError, KeyError, ValueError):
        pass
for k, v in out.items():
    print(f"{k}={shlex.quote(str(v))}")
PY
)"
}
s_err="" s_releve="" s_par_jour="" s_depuis="" s_boot="?"

# Avertissements critiques SMART (bits de critical_warning)
cw_texte() {
  local v=$1 t=()
  (( v & 1 ))  && t+=("réserve sous le seuil")
  (( v & 2 ))  && t+=("température hors limites")
  (( v & 4 ))  && t+=("fiabilité dégradée")
  (( v & 8 ))  && t+=("passé en lecture seule")
  (( v & 16 )) && t+=("sauvegarde mémoire volatile en panne")
  (( v & 32 )) && t+=("mémoire persistante dégradée")
  (( ${#t[@]} )) && printf '%s%s%s' "$R" "$(IFS=,; echo "${t[*]}")" "$N" || printf '%saucune%s' "$V" "$N"
}

ordre_boot() {  # 0xf416 → NVMe → SD → USB (lu de droite à gauche)
  local h=${1#0x} i c t=()
  for (( i=${#h}-1; i>=0; i-- )); do c=${h:i:1}
    case $c in 1) t+=(SD) ;; 4) t+=(USB) ;; 6) t+=(NVMe) ;; 2) t+=(réseau) ;; f) ;; *) t+=("[$c]") ;; esac
  done
  local IFS='→'; echo "${t[*]}" | sed 's/→/ → /g'
}

depuis() {  # âge en clair d'une date ISO
  local s=$(( $(date +%s) - $(date -d "$1" +%s 2>/dev/null || date +%s) ))
  (( s < 60 )) && echo "à l'instant" && return
  (( s < 3600 )) && echo "il y a $(( s / 60 )) min" && return
  echo "il y a $(( s / 3600 )) h $(( s % 3600 / 60 )) min"
}

# Données lentes (toutes les 10 s) : journal noyau, TRIM, espace, SD de secours
lent_age=999
lire_lent() {
  local motif=$MOTIF_NOYAU
  local suspect='error|timeout|reset|fail|abort|uncorrect|corrected|disabl|offline|i/o'
  noyau=$(journalctl -k -b --no-pager -q -o short 2>/dev/null | grep -iE "$motif" | grep -v ' input: ' | grep -iE "$suspect" | grep -viE 'AER: enabled|Kernel command line')
  n_noyau=$( [[ -n $noyau ]] && printf '%s\n' "$noyau" | wc -l || echo 0)
  local last next res
  last=$(systemctl show fstrim.timer -p LastTriggerUSec --value 2>/dev/null)
  res=$(systemctl show fstrim.service -p Result --value 2>/dev/null)
  next=$(systemctl show fstrim.timer -p NextElapseUSecRealtime --value 2>/dev/null)
  trim_last=$( [[ -n $last ]] && date -d "$last" '+%a %d/%m %H:%M' 2>/dev/null || echo "jamais")
  trim_next=$( [[ -n $next ]] && date -d "$next" '+%a %d/%m' 2>/dev/null || echo "?")
  trim_res=$res
  sd=$(lsblk -dno SIZE /dev/mmcblk0 2>/dev/null | tr -d ' ')
  hmb_mo=$(journalctl -k -b --no-pager -q 2>/dev/null | grep -oE 'allocated [0-9]+ MiB host memory' | grep -oE '[0-9]+' | tail -1)
  lent_age=0
}

ecran_on()  { tput smcup; tput civis; printf '\e[?7l'; clear; }
ecran_off() { printf '\e[?7h'; tput cnorm; tput rmcup; }
trap 'ecran_off; exit 0' INT TERM EXIT
ecran_on

while true; do
  cols=$(tput cols); rows=$(tput lines)
  lire_sante
  (( lent_age >= 10 )) && lire_lent
  lent_age=$(( lent_age + INTERVAL ))

  # Lien PCIe et erreurs AER
  vit=$(sed 's/ PCIe//' "$PCI/current_link_speed"); larg=$(<"$PCI/current_link_width")
  a_cor=$(aer correctable); a_nf=$(aer nonfatal); a_fat=$(aer fatal)

  # Températures
  tc=$(temp_c "$HWMON/temp1_input"); t1=$(temp_c "$HWMON/temp2_input"); t2=$(temp_c "$HWMON/temp3_input")
  ta=${s_alerte_c:-75}; tk=${s_crit_c:-80}

  # Activité
  read -r r1 sr1 w1 sw1 t1s < <(read_stat)
  bl=$(( (sr1 - sr0) * 512 / INTERVAL )); be=$(( (sw1 - sw0) * 512 / INTERVAL ))
  iops=$(( (r1 - r0 + w1 - w0) / INTERVAL ))
  occ=$(( (t1s - t0) / (10 * INTERVAL) )); (( occ > 100 )) && occ=100
  (( bl > pic_l )) && pic_l=$bl; (( be > pic_e )) && pic_e=$be
  r0=$r1 sr0=$sr1 w0=$w1 sw0=$sw1 t0=$t1s

  hmb=$(<"$CTRL/hmb")

  # Espace
  read -r ru rt rp < <(df -B1 --output=used,size,pcent / | tail -1 | tr -d '%')
  read -r bu bt bp < <(df -B1 --output=used,size,pcent /boot/firmware | tail -1 | tr -d '%')

  out=$(
    printf '%s%s%s · %s · firmware %s · %s   %s%s%s\n' "$G" "$MODELE" "$N" "$(taille "$CAPA")" "$FIRMWARE" "$(<"$CTRL/state")" "$D" "$(date '+%H:%M:%S')" "$N"
    printf '%s\n' "$(printf '─%.0s' $(seq 1 $((cols<90?cols:90))))"

    printf '%sLien PCIe%s     %sGen %s%s · %s ×%s   %s(max du SSD : %s)%s\n' "$G" "$N" "$V" "$(gen "$vit")" "$N" "$vit" "$larg" "$D" "$MAXLIEN" "$N"
    printf '%sErreurs AER%s   corrigées %s · non fatales %s · fatales %s\n' "$G" "$N" "$(zero "$a_cor")" "$(zero "$a_nf")" "$(zero "$a_fat")"
    printf '%sTempérature%s   %s%3s °C%s %s  capteurs %s / %s °C   %sseuils %s / %s °C%s\n' "$G" "$N" "$(col "$tc" $((ta-15)) "$ta")" "$tc" "$N" "$(bar $(( tc * 100 / tk )) 20)" "$t1" "$t2" "$D" "$ta" "$tk" "$N"
    printf '%sActivité%s      lecture %10s · écriture %10s · %5s IOPS · occupé %s%3s %%%s\n' "$G" "$N" "$(debit $bl)" "$(debit $be)" "$iops" "$(col $occ 70 95)" "$occ" "$N"
    printf '              %spics depuis l'"'"'ouverture : lecture %s · écriture %s%s\n' "$D" "$(debit $pic_l)" "$(debit $pic_e)" "$N"
    if (( hmb )); then printf '%sCache HMB%s     %sactif%s%s\n' "$G" "$N" "$V" "$N" "${hmb_mo:+ · $hmb_mo Mo empruntés à la RAM}"
    else printf '%sCache HMB%s     %sinactif%s (vérifier nvme.max_host_mem_size_mb dans cmdline.txt)\n' "$G" "$N" "$J" "$N"; fi
    echo

    if [[ -n $s_err ]]; then
      printf '%sSanté SMART%s   %s%s%s\n' "$G" "$N" "$R" "$s_err" "$N"
    else
      printf '%sSanté SMART%s   %srelevé %s, toutes les 10 min%s\n' "$G" "$N" "$D" "$(depuis "$s_releve")" "$N"
      printf '  Alerte critique   %s\n' "$(cw_texte "$s_cw")"
      printf '  Usure             %s %s%3s %%%s   réserve %s%s %%%s (seuil %s %%)\n' "$(bar "$s_usure" 20)" "$(col "$s_usure" 70 90)" "$s_usure" "$N" \
        "$( (( s_reserve <= s_seuil_res )) && printf %s "$R" || printf %s "$V")" "$s_reserve" "$N" "$s_seuil_res"
      pct_tbw=$(awk -v e="$s_ecrit" -v t="$TBW" 'BEGIN{printf "%.2f", e/(t*1e12)*100}' | sed 's/\./,/')
      printf '  Écrit             %s sur %s To garantis (%s %%)\n' "$(taille "$s_ecrit")" "$TBW" "$pct_tbw"
      if [[ -n $s_par_jour ]]; then
        ans=$(awk -v e="$s_ecrit" -v t="$TBW" -v j="$s_par_jour" 'BEGIN{ if (j<=0) print "∞"; else printf "%.0f", (t*1e12-e)/j/365 }')
        printf '  Rythme            %s/jour depuis le %s → endurance restante ≈ %s ans\n' "$(taille "$s_par_jour")" "$s_depuis" "$ans"
      else
        printf '  Rythme            %scalculé après un jour d'"'"'historique (depuis le %s)%s\n' "$D" "${s_depuis:-?}" "$N"
      fi
      printf '  Lu                %s\n' "$(taille "$s_lu")"
      printf '  Vie               %s h allumé · %s démarrages · arrêts brutaux %s\n' "$s_heures" "$s_cycles" "$(zero "$s_brutaux")"
      printf '  Erreurs           média %s · journal du SSD %s\n' "$(zero "$s_media")" "$(zero "$s_errlog")"
      printf '  Surchauffe        %s min en alerte · %s min critique · bridages %s\n' "$(zero "$s_t_alerte")" "$(zero "$s_t_crit")" "$(zero "$s_bridage")"
    fi
    echo

    printf '%sEspace%s        /               %s %s%3s %%%s  %s / %s\n' "$G" "$N" "$(bar "$rp" 20)" "$(col "$rp" 80 90)" "$rp" "$N" "$(taille "$ru")" "$(taille "$rt")"
    printf '              /boot/firmware  %s %s%3s %%%s  %s / %s\n' "$(bar "$bp" 20)" "$(col "$bp" 80 90)" "$bp" "$N" "$(taille "$bu")" "$(taille "$bt")"
    if [[ $trim_res == success ]]; then trim_txt=""; else trim_txt=" ${R}(dernier passage en échec : $trim_res)${N}"; fi
    printf '%sTRIM%s          dernier : %s · prochain : %s%s\n' "$G" "$N" "$trim_last" "$trim_next" "$trim_txt"
    if [[ -z $sd ]]; then sd_txt="${J}absente${N}"
    elif [[ -r /var/lib/sd-secours/dernier-echec ]]; then sd_txt="${R}resynchro en échec${N} (journalctl -u sd-secours)"
    elif [[ -r /var/lib/sd-secours/derniere-reussie ]]; then
      sd_j=$(( ($(date +%s) - $(</var/lib/sd-secours/derniere-reussie)) / 86400 ))
      sd_txt="$( (( sd_j > 15 )) && printf %s "$J" || printf %s "$V")à jour il y a ${sd_j} j${N} ($sd)"
    else sd_txt="${V}présente${N} ($sd)"; fi
    printf '%sDémarrage%s     %s (%s) · SD de secours : %s\n' "$G" "$N" "$(ordre_boot "$s_boot")" "$s_boot" "$sd_txt"
    printf '%sJournal noyau%s %s message(s) NVMe/PCIe suspect(s) depuis le démarrage\n' "$G" "$N" "$(zero "$n_noyau")"
    if (( n_noyau )); then printf '%s%s%s\n' "$D" "$(printf '%s\n' "$noyau" | tail -3 | cut -c1-"$cols")" "$N"; fi
    echo
    printf '%s[q] quitter   [j] journal NVMe/PCIe   [h] historique d'"'"'usure   [s] relevé SMART complet%s' "$D" "$N"
  )
  frame=$(printf '%s\n' "$out" | head -n "$rows" | sed "s/\$/$(tput el)/")
  tput cup 0 0; printf '%s' "$frame"; tput ed

  if read -rsn1 -t "$INTERVAL" k; then
    case $k in
      q) exit 0 ;;
      j) ecran_off; journalctl -k -b --no-pager -q -r 2>/dev/null | grep -iE "$MOTIF_NOYAU" | grep -v ' input: ' | less -R; ecran_on ;;
      h) ecran_off; { [[ -r $HISTO ]] && column -s, -t "$HISTO" || echo "Pas encore d'historique ($HISTO)."; } | less; ecran_on ;;
      s) ecran_off; less "$SANTE" 2>/dev/null || { echo "Pas de relevé."; sleep 2; }; ecran_on ;;
    esac
  fi
done
