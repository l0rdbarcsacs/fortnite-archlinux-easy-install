#!/usr/bin/env bash
# fortnite-gaming.sh
#
# Gaming stack for Fortnite on Arch with the CachyOS EAC kernel:
# Heroic (bin), Proton CachyOS SLR and GameMode. It does NOT touch the kernel,
# GRUB or Secure Boot; scripts/fortnite-eac.sh takes care of that.
#
# Usage:
#   sudo ./scripts/fortnite-gaming.sh install
#   ./scripts/fortnite-gaming.sh status
#   ./scripts/fortnite-gaming.sh --dry-run install
#
# install uses a temporary pacman.conf with the [cachyos] repo only for these
# packages. It never upgrades the whole system.

set -Eeuo pipefail
IFS=$'\n\t'

readonly SCRIPT_NAME="${0##*/}"
readonly KEY_FPR="882DCFE48E2051D48E2562ABF3B607488DB35A47"
readonly CACHY_BASE="https://mirror.cachyos.org/repo/x86_64/cachyos"
readonly REPO_BEGIN="# BEGIN cachyos gaming repo"
readonly REPO_END="# END cachyos gaming repo"
readonly EAC_LABEL="CachyOS EAC"
readonly HEROIC_BIN="heroic-games-launcher-bin"
readonly HEROIC_STOCK="heroic-games-launcher"
readonly PROTON_PKG="proton-cachyos-slr"
readonly PROTON_DOWNLOAD_MB=370
readonly PROTON_INSTALLED_MB=1700

CMD="install"
CMD_SET=0
PACMAN_CONF=""
YES=0
DRY_RUN=0
CREATED_CONF=0
TMP_CONF=""
CONF=""

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf '\n[WARN] %s\n' "$*" >&2; }
die()  { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }

have_cmd() { command -v "$1" >/dev/null 2>&1; }

run() {
  if (( DRY_RUN )); then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
}

pkg_version() {
  local version
  version="$(pacman -Q "$1" 2>/dev/null | awk '{print $2}')" || true
  printf '%s' "$version"
}

repo_version() {
  local version
  version="$(LC_ALL=C pacman -Si --config "$CONF" "$1" 2>/dev/null \
    | sed -n 's/^Version *: *//p')" || true
  printf '%s' "$version"
}

is_pkg_installed() {
  local name
  name="$(pacman -Qq "$1" 2>/dev/null || true)"
  [[ "$name" == "$1" ]]
}

heroic_cmd() {
  local c
  for c in heroic heroic-games-launcher; do
    if have_cmd "$c"; then
      command -v "$c"
      return 0
    fi
  done
  return 1
}

# Any installed Heroic package, including the 3.0 beta (-git) and the stock
# package. Installing heroic-games-launcher-bin next to one of them would
# conflict over /usr/bin/heroic, so the caller leaves an existing Heroic alone.
heroic_installed_pkg() {
  local p
  for p in "$HEROIC_BIN" "$HEROIC_STOCK" heroic-games-launcher-git; do
    if is_pkg_installed "$p"; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  if pacman -Qoq /usr/bin/heroic >/dev/null 2>&1; then
    pacman -Qoq /usr/bin/heroic
    return 0
  fi
  return 1
}

needs_install() {
  local local_v repo_v cmp
  if ! is_pkg_installed "$1"; then
    return 0
  fi
  local_v="$(pkg_version "$1")"
  repo_v="$(repo_version "$1")"
  if [[ -z "$repo_v" ]]; then
    if (( DRY_RUN )); then
      printf '[dry-run] would compare %s (local: %s) with its version in [cachyos]; without a repo version no installation is planned\n' \
        "$1" "$local_v"
    else
      printf '%s: repo version unknown (local: %s); leaving it alone\n' "$1" "$local_v"
    fi
    return 1
  fi
  cmp="$(vercmp "$local_v" "$repo_v")"
  if (( cmp < 0 )); then
    return 0
  fi
  printf '%s already installed at %s (repo: %s); leaving it alone\n' "$1" "$local_v" "$repo_v"
  return 1
}

usage() {
  cat <<EOF
$SCRIPT_NAME — Heroic + Proton CachyOS SLR + GameMode for Fortnite

Commands:
  install   (default) Installs gamemode, proton-cachyos-slr, and Heroic (bin)
            only when no Heroic package is already installed
            from a temporary [cachyos] repo. Requires root.
  status    Shows versions, gamemoderun, Proton path, EAC kernel and the
            "CachyOS EAC" UEFI entry. Does not require root; never fails
            because of missing pieces.
  help      This help.

Options:
  --pacman-conf FILE  Use FILE as-is for the CachyOS repo pacman runs
                      (it already includes [cachyos] and the imported key).
                      Without this option the script creates a temporary one.
  --yes               Do not ask for confirmation (installation and removal of
                      heroic-games-launcher).
  --dry-run           Print the commands without changing anything; does not
                      require root.

Examples:
  sudo $SCRIPT_NAME install
  sudo $SCRIPT_NAME --pacman-conf /root/pacman-cachyos.conf install --yes
  $SCRIPT_NAME status
  $SCRIPT_NAME --dry-run install
EOF
}

confirm() {
  local prompt="$1" answer
  if (( YES )); then return 0; fi
  if (( DRY_RUN )); then
    printf '[dry-run] assuming confirmation: %s\n' "$prompt"
    return 0
  fi
  [[ -t 0 ]] || die "Interactive confirmation required; re-run with --yes."
  read -r -p "$prompt [y/N] " answer
  [[ "$answer" =~ ^[yY]([eE][sS])?$ ]] || die "Cancelled."
}

require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Run with sudo: sudo $SCRIPT_NAME install"
}

cleanup() {
  local rc=$?
  trap - EXIT
  if (( CREATED_CONF )); then
    rm -f -- "$TMP_CONF" \
      /var/lib/pacman/sync/cachyos.db \
      /var/lib/pacman/sync/cachyos.db.sig
  fi
  exit "$rc"
}

prepare_config() {
  if [[ -n "$PACMAN_CONF" ]]; then
    [[ -r "$PACMAN_CONF" ]] || die "Cannot read $PACMAN_CONF"
    grep -q '^[[:space:]]*\[cachyos\]' "$PACMAN_CONF" \
      || die "$PACMAN_CONF does not contain a [cachyos] block; pass a pacman.conf with the CachyOS repo."
    CONF="$PACMAN_CONF"
    log "Using $CONF as-is (repo [cachyos] and key already prepared)"
    return 0
  fi

  if (( DRY_RUN )); then
    CONF="/tmp/pacman-cachyos-gaming.conf"
    printf '[dry-run] create %s from /etc/pacman.conf + [cachyos] block\n' "$CONF"
    return 0
  fi

  TMP_CONF="$(mktemp /tmp/pacman-cachyos-gaming.XXXXXX.conf)"
  CREATED_CONF=1
  trap cleanup EXIT

  cp -- /etc/pacman.conf "$TMP_CONF"
  {
    printf '\n%s\n' "$REPO_BEGIN"
    printf '[cachyos]\n'
    printf 'SigLevel = PackageRequired\n'
    printf 'Server = %s\n' "$CACHY_BASE"
    printf '%s\n' "$REPO_END"
  } >> "$TMP_CONF"
  CONF="$TMP_CONF"
  log "Created $CONF with the [cachyos] repo"
}

import_key() {
  if [[ -n "$PACMAN_CONF" ]]; then
    log "Assuming $KEY_FPR is already imported (--pacman-conf)"
    return 0
  fi

  if (( DRY_RUN )); then
    run pacman-key --init
    run pacman-key --recv-keys "$KEY_FPR" --keyserver hkps://keyserver.ubuntu.com
    run pacman-key --lsign-key "$KEY_FPR"
    return 0
  fi

  log "Importing and locally signing the CachyOS key"
  pacman-key --init
  if ! pacman-key --list-keys "$KEY_FPR" >/dev/null 2>&1; then
    local ks ok=0
    for ks in \
      hkps://keyserver.ubuntu.com \
      hkp://keyserver.ubuntu.com \
      hkps://keys.openpgp.org; do
      if pacman-key --recv-keys "$KEY_FPR" --keyserver "$ks" >/dev/null 2>&1 \
         && pacman-key --list-keys "$KEY_FPR" >/dev/null 2>&1; then
        ok=1
        break
      fi
    done
    (( ok == 1 )) || die "Could not import key $KEY_FPR from any keyserver."
  fi
  pacman-key --lsign-key "$KEY_FPR"
}

sync_repo() {
  log "Syncing indexes with the [cachyos] repo (without upgrading packages)"
  run pacman -Sy --config "$CONF"
}

install_gamemode() {
  log "GameMode from the official Arch repos"
  run pacman -S --needed --noconfirm gamemode lib32-gamemode
}

handle_heroic_conflict() {
  if is_pkg_installed "$HEROIC_STOCK"; then
    warn "$HEROIC_STOCK is installed and conflicts with $HEROIC_BIN."
    confirm "$HEROIC_STOCK will be removed with 'pacman -Rns --noconfirm'."
    run pacman -Rns --noconfirm "$HEROIC_STOCK"
  else
    log "$HEROIC_STOCK is not installed; no conflict."
  fi
}

install_cachyos_packages() {
  local targets=() proton_install=0 joined heroic_pkg

  if heroic_pkg="$(heroic_installed_pkg)"; then
    log "Heroic is already installed as $heroic_pkg ($(pkg_version "$heroic_pkg")); leaving it alone"
  elif needs_install "$HEROIC_BIN"; then
    targets+=("$HEROIC_BIN")
  fi
  if needs_install "$PROTON_PKG"; then
    targets+=("$PROTON_PKG")
    proton_install=1
  fi

  if (( proton_install )); then
    warn "$PROTON_PKG downloads ~${PROTON_DOWNLOAD_MB} MB and takes ~${PROTON_INSTALLED_MB} MB once installed."
  fi

  if (( ${#targets[@]} == 0 )); then
    log "No [cachyos] packages to install; not running pacman."
    return 0
  fi

  printf -v joined '%s ' "${targets[@]}"
  log "Installing ${joined% } from [cachyos]"
  run pacman -S --needed --noconfirm --config "$CONF" "${targets[@]}"
}

proton_dir() {
  local listing path
  listing="$(pacman -Ql "$PROTON_PKG" 2>/dev/null || true)"
  [[ -n "$listing" ]] || return 1
  path="$(printf '%s\n' "$listing" \
    | awk '{print $2}' \
    | grep -F '/compatibilitytools.d/' \
    | grep -vE '/compatibilitytools\.d/$' \
    | head -n1 || true)"
  [[ -n "$path" ]] || return 1
  printf '%s\n' "$path" \
    | sed -E 's#^(.*/compatibilitytools\.d/[^/]+).*#\1#'
}

report_stack() {
  local dir

  log "Checking the installed stack"
  if (( DRY_RUN )); then
    printf '[dry-run] Proton path: pacman -Ql %s | grep compatibilitytools.d\n' "$PROTON_PKG"
    printf '[dry-run] would check gamemoderun, heroic and heroic-games-launcher\n'
    return 0
  fi

  if dir="$(proton_dir)"; then
    printf 'Proton (compatibilitytools.d): %s\n' "$dir"
  else
    warn "Could not find the compatibilitytools.d directory for $PROTON_PKG."
  fi

  if have_cmd gamemoderun; then
    printf 'gamemoderun: %s\n' "$(command -v gamemoderun)"
  else
    warn "gamemoderun is not in PATH; check the gamemode package."
  fi

  if dir="$(heroic_cmd)"; then
    printf 'heroic: %s\n' "$dir"
  else
    warn "heroic is not in PATH; check $HEROIC_BIN."
  fi
}

print_checklist() {
  cat <<'EOF'

==> Heroic Games Launcher setup checklist
  1. Open Heroic and click "Log in" to sign in with your Epic Games account.
  2. Settings → General → enable
     "Allow installation of games with broken or denied anticheat"
     ("Install titles even when their anticheat is known not to work on this
     system").
  3. Library → Fortnite → Install (keep ~50 GB free). On install,
     Heroic shows "Fortnite on Linux (beta)": Epic enabled Easy Anti-Cheat
     for Linux and Fortnite runs under Proton if the system meets Secure Boot
     (distro keys), TPM 2.0 and IOMMU. Click "Continue installation".
  4. Game settings (gear icon on Fortnite) → WINE tab:
       - Wine Version = "Proton - proton-cachyos-slr"
       - enable "Use GameMode"
  5. ALWAYS launch from the "CachyOS EAC" UEFI boot entry
     (linux-cachyos-eac kernel), not from the normal boot.
  6. On first launch accept the dialog that installs the
     Easy Anti-Cheat service.
  7. If something fails, check:
       ~/.cache/com.epicgames.easyanticheat/anticheatlauncher.log
       journalctl -b | grep -iE 'easy|eac|anticheat'
EOF
}

do_status() {
  local p version rel boot

  log "Installed versions"
  if p="$(heroic_installed_pkg)"; then
    printf '  %-28s %s\n' "$p" "$(pkg_version "$p")"
  else
    printf '  %-28s %s\n' "Heroic" "not installed"
  fi
  for p in "$PROTON_PKG" gamemode lib32-gamemode; do
    version="$(pkg_version "$p")"
    if [[ -n "$version" ]]; then
      printf '  %-28s %s\n' "$p" "$version"
    else
      printf '  %-28s %s\n' "$p" "not installed"
    fi
  done

  log "Binaries and Proton path"
  if have_cmd gamemoderun; then
    printf '  gamemoderun: %s\n' "$(command -v gamemoderun)"
  else
    printf '  gamemoderun: not found in PATH\n'
  fi
  if version="$(heroic_cmd)"; then
    printf '  heroic: %s\n' "$version"
  else
    printf '  heroic: not found in PATH\n'
  fi
  version="$(proton_dir)" || version=""
  if [[ -n "$version" ]]; then
    printf '  Proton: %s\n' "$version"
  else
    printf '  Proton: not detected (package %s missing)\n' "$PROTON_PKG"
  fi

  log "EAC boot"
  rel="$(uname -r)"
  if [[ "$rel" == *cachyos-eac* ]]; then
    printf '  Current kernel: %s (EAC)\n' "$rel"
  else
    printf '  Current kernel: %s (NOT EAC)\n' "$rel"
  fi
  if have_cmd efibootmgr; then
    boot="$(efibootmgr 2>/dev/null || true)"
    if grep -qF "$EAC_LABEL" <<< "$boot"; then
      printf '  UEFI entry: "%s" present\n' "$EAC_LABEL"
    else
      printf '  UEFI entry: "%s" absent\n' "$EAC_LABEL"
    fi
  else
    printf '  UEFI entry: no efibootmgr; could not check\n'
  fi

  return 0
}

do_install() {
  local pending

  (( DRY_RUN )) || require_root

  pending="$(pacman -Qu 2>/dev/null | wc -l || true)"
  if (( ${pending:-0} > 0 )); then
    warn "There are $pending pending updates; run 'sudo pacman -Syu' before installing the stack if you want to avoid a partial upgrade."
  fi

  prepare_config
  import_key
  sync_repo
  confirm "gamemode and lib32-gamemode will be installed, and from [cachyos] $HEROIC_BIN and/or $PROTON_PKG if missing or outdated (installed packages are never downgraded). Continue?"
  install_gamemode
  handle_heroic_conflict
  install_cachyos_packages
  report_stack
  print_checklist
}

while (( $# > 0 )); do
  case "$1" in
    install|status|help)
      if (( CMD_SET )); then
        die "Specify a single command (you already gave '$CMD', '$1' is extra)."
      fi
      CMD="$1"
      CMD_SET=1
      shift
      ;;
    --pacman-conf)
      (( $# >= 2 )) || die "Missing value for --pacman-conf."
      PACMAN_CONF="$2"
      shift 2
      ;;
    --pacman-conf=*)
      PACMAN_CONF="${1#*=}"
      shift
      ;;
    --yes)
      YES=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      CMD="help"
      shift
      ;;
    *)
      die "Unknown option: $1 (use --help)."
      ;;
  esac
done

case "$CMD" in
  install) do_install ;;
  status)  do_status ;;
  help)    usage ;;
  *)       die "Unknown command: $CMD (use --help)." ;;
esac
