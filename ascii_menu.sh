#!/bin/bash
# ASCII USELESS MENU™ (clean + robust)

# Debian: cowsay/fortune sont souvent dans /usr/games (root n'a pas toujours ce PATH)
export PATH="$PATH:/usr/games"

# Couleurs ANSI (fallback si lolcat absent)
RED="\033[31m"; GREEN="\033[32m"; YELLOW="\033[33m"
BLUE="\033[34m"; MAGENTA="\033[35m"; CYAN="\033[36m"
BOLD="\033[1m"; RESET="\033[0m"

has() { command -v "$1" >/dev/null 2>&1; }

need_cmd() {
  local cmd="$1"
  if ! has "$cmd"; then
    echo -e "${RED}❌ '${cmd}' n'est pas disponible.${RESET}"
    return 1
  fi
  return 0
}

pause_back() {
  echo
  read -rp "Appuie sur Entrée pour revenir au menu..."
}

title() {
  clear
  local now
  now=$(date +"%d/%m/%Y  %H:%M:%S")
  echo -e "${BOLD}${CYAN}========================================${RESET}"
  echo -e "${BOLD}${MAGENTA}         ASCII USELESS MENU™${RESET}"
  echo -e "${BOLD}${CYAN}========================================${RESET}"
  echo -e "${BOLD}${BLUE}         ${now}${RESET}"
  echo -e "${BOLD}${CYAN}========================================${RESET}"
  echo
}

# Affiche une ligne du menu avec [✓] ou [✗] selon si la commande est dispo
# Usage: print_item <touche> <commande_a_verifier> <label>
# Si commande_a_verifier est "-" on affiche sans vérification (ex: sous-options)
print_item() {
  local key="$1"
  local cmd="$2"
  shift 2
  local label="$*"

  local status
  if [ "$cmd" = "-" ]; then
    status="${CYAN}   ${RESET}"
  elif has "$cmd"; then
    status="${GREEN}[✓]${RESET}"
  else
    status="${RED}[✗]${RESET}"
  fi

  local line="[$key] $label"
  if has lolcat; then
    printf "%b %s\n" "$status" "$line" | lolcat
  else
    echo -e "${status} ${GREEN}[$key]${RESET} $label"
  fi
}

# ------------------------------------------------------
# Recherche l'exécutable pipes.sh (mutualisé)
# ------------------------------------------------------
find_pipes() {
  if has pipes.sh; then
    echo "pipes.sh"
  elif [ -x "$HOME/pipes.sh" ]; then
    echo "$HOME/pipes.sh"
  elif [ -x "$HOME/bin/pipes.sh" ]; then
    echo "$HOME/bin/pipes.sh"
  else
    echo ""
  fi
}

run_pipes() {
  local bin
  bin=$(find_pipes)
  if [ -z "$bin" ]; then
    echo -e "${RED}❌ 'pipes.sh' introuvable.${RESET}"
    echo -e "${YELLOW}👉 Mets-le dans le PATH ou en exécutable dans ~/pipes.sh ou ~/bin/pipes.sh${RESET}"
    return 1
  fi
  "$bin"
}

run_pipes_random() {
  local bin
  bin=$(find_pipes)
  if [ -z "$bin" ]; then
    echo -e "${RED}❌ 'pipes.sh' introuvable.${RESET}"
    echo -e "${YELLOW}👉 Mets-le dans le PATH ou en exécutable dans ~/pipes.sh ou ~/bin/pipes.sh${RESET}"
    return 1
  fi
  local theme=$((RANDOM % 9 + 1))
  echo -e "${CYAN}Theme choisi: $theme${RESET}"
  "$bin" -t "$theme"
}

run_asciiquarium() {
  if has asciiquarium; then
    asciiquarium
    return 0
  fi
  if [ -x /usr/local/bin/asciiquarium ]; then
    /usr/local/bin/asciiquarium
    return 0
  fi
  echo -e "${RED}❌ 'asciiquarium' introuvable.${RESET}"
  return 1
}

run_fortune_cowsay() {
  need_cmd fortune || return 1
  need_cmd cowsay  || return 1
  if has lolcat; then
    fortune -s | cowsay | lolcat
  else
    fortune -s | cowsay
  fi
}

run_fortune_cowsay_random() {
  need_cmd fortune || return 1
  need_cmd cowsay  || return 1
  need_cmd shuf    || return 1
  need_cmd sed     || return 1
  need_cmd tr      || return 1

  local cow
  cow=$(cowsay -l | sed '1d' | tr ' ' '\n' | sed '/^$/d' | shuf -n 1)

  if has lolcat; then
    fortune -s | cowsay -f "$cow" | lolcat
  else
    fortune -s | cowsay -f "$cow"
  fi
}

run_cava() {
  need_cmd cava || return 1
  cava
}

run_mapscii() {
  if has mapscii; then
    mapscii
    return 0
  fi
  need_cmd telnet || return 1
  telnet mapscii.me
}

run_starwars() {
  need_cmd telnet || return 1
  telnet towel.blinkenlights.nl
}

run_text_ascii() {
  local mode="$1"
  need_cmd "$mode" || return 1

  echo
  read -rp "Texte à convertir: " txt
  echo
  if [ -z "$txt" ]; then
    echo -e "${YELLOW}Texte vide, retour menu.${RESET}"
    return 0
  fi

  if [ "$mode" = "toilet" ]; then
    if has lolcat; then
      toilet -f big -F border "$txt" | lolcat
    else
      toilet -f big -F border "$txt"
    fi
  else
    if has lolcat; then
      figlet "$txt" | lolcat
    else
      figlet "$txt"
    fi
  fi
}

run_aafire() {
  need_cmd aafire || return 1
  aafire
}

run_bb() {
  need_cmd bb || return 1
  bb
}

run_oneko() {
  need_cmd oneko || return 1
  oneko
}

run_bmon() {
  need_cmd bmon || return 1
  bmon
}

run_xeyes() {
  need_cmd xeyes || return 1
  xeyes
}

run_rig() {
  need_cmd rig || return 1
  rig
}

run_rev() {
  need_cmd rev || return 1
  echo
  read -rp "Texte a inverser: " txt
  echo "$txt" | rev
}

run_telehack() {
  need_cmd telnet || return 1
  telnet telehack.com
}

# ------------------------------------------------------
# BOUCLE PRINCIPALE
# ------------------------------------------------------

while true; do
  title
  print_item 1  pipes.sh   "pipes.sh"
  print_item 12 -          "pipes.sh  ↳ Random theme"
  print_item 2  cbonsai    "cbonsai"
  print_item 3  cmatrix    "cmatrix"
  print_item 4  asciiquarium "asciiquarium"
  print_item 5  nyancat    "nyancat"
  print_item 6  sl         "sl"
  print_item 7  hollywood  "hollywood"
  print_item 8  fortune    "fortune + cowsay"
  print_item 81 -          "fortune + cowsay  ↳ vache aléatoire"
  print_item 9  aafire     "aafire (terminal)"
  print_item A  figlet     "figlet"
  print_item B  toilet     "toilet"
  print_item C  cava       "cava (audio visualizer)"
  print_item D  -          "mapscii (ASCII map)"
  print_item E  telnet     "Star Wars (ASCII)"
  print_item F  bb         "bb demo"
  print_item G  oneko      "oneko (cat cursor)"
  print_item H  bmon       "bmon (network monitor)"
  print_item I  xeyes      "xeyes"
  print_item J  rig        "rig (random identity)"
  print_item K  rev        "rev (reverse text)"
  print_item L  telnet     "telehack"
  print_item Q  -          "Quitter"
  echo

  read -rp "Choix: " choice
  choice=$(echo "$choice" | tr '[:lower:]' '[:upper:]')

  case "$choice" in
    12) title; run_pipes_random; pause_back ;;
    1)  title; run_pipes; pause_back ;;
    2)  title; need_cmd cbonsai && cbonsai -li; pause_back ;;
    3)  title; need_cmd cmatrix && cmatrix; pause_back ;;
    4)  title; run_asciiquarium; pause_back ;;
    5)  title; need_cmd nyancat && nyancat; pause_back ;;
    6)  title; need_cmd sl && sl; pause_back ;;
    7)  title; need_cmd hollywood && hollywood; pause_back ;;
    81) title; run_fortune_cowsay_random; pause_back ;;
    8)  title; run_fortune_cowsay; pause_back ;;
    9)  title; run_aafire; pause_back ;;
    A)  title; run_text_ascii figlet; pause_back ;;
    B)  title; run_text_ascii toilet; pause_back ;;
    C)  title; run_cava; pause_back ;;
    D)  title; run_mapscii; pause_back ;;
    E)  title; run_starwars; pause_back ;;
    F)  title; run_bb; pause_back ;;
    G)  title; run_oneko; pause_back ;;
    H)  title; run_bmon; pause_back ;;
    I)  title; run_xeyes; pause_back ;;
    J)  title; run_rig; pause_back ;;
    K)  title; run_rev; pause_back ;;
    L)  title; run_telehack; pause_back ;;
    Q)  clear; exit 0 ;;
    *)  echo -e "${YELLOW}Choix invalide.${RESET}"; sleep 1 ;;
  esac
done
