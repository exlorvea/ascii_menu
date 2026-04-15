#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# install.sh - Bootstrap portable pour un dépôt "dotfiles"
#
# Objectifs (Linux) :
#  1) Détecter la distro (Debian/Ubuntu, Arch, Fedora) et installer des paquets
#     depuis packages/*.txt via apt/pacman/dnf.
#  2) Installer des outils "hors repo" via méthodes officielles (GitHub releases,
#     git clone + make, RubyGems, installation manuelle) + possibilité d'override.
#  3) Déployer les fichiers du repo vers $HOME (bash/.bashrc, scripts/, config/)
#     avec sauvegarde et permissions correctes.
#  4) Logger chaque tentative et afficher un tableau récapitulatif à la fin.
#  5) Sécurisé et idempotent : --dry-run, confirmation, sudo si requis.
#
# Sources officielles (références) :
#  - Fastfetch: https://github.com/fastfetch-cli/fastfetch  (README + releases)
#  - Neofetch:  https://github.com/dylanaraps/neofetch/wiki/Installation
#  - Lolcat:    https://github.com/busyloop/lolcat  + RubyGems docs (gem install)
#  - Asciiquarium: https://github.com/cmatsuoka/asciiquarium (README + CPAN deps)
#  - pipes.sh (optionnel): https://github.com/pipeseroni/pipes.sh
#
# Emplacement conseillé dans le dépôt :
#   <repo>/setup/install.sh
#
# Personnalisation :
#  - packages/common.txt + packages/<distro>.txt
#  - setup/tools.txt (liste d'outils, 1 par ligne) [optionnel]
#  - setup/tools.d/<outil>.sh (override par outil) [optionnel]
# -----------------------------------------------------------------------------

set -Eeuo pipefail

# ----------------------------- Codes de sortie -------------------------------
# 0  : succès (tout OK ou déjà présent, éventuellement des "skips" volontaire)
# 2  : distro non supportée (packages/tools via PM non exécutés)
# 10 : exécution terminée mais au moins une action a échoué
# -----------------------------------------------------------------------------

# ------------------------------ Valeurs défaut -------------------------------
DRY_RUN=0
VERBOSE=0
ASSUME_YES=0
NONINTERACTIVE=0

SKIP_PACKAGES=0
SKIP_TOOLS=0
SKIP_COPY=0

# Option de sécurité : interdire "curl|bash" par défaut.
ALLOW_CURL_BASH=0

# Sur Arch, une mise à jour complète (-Syu) est recommandée.
PACMAN_FULL_UPGRADE=1

BIN_DIR="${HOME}/.local/bin"
STATE_DIR="${HOME}/.local/state/dotfiles-install"
RUN_ID="$(date +%Y%m%d-%H%M%S)"
LOG_DIR="${STATE_DIR}/logs"
BACKUP_DIR="${STATE_DIR}/backups/${RUN_ID}"
LOG_FILE="${LOG_DIR}/install-${RUN_ID}.log"

# Déduire le chemin du repo à partir de ce script.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
PACKAGES_DIR="${REPO_ROOT}/packages"
CUSTOM_TOOLS_DIR="${SCRIPT_DIR}/tools.d"
TOOLS_LIST_FILE="${SCRIPT_DIR}/tools.txt"

# ------------------------------ Variables runtime ----------------------------
DISTRO_FAMILY="unknown"  # debian|arch|fedora|unsupported
PM=""                    # apt|pacman|dnf
PKG_FILE=""              # packages/<...>.txt
OS_ID=""
OS_LIKE=""
OS_VERSION=""

SUDO=""                  # "sudo" ou vide si root

LAST_CMD_OUTPUT=""       # extrait de sortie (pour erreurs)

# Résultats sous forme de lignes "STATUS|CIBLE|DETAILS"
RESULT_LINES=()
FAIL_COUNT=0
UNSUPPORTED_COUNT=0

# ------------------------------ Aide / usage --------------------------------
usage() {
  cat <<'EOF'
Usage:
  setup/install.sh [options]

Options:
  -n, --dry-run           Simule (n'effectue aucune modification)
  -v, --verbose           Mode verbeux (affiche les commandes)
  -y, --yes               Répond "oui" aux confirmations
      --non-interactive   Refuse par défaut les actions destructives (si pas --yes)
      --no-packages       Ne pas installer packages/*.txt
      --no-tools          Ne pas installer les outils additionnels
      --no-copy           Ne pas déployer les fichiers du repo vers $HOME
      --bin-dir DIR       Répertoire de destination pour scripts/ (défaut: ~/.local/bin)
      --log-file FILE     Chemin du fichier log
      --allow-curl-bash   Autorise explicitement les installateurs "curl|bash"
      --no-pacman-upgrade Sur Arch: ne pas lancer pacman -Syu automatiquement
  -h, --help              Affiche cette aide

Exemples:
  bash setup/install.sh --dry-run --verbose
  bash setup/install.sh --yes
EOF
}

# ------------------------------ Utilitaires ---------------------------------
ts() { date +"%Y-%m-%d %H:%M:%S%z"; }

log() {
  # Log sur stdout + fichier log (sans duplication de sortie des commandes)
  local msg="$*"
  printf "[%s] %s\n" "$(ts)" "$msg" | tee -a "$LOG_FILE"
}

warn() { log "ATTENTION: $*"; }
err()  { log "ERREUR: $*"; }

record() {
  local status="$1" target="$2" details="$3"
  RESULT_LINES+=("${status}|${target}|${details}")
  if [[ "$status" == "ECHEC" ]]; then
    ((FAIL_COUNT++)) || true
  fi
  if [[ "$status" == "SKIP" && "$details" == *"distro non supportée"* ]]; then
    ((UNSUPPORTED_COUNT++)) || true
  fi
}

have_cmd() { command -v "$1" >/dev/null 2>&1; }

confirm() {
  local prompt="$1"
  if ((ASSUME_YES)); then
    return 0
  fi
  if ((NONINTERACTIVE)) || [[ ! -t 0 ]]; then
    return 1
  fi
  local ans=""
  read -r -p "${prompt} [o/N] " ans
  case "${ans,,}" in
    o|oui|y|yes) return 0 ;;
    *) return 1 ;;
  esac
}

run_cmd() {
  # run_cmd "Description" cmd...
  local desc="$1"; shift
  local -a cmd=( "$@" )

  log "${desc}"
  if ((DRY_RUN)); then
    log "DRY-RUN: ${cmd[*]}"
    LAST_CMD_OUTPUT=""
    return 0
  fi

  local tmp rc
  tmp="$(mktemp)"
  if ((VERBOSE)); then
    log "+ ${cmd[*]}"
  fi

  set +e
  "${cmd[@]}" 2>&1 | tee -a "$LOG_FILE" | tee "$tmp"
  rc=${PIPESTATUS[0]}
  set -e

  # On garde un extrait final (utile si erreur) et sans codes ANSI
  LAST_CMD_OUTPUT="$(tail -n 20 "$tmp" \
    | sed -E 's/\x1B\[[0-9;]*[mK]//g' \
    | tr '\n' ' ' \
    | sed -E 's/[[:space:]]+/ /g')"
  rm -f "$tmp"
  return "$rc"
}

ensure_dirs() {
  mkdir -p "$LOG_DIR" "$BACKUP_DIR" "$BIN_DIR"
}

init_sudo() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    SUDO=""
  else
    if have_cmd sudo; then
      SUDO="sudo"
    else
      SUDO=""
    fi
  fi
}

# ------------------------------ Détection distro -----------------------------
detect_distro() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-}"
    OS_LIKE="${ID_LIKE:-}"
    OS_VERSION="${VERSION_ID:-}"
  fi

  # Détection orientée "pratique": on regarde d'abord le gestionnaire de paquets.
  if have_cmd apt-get || [[ "${OS_ID}" =~ ^(debian|ubuntu)$ ]] || [[ "${OS_LIKE}" == *"debian"* ]]; then
    DISTRO_FAMILY="debian"
    PM="apt"
    PKG_FILE="${PACKAGES_DIR}/debian-ubuntu.txt"
    return 0
  fi

  if have_cmd pacman || [[ "${OS_ID}" == "arch" ]] || [[ "${OS_LIKE}" == *"arch"* ]]; then
    DISTRO_FAMILY="arch"
    PM="pacman"
    PKG_FILE="${PACKAGES_DIR}/arch.txt"
    return 0
  fi

  if have_cmd dnf || [[ "${OS_ID}" == "fedora" ]] || [[ "${OS_LIKE}" == *"fedora"* ]] || [[ "${OS_LIKE}" == *"rhel"* ]]; then
    DISTRO_FAMILY="fedora"
    PM="dnf"
    PKG_FILE="${PACKAGES_DIR}/fedora.txt"
    return 0
  fi

  DISTRO_FAMILY="unsupported"
  PM=""
  PKG_FILE=""
  return 2
}

# ------------------------------ Gestion paquets ------------------------------
pkg_installed() {
  local pkg="$1"
  case "$PM" in
    apt)    dpkg -s "$pkg" >/dev/null 2>&1 ;;
    pacman) pacman -Qi "$pkg" >/dev/null 2>&1 ;;
    dnf)    rpm -q "$pkg" >/dev/null 2>&1 ;;
    *)      return 1 ;;
  esac
}

pm_prepare() {
  case "$PM" in
    apt)
      if [[ -z "$SUDO" && "${EUID:-$(id -u)}" -ne 0 ]]; then
        warn "sudo indisponible: impossible d'installer des paquets via apt."
        return 1
      fi
      run_cmd "Préparation apt: mise à jour de l'index" $SUDO apt-get update
      ;;
    pacman)
      if [[ -z "$SUDO" && "${EUID:-$(id -u)}" -ne 0 ]]; then
        warn "sudo indisponible: impossible d'installer des paquets via pacman."
        return 1
      fi
      if ((PACMAN_FULL_UPGRADE)); then
        if confirm "Sur Arch, lancer une mise à jour complète (pacman -Syu) ?" ; then
          run_cmd "Préparation pacman: mise à jour complète" $SUDO pacman -Syu --noconfirm
        else
          warn "Mise à jour complète refusée. Certaines installations peuvent échouer (db obsolète)."
          record "SKIP" "packages:pacman -Syu" "refus utilisateur"
        fi
      else
        record "SKIP" "packages:pacman -Syu" "--no-pacman-upgrade"
      fi
      ;;
    dnf)
      if [[ -z "$SUDO" && "${EUID:-$(id -u)}" -ne 0 ]]; then
        warn "sudo indisponible: impossible d'installer des paquets via dnf."
        return 1
      fi
      # dnf gère le cache automatiquement; makecache accélère parfois.
      run_cmd "Préparation dnf: makecache" $SUDO dnf -y makecache
      ;;
    *)
      return 1 ;;
  esac
}

pm_install_pkg() {
  # Installe un paquet via le PM. Retourne 0 si OK.
  local pkg="$1"
  case "$PM" in
    apt)
      run_cmd "Installation paquet: ${pkg}" $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y "$pkg"
      ;;
    pacman)
      run_cmd "Installation paquet: ${pkg}" $SUDO pacman -S --noconfirm --needed "$pkg"
      ;;
    dnf)
      run_cmd "Installation paquet: ${pkg}" $SUDO dnf install -y "$pkg"
      ;;
    *)
      return 1 ;;
  esac
}

install_packages_file() {
  local file="$1" label="$2"
  if [[ ! -f "$file" ]]; then
    record "SKIP" "packages:${label}" "fichier introuvable: ${file}"
    return 0
  fi

  log "Lecture des paquets: ${file}"
  local line pkg
  while IFS= read -r line || [[ -n "$line" ]]; do
    # Retire commentaires et espaces
    line="${line%%#*}"
    line="$(echo "$line" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')"
    [[ -z "$line" ]] && continue

    pkg="${line%% *}"
    [[ -z "$pkg" ]] && continue

    local optional=0
    if [[ "$pkg" == \?* ]]; then
      optional=1
      pkg="${pkg#\?}"
    fi

    local target="pkg:${pkg}"
    if [[ "$DISTRO_FAMILY" == "unsupported" || -z "$PM" ]]; then
      record "SKIP" "$target" "distro non supportée"
      continue
    fi

    if pkg_installed "$pkg"; then
      record "DEJA" "$target" "déjà installé"
      continue
    fi

    if [[ -z "$SUDO" && "${EUID:-$(id -u)}" -ne 0 ]]; then
      record "ECHEC" "$target" "sudo indisponible (root requis pour installer des paquets)"
      continue
    fi

    if pm_install_pkg "$pkg"; then
      record "OK" "$target" "installé via ${PM}"
    else
      if ((optional)); then
        record "SKIP" "$target" "paquet optionnel non installé: ${LAST_CMD_OUTPUT:-voir log}"
      else
        record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec (voir log)}"
      fi
    fi
  done < "$file"
}

# --------------------------- Téléchargements GitHub --------------------------
gh_latest_release_json() {
  # $1 = owner/repo
  curl -fsSL "https://api.github.com/repos/$1/releases/latest"
}

gh_pick_asset_url() {
  # $1 repo, $2 regex (extended), retourne url sur stdout
  local repo="$1" regex="$2"
  local json
  if ! json="$(gh_latest_release_json "$repo")"; then
    return 1
  fi
  # Extraction naive JSON -> url (sans jq)
  # On imprime les couples name/url puis on filtre.
  # shellcheck disable=SC2001
  echo "$json" \
    | tr -d '\r' \
    | awk -v RS=',' '
        /"name":/ {gsub(/.*"name":"|".*/,"",$0); name=$0}
        /"browser_download_url":/ {gsub(/.*"browser_download_url":"|".*/,"",$0); url=$0; if (name != "" && url != "") print name "\t" url; name=""; url="";}
      ' \
    | grep -E "$regex" \
    | head -n1 \
    | cut -f2
}

download_file() {
  # $1 url, $2 dest
  local url="$1" dest="$2"
  run_cmd "Téléchargement: ${url}" curl -fL --retry 3 --retry-delay 2 -o "$dest" "$url"
}

run_curl_bash() {
  # Exécute un installateur du type: curl -fsSL URL | bash
  # Sécurité: nécessite --allow-curl-bash et confirmation (sauf --yes).
  # $1: URL, le reste: arguments passés à bash -s --
  local url="$1"; shift || true

  if ((ALLOW_CURL_BASH == 0)); then
    err "Refus d'exécuter 'curl|bash' sans --allow-curl-bash (URL: $url)"
    return 1
  fi

  if ! confirm "Exécuter un installateur distant via curl|bash depuis ${url} ?" ; then
    warn "Action curl|bash refusée."
    return 1
  fi

  if ((DRY_RUN)); then
    log "DRY-RUN: curl -fsSL \"$url\" | bash -s -- $*"
    return 0
  fi

  run_cmd "curl|bash: ${url}" bash -c "curl -fsSL \"$url\" | bash -s -- $*"
}

pip_user_install() {
  # Installe un paquet PyPI pour l'utilisateur (sans sudo) :
  # python3 -m pip install --user <package>
  # $1: package (PyPI)
  local pkg="$1"
  if ! have_cmd python3; then
    return 1
  fi
  if ! python3 -m pip --version >/dev/null 2>&1; then
    return 1
  fi
  if ((DRY_RUN)); then
    log "DRY-RUN: python3 -m pip install --user $pkg"
    return 0
  fi
  run_cmd "pip (user) install: ${pkg}" python3 -m pip install --user "$pkg"
}

sha256_of() {
  # portable-ish: sha256sum sur Linux
  sha256sum "$1" | awk '{print $1}'
}

verify_against_sha256s() {
  # $1 sha256s_file, $2 asset_name, $3 downloaded_file
  local sha_file="$1" asset_name="$2" file="$3"
  if ! have_cmd sha256sum; then
    warn "sha256sum absent: vérification SHA256 ignorée."
    return 0
  fi
  if [[ ! -f "$sha_file" ]]; then
    warn "SHA256SUMS introuvable: vérification ignorée."
    return 0
  fi

  # Le fichier SHA256SUMS peut contenir des chemins; on matche la fin.
  local expected=""
  expected="$(grep -E "([[:space:]]|/)$asset_name$" "$sha_file" | head -n1 | awk '{print $1}')"
  if [[ -z "$expected" ]]; then
    warn "Entrée SHA256 pour '$asset_name' introuvable: vérification ignorée."
    return 0
  fi

  local got=""
  got="$(sha256_of "$file")"
  if [[ "$got" != "$expected" ]]; then
    return 1
  fi
  return 0
}

# ------------------------------ Installation outils --------------------------
arch_tag() {
  # Map uname -m vers libellés utilisés par fastfetch releases
  case "$(uname -m)" in
    x86_64|amd64) echo "amd64" ;;
    aarch64|arm64) echo "aarch64" ;;
    i686|i386) echo "i686" ;;
    armv7l) echo "armv7l" ;;
    armv6l) echo "armv6l" ;;
    ppc64le) echo "ppc64le" ;;
    s390x) echo "s390x" ;;
    *) echo "" ;;
  esac
}

ensure_path_hint() {
  # Affiche un rappel si BIN_DIR pas dans PATH
  case ":$PATH:" in
    *":$BIN_DIR:"*) return 0 ;;
    *)
      warn "Le répertoire '$BIN_DIR' n'est pas dans PATH. Ajoute ceci dans ton ~/.bashrc :"
      warn "export PATH=\"\$PATH:$BIN_DIR\""
      ;;
  esac
}

install_tool_fastfetch() {
  local target="tool:fastfetch"
  if have_cmd fastfetch; then
    record "DEJA" "$target" "commande disponible"
    return 0
  fi

  # 1) Tentative via gestionnaire de paquets si supporté
  if [[ "$DISTRO_FAMILY" != "unsupported" && -n "$PM" ]]; then
    if [[ -n "$SUDO" || "${EUID:-$(id -u)}" -eq 0 ]]; then
      if pm_install_pkg "fastfetch"; then
        record "OK" "$target" "installé via ${PM}"
        return 0
      fi
      # On continue vers fallback GitHub
      warn "fastfetch non installé via ${PM}, tentative via GitHub releases."
    else
      warn "fastfetch via ${PM} nécessite root/sudo; fallback GitHub (user-local)."
    fi
  fi

  # 2) Fallback officiel: GitHub release (tar.gz) -> ~/.local/bin
  local arch
  arch="$(arch_tag)"
  if [[ -z "$arch" ]]; then
    record "ECHEC" "$target" "architecture non reconnue: $(uname -m)"
    return 1
  fi

  local repo="fastfetch-cli/fastfetch"
  # On préfère l'archive non-polyfilled; sinon polyfilled.
  local url
  url="$(gh_pick_asset_url "$repo" "fastfetch-linux-${arch}\\.tar\\.gz$")" || true
  if [[ -z "$url" ]]; then
    url="$(gh_pick_asset_url "$repo" "fastfetch-linux-${arch}-polyfilled\\.tar\\.gz$")" || true
  fi
  if [[ -z "$url" ]]; then
    record "ECHEC" "$target" "asset introuvable pour linux-${arch} (voir releases du repo)"
    return 1
  fi

  local sha_url sha_name
  sha_url="$(gh_pick_asset_url "$repo" "^SHA256SUMS$")" || true
  sha_name="SHA256SUMS"

  local tmpd tarball sha_file
  tmpd="$(mktemp -d)"
  tarball="${tmpd}/fastfetch.tar.gz"
  sha_file="${tmpd}/${sha_name}"

  if ! download_file "$url" "$tarball"; then
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec téléchargement}"
    rm -rf "$tmpd"
    return 1
  fi

  # Vérification SHA si disponible et si on a pu télécharger SHA256SUMS
  if [[ -n "${sha_url:-}" ]]; then
    download_file "$sha_url" "$sha_file" || true
    local asset_name
    asset_name="$(basename "$url")"
    if ! verify_against_sha256s "$sha_file" "$asset_name" "$tarball"; then
      record "ECHEC" "$target" "échec vérification SHA256 (fichier corrompu ou spoof)"
      rm -rf "$tmpd"
      return 1
    fi
  else
    warn "SHA256SUMS non trouvé via API GitHub: vérification ignorée."
  fi

  if ((DRY_RUN)); then
    record "SKIP" "$target" "dry-run (tar.gz téléchargé virtuellement)"
    rm -rf "$tmpd"
    return 0
  fi

  local extract="${tmpd}/extract"
  mkdir -p "$extract"
  if ! run_cmd "Extraction fastfetch" tar -xzf "$tarball" -C "$extract"; then
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec extraction}"
    rm -rf "$tmpd"
    return 1
  fi

  # Trouver le binaire fastfetch dans l'archive
  local bin
  bin="$(find "$extract" -type f -name fastfetch -perm -u+x 2>/dev/null | head -n1 || true)"
  if [[ -z "$bin" ]]; then
    bin="$(find "$extract" -type f -name fastfetch 2>/dev/null | head -n1 || true)"
  fi
  if [[ -z "$bin" ]]; then
    record "ECHEC" "$target" "binaire fastfetch introuvable dans l'archive"
    rm -rf "$tmpd"
    return 1
  fi

  if run_cmd "Installation fastfetch (user-local)" install -m 0755 "$bin" "${BIN_DIR}/fastfetch"; then
    record "OK" "$target" "installé depuis GitHub releases -> ${BIN_DIR}/fastfetch"
    ensure_path_hint
    rm -rf "$tmpd"
    return 0
  else
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec install}"
    rm -rf "$tmpd"
    return 1
  fi
}

install_tool_neofetch() {
  local target="tool:neofetch"
  if have_cmd neofetch; then
    record "DEJA" "$target" "commande disponible"
    return 0
  fi

  # Stratégie robuste (multi-distro): installation universelle depuis le repo officiel
  # via git clone + make install, avec PREFIX user-local.
  if ! have_cmd git; then
    if [[ "$DISTRO_FAMILY" != "unsupported" && -n "$PM" && ( -n "$SUDO" || "${EUID:-$(id -u)}" -eq 0 ) ]]; then
      pm_install_pkg git || true
    fi
  fi
  if ! have_cmd git; then
    record "ECHEC" "$target" "git requis pour installer neofetch (absent)"
    return 1
  fi

  if ! have_cmd make; then
    if [[ "$DISTRO_FAMILY" != "unsupported" && -n "$PM" && ( -n "$SUDO" || "${EUID:-$(id -u)}" -eq 0 ) ]]; then
      pm_install_pkg make || true
    fi
  fi
  if ! have_cmd make; then
    record "ECHEC" "$target" "make requis pour installer neofetch (absent)"
    return 1
  fi

  local tmpd
  tmpd="$(mktemp -d)"
  if ! run_cmd "Clonage neofetch" git clone --depth 1 https://github.com/dylanaraps/neofetch "$tmpd/neofetch"; then
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec git clone}"
    rm -rf "$tmpd"
    return 1
  fi

  if ((DRY_RUN)); then
    record "SKIP" "$target" "dry-run (git clone + make install simulés)"
    rm -rf "$tmpd"
    return 0
  fi

  if run_cmd "Installation neofetch (PREFIX=${HOME}/.local)" make -C "$tmpd/neofetch" PREFIX="${HOME}/.local" install; then
    record "OK" "$target" "installé via make PREFIX=~/.local"
    ensure_path_hint
    rm -rf "$tmpd"
    return 0
  else
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec make install}"
    rm -rf "$tmpd"
    return 1
  fi
}

install_tool_lolcat() {
  local target="tool:lolcat"
  if have_cmd lolcat; then
    record "DEJA" "$target" "commande disponible"
    return 0
  fi

  # 1) Préférer les dépôts de la distro si possible (plus simple).
  if [[ "$DISTRO_FAMILY" != "unsupported" && -n "$PM" && ( -n "$SUDO" || "${EUID:-$(id -u)}" -eq 0 ) ]]; then
    if pm_install_pkg "lolcat"; then
      record "OK" "$target" "installé via ${PM}"
      return 0
    fi
  fi

  # 2) Fallback RubyGems (gem install) en user-install.
  if ! have_cmd gem; then
    if [[ "$DISTRO_FAMILY" != "unsupported" && -n "$PM" && ( -n "$SUDO" || "${EUID:-$(id -u)}" -eq 0 ) ]]; then
      pm_install_pkg ruby || true
      pm_install_pkg rubygems || true
    fi
  fi
  if ! have_cmd gem; then
    record "ECHEC" "$target" "gem (RubyGems) introuvable; impossible d'installer lolcat via gem"
    return 1
  fi

  if ((DRY_RUN)); then
    record "SKIP" "$target" "dry-run (gem install --user-install lolcat)"
    return 0
  fi

  if run_cmd "Installation lolcat via RubyGems (--user-install)" gem install --user-install --no-document lolcat; then
    record "OK" "$target" "installé via RubyGems (user)"
    if have_cmd ruby; then
      local gem_bindir
      gem_bindir="$(ruby -rrubygems -e 'puts File.join(Gem.user_dir, "bin")' 2>/dev/null || true)"
      if [[ -n "$gem_bindir" ]]; then
        case ":$PATH:" in
          *":$gem_bindir:"*) : ;;
          *)
            warn "Le bin RubyGems user n'est pas dans PATH: ${gem_bindir}"
            warn "Ajoute dans ~/.bashrc : export PATH=\"\$PATH:${gem_bindir}\""
            ;;
        esac
      fi
    fi
    return 0
  else
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec gem install}"
    return 1
  fi
}

install_tool_asciiquarium() {
  local target="tool:asciiquarium"
  if have_cmd asciiquarium; then
    record "DEJA" "$target" "commande disponible"
    return 0
  fi

  # 1) Si la distro fournit un paquet (Arch/Fedora), c'est le plus simple.
  if [[ "$DISTRO_FAMILY" != "unsupported" && -n "$PM" && ( -n "$SUDO" || "${EUID:-$(id -u)}" -eq 0 ) ]]; then
    if pm_install_pkg "asciiquarium"; then
      record "OK" "$target" "installé via ${PM}"
      return 0
    fi
  fi

  # 2) Fallback upstream: script Perl + dépendances CPAN (Term::Animation).
  if [[ "$DISTRO_FAMILY" == "debian" && -n "$PM" && ( -n "$SUDO" || "${EUID:-$(id -u)}" -eq 0 ) ]]; then
    pm_install_pkg perl || true
    pm_install_pkg libcurses-perl || true
    pm_install_pkg cpanminus || true
  fi

  if ! have_cmd perl; then
    record "ECHEC" "$target" "perl requis (introuvable)"
    return 1
  fi

  if [[ "$DISTRO_FAMILY" == "debian" && ( -n "$SUDO" || "${EUID:-$(id -u)}" -eq 0 ) ]]; then
    if have_cmd cpanm; then
      if ! run_cmd "CPAN: installation Term::Animation (cpanm --notest)" $SUDO cpanm --notest Term::Animation; then
        warn "cpanm a échoué, tentative via cpan (mode par défaut)."
      fi
    fi
    if ! perl -MTerm::Animation -e 1 >/dev/null 2>&1; then
      if have_cmd cpan; then
        run_cmd "CPAN: installation Term::Animation (cpan -T -i)" $SUDO env PERL_MM_USE_DEFAULT=1 cpan -T -i Term::Animation || true
      fi
    fi
  fi

  if ! perl -MTerm::Animation -e 1 >/dev/null 2>&1; then
    record "ECHEC" "$target" "module Perl Term::Animation non disponible (CPAN a échoué?)"
    return 1
  fi

  local url="https://raw.githubusercontent.com/cmatsuoka/asciiquarium/master/asciiquarium"
  local dest="${BIN_DIR}/asciiquarium"

  if ((DRY_RUN)); then
    record "SKIP" "$target" "dry-run (curl -> ${dest})"
    return 0
  fi

  if run_cmd "Installation asciiquarium (script)" curl -fsSL -o "$dest" "$url"; then
    chmod 0755 "$dest" || true
    record "OK" "$target" "installé (script upstream) -> ${dest}"
    ensure_path_hint
    return 0
  else
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec curl}"
    return 1
  fi
}

install_tool_cowsay() {
  local target="tool:cowsay"
  if have_cmd cowsay; then
    record "DEJA" "$target" "commande disponible"
    return 0
  fi
  if [[ "$DISTRO_FAMILY" == "unsupported" || -z "$PM" ]]; then
    record "SKIP" "$target" "distro non supportée"
    return 0
  fi
  if [[ -z "$SUDO" && "${EUID:-$(id -u)}" -ne 0 ]]; then
    record "ECHEC" "$target" "sudo indisponible (root requis via ${PM})"
    return 1
  fi
  if pm_install_pkg cowsay; then
    record "OK" "$target" "installé via ${PM}"
  else
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec install}"
    return 1
  fi
}

install_tool_fortune() {
  local target="tool:fortune"
  if have_cmd fortune; then
    record "DEJA" "$target" "commande disponible"
    return 0
  fi
  if [[ "$DISTRO_FAMILY" == "unsupported" || -z "$PM" ]]; then
    record "SKIP" "$target" "distro non supportée"
    return 0
  fi
  if [[ -z "$SUDO" && "${EUID:-$(id -u)}" -ne 0 ]]; then
    record "ECHEC" "$target" "sudo indisponible (root requis via ${PM})"
    return 1
  fi
  if pm_install_pkg fortune-mod; then
    record "OK" "$target" "installé via ${PM} (fortune-mod)"
  else
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec install}"
    return 1
  fi
}

install_tool_pipes_sh() {
  local target="tool:pipes.sh"
  if have_cmd pipes.sh; then
    record "DEJA" "$target" "commande disponible"
    return 0
  fi
  local url="https://raw.githubusercontent.com/pipeseroni/pipes.sh/master/pipes.sh"
  local dest="${BIN_DIR}/pipes.sh"
  if ((DRY_RUN)); then
    record "SKIP" "$target" "dry-run (curl -> ${dest})"
    return 0
  fi
  if run_cmd "Installation pipes.sh (script)" curl -fsSL -o "$dest" "$url"; then
    chmod 0755 "$dest" || true
    record "OK" "$target" "installé (script upstream) -> ${dest}"
    ensure_path_hint
    return 0
  else
    record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec curl}"
    return 1
  fi
}

run_custom_tool_if_any() {
  local tool="$1"
  local file="${CUSTOM_TOOLS_DIR}/${tool}.sh"
  local fn="install_${tool//[^a-zA-Z0-9]/_}"

  if [[ ! -f "$file" ]]; then
    return 101
  fi

  # shellcheck disable=SC1090
  source "$file"

  if ! declare -F "$fn" >/dev/null 2>&1; then
    record "ECHEC" "tool:${tool}" "override présent mais fonction '${fn}()' absente"
    return 1
  fi

  if "$fn"; then
    record "OK" "tool:${tool}" "installé via override (${file})"
    return 0
  else
    record "ECHEC" "tool:${tool}" "override en échec (voir log)"
    return 1
  fi
}

install_tools() {
  local -a tools=(fastfetch neofetch lolcat asciiquarium cowsay fortune pipes.sh)

  if [[ -f "$TOOLS_LIST_FILE" ]]; then
    tools=()
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%%#*}"
      line="$(echo "$line" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')"
      [[ -z "$line" ]] && continue
      tools+=("$line")
    done < "$TOOLS_LIST_FILE"
    log "Liste d'outils chargée depuis ${TOOLS_LIST_FILE}: ${tools[*]}"
  fi

  local tool
  for tool in "${tools[@]}"; do
    if run_custom_tool_if_any "$tool"; then
      continue
    else
      local rc=$?
      if [[ $rc -ne 101 && $rc -ne 0 ]]; then
        continue
      fi
    fi

    case "$tool" in
      fastfetch)    install_tool_fastfetch ;;
      neofetch)     install_tool_neofetch ;;
      lolcat)       install_tool_lolcat ;;
      asciiquarium) install_tool_asciiquarium ;;
      cowsay)       install_tool_cowsay ;;
      fortune)      install_tool_fortune ;;
      pipes.sh)     install_tool_pipes_sh ;;
      *)
        record "SKIP" "tool:${tool}" "outil non géré (ajoute un override dans setup/tools.d/)"
        ;;
    esac
  done
}

# ------------------------------ Déploiement fichiers -------------------------
backup_path_for() {
  local dest="$1"
  local rel="${dest#${HOME}/}"
  printf "%s/%s" "$BACKUP_DIR" "$rel"
}

backup_file() {
  local dest="$1"
  local bkp
  bkp="$(backup_path_for "$dest")"
  mkdir -p "$(dirname "$bkp")"
  cp -a "$dest" "$bkp"
}

deploy_file() {
  local src="$1" dest="$2" mode="${3:-}"
  local target="copy:${dest}"

  if [[ ! -f "$src" ]]; then
    record "SKIP" "$target" "source introuvable: ${src}"
    return 0
  fi

  if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
    record "DEJA" "$target" "déjà à jour"
    return 0
  fi

  if [[ -e "$dest" ]]; then
    if ! confirm "Le fichier ${dest} existe et sera remplacé (backup créé). Continuer ?" ; then
      record "SKIP" "$target" "refus utilisateur"
      return 0
    fi
  fi

  if ((DRY_RUN)); then
    record "SKIP" "$target" "dry-run (copie simulée)"
    return 0
  fi

  if [[ -e "$dest" ]]; then
    backup_file "$dest"
  fi

  mkdir -p "$(dirname "$dest")"
  cp -a "$src" "$dest"
  [[ -n "$mode" ]] && chmod "$mode" "$dest" || true
  record "OK" "$target" "déployé (backup: ${BACKUP_DIR})"
}

rsync_available() { have_cmd rsync; }

deploy_dir_rsync() {
  local src="$1" dest="$2"
  local target="copy:${dest}"

  if [[ ! -d "$src" ]]; then
    record "SKIP" "$target" "source introuvable: ${src}"
    return 0
  fi

  mkdir -p "$dest"

  local diff_out=""
  if rsync_available; then
    diff_out="$(rsync -a --checksum --dry-run "$src" "$dest" || true)"
    if [[ -z "$diff_out" ]]; then
      record "DEJA" "$target" "déjà à jour"
      return 0
    fi
  fi

  if ! confirm "Déployer le répertoire ${src} vers ${dest} (backup des fichiers remplacés) ?" ; then
    record "SKIP" "$target" "refus utilisateur"
    return 0
  fi

  if ((DRY_RUN)); then
    record "SKIP" "$target" "dry-run (rsync simulé)"
    return 0
  fi

  mkdir -p "$BACKUP_DIR/.rsync-backup"
  if rsync_available; then
    if run_cmd "Déploiement rsync: ${src} -> ${dest}" rsync -a --checksum --backup --backup-dir="$BACKUP_DIR/.rsync-backup" "$src" "$dest"; then
      record "OK" "$target" "déployé via rsync (backup: ${BACKUP_DIR}/.rsync-backup)"
      return 0
    else
      record "ECHEC" "$target" "${LAST_CMD_OUTPUT:-échec rsync}"
      return 1
    fi
  else
    warn "rsync absent: fallback cp -a (backup global)."
    if [[ -d "$dest" ]]; then
      cp -a "$dest" "$(backup_path_for "$dest")" || true
    fi
    cp -a "$src" "$dest"
    record "OK" "$target" "déployé via cp -a (backup: ${BACKUP_DIR})"
  fi
}

deploy_repo_files() {
  deploy_file "${REPO_ROOT}/bash/.bashrc" "${HOME}/.bashrc" "0644"

  if [[ -d "${REPO_ROOT}/scripts" ]]; then
    deploy_dir_rsync "${REPO_ROOT}/scripts/" "${BIN_DIR}/"
    if ((DRY_RUN)); then
      :
    else
      find "${BIN_DIR}" -maxdepth 1 -type f -print0 2>/dev/null | xargs -0 chmod 0755 2>/dev/null || true
    fi
  else
    record "SKIP" "copy:${BIN_DIR}" "répertoire scripts/ absent"
  fi

  if [[ -d "${REPO_ROOT}/config/.config" ]]; then
    deploy_dir_rsync "${REPO_ROOT}/config/.config/" "${HOME}/.config/"
  else
    if [[ -d "${REPO_ROOT}/config" ]]; then
      warn "config/.config absent. Structure recommandée: config/.config/<app>/..."
      record "SKIP" "copy:${HOME}/.config" "config/.config/ absent"
    else
      record "SKIP" "copy:${HOME}/.config" "répertoire config/ absent"
    fi
  fi
}

# ------------------------------ Résumé final --------------------------------
print_summary() {
  echo
  log "Résumé"
  printf "%-10s  %-28s  %s\n" "STATUT" "CIBLE" "DETAILS" | tee -a "$LOG_FILE"
  printf "%-10s  %-28s  %s\n" "------" "-----" "-------" | tee -a "$LOG_FILE"

  local line status target details
  for line in "${RESULT_LINES[@]}"; do
    IFS='|' read -r status target details <<<"$line"
    printf "%-10s  %-28s  %s\n" "$status" "$target" "$details" | tee -a "$LOG_FILE"
  done

  echo
  log "Log:    ${LOG_FILE}"
  log "Backup: ${BACKUP_DIR}"
}

# ------------------------------ Parse arguments ------------------------------
parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -n|--dry-run) DRY_RUN=1 ;;
      -v|--verbose) VERBOSE=1 ;;
      -y|--yes) ASSUME_YES=1 ;;
      --non-interactive) NONINTERACTIVE=1 ;;
      --no-packages) SKIP_PACKAGES=1 ;;
      --no-tools) SKIP_TOOLS=1 ;;
      --no-copy) SKIP_COPY=1 ;;
      --bin-dir) BIN_DIR="$2"; shift ;;
      --log-file) LOG_FILE="$2"; shift ;;
      --allow-curl-bash) ALLOW_CURL_BASH=1 ;;
      --no-pacman-upgrade) PACMAN_FULL_UPGRADE=0 ;;
      -h|--help) usage; exit 0 ;;
      *)
        err "Option inconnue: $1"
        usage
        exit 1
        ;;
    esac
    shift
  done
}

# ----------------------------------- Main -----------------------------------
main() {
  parse_args "$@"

  LOG_DIR="$(dirname "$LOG_FILE")"
  ensure_dirs
  init_sudo

  log "Dépôt: ${REPO_ROOT}"
  log "BIN:   ${BIN_DIR}"
  log "DRY:   ${DRY_RUN} | VERBOSE: ${VERBOSE} | YES: ${ASSUME_YES} | NON-INTERACTIVE: ${NONINTERACTIVE}"

  if detect_distro; then
    log "Distro détectée: family=${DISTRO_FAMILY} (id=${OS_ID:-?} like=${OS_LIKE:-?} version=${OS_VERSION:-?})"
  else
    warn "Distro non supportée pour l'installation de paquets (apt/pacman/dnf)."
    record "SKIP" "distro" "distro non supportée"
  fi

  if ((SKIP_PACKAGES == 0)) && [[ "$DISTRO_FAMILY" != "unsupported" && -n "$PM" ]]; then
    pm_prepare || true
  fi

  if ((SKIP_PACKAGES == 0)); then
    if [[ "$DISTRO_FAMILY" == "unsupported" || -z "$PM" ]]; then
      record "SKIP" "packages" "distro non supportée"
    else
      install_packages_file "${PACKAGES_DIR}/common.txt" "common"
      install_packages_file "$PKG_FILE" "$DISTRO_FAMILY"
    fi
  else
    record "SKIP" "packages" "--no-packages"
  fi

  if ((SKIP_TOOLS == 0)); then
    install_tools
  else
    record "SKIP" "tools" "--no-tools"
  fi

  if ((SKIP_COPY == 0)); then
    deploy_repo_files
  else
    record "SKIP" "copy" "--no-copy"
  fi

  print_summary

  if ((FAIL_COUNT > 0)); then
    err "Certaines actions ont échoué: ${FAIL_COUNT}. Voir le log."
    exit 10
  fi

  if [[ "$DISTRO_FAMILY" == "unsupported" ]]; then
    exit 2
  fi

  exit 0
}

main "$@"
