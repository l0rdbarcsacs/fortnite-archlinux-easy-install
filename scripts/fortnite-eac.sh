#!/usr/bin/env bash
# fortnite-eac.sh
#
# Installs and operates a second kernel (CachyOS EAC) with its own UEFI entry so
# Fortnite (EAC) can run without giving up the normal Arch kernel. The EAC
# kernel boots with IOMMU in strict passthrough mode and Secure Boot active.
#
# The script CANNOT touch the BIOS. `install` prepares everything, `enroll`
# enrolls the keys (requires Setup Mode or sbctl keys) and `boot` reboots into
# the EAC entry. `revert` undoes what the script did; firmware keys are
# restored from the BIOS.
#
# Quick usage:
#   ./scripts/fortnite-eac.sh status
#   ./scripts/fortnite-eac.sh --dry-run install     # plan, no root and no changes
#   sudo ./scripts/fortnite-eac.sh install
#   sudo ./scripts/fortnite-eac.sh bios             # BIOS: Setup Mode
#   sudo ./scripts/fortnite-eac.sh enroll
#   sudo ./scripts/fortnite-eac.sh boot
#   sudo ./scripts/fortnite-eac.sh verify
#   sudo ./scripts/fortnite-eac.sh update
#   sudo ./scripts/fortnite-eac.sh revert

set -Eeuo pipefail
IFS=$'\n\t'

readonly SCRIPT_NAME="${0##*/}"
readonly SCRIPT_PATH="$0"
readonly STATE_DIR="/var/lib/fortnite-eac"
readonly BACKUP_DIR="/root/fortnite-eac-backup"
readonly OFFICIAL_CONF="$STATE_DIR/pacman-official.conf"
readonly PACMAN_TMP_CONF="$STATE_DIR/pacman-eac.conf"
readonly PKG_CACHE="$STATE_DIR/pkgcache"
readonly REPO_BEGIN="# BEGIN fortnite-eac"
readonly REPO_END="# END fortnite-eac"
readonly KEY_FPR="882DCFE48E2051D48E2562ABF3B607488DB35A47"
readonly CACHY_BASE="https://mirror.cachyos.org/repo/x86_64/cachyos"
readonly EAC_LABEL="CachyOS EAC"
readonly EAC_CA="/usr/share/cachyos-eac/cachyos-eac-ca.crt"
readonly -a EAC_PKGS=(
  linux-cachyos-eac
  linux-cachyos-eac-nvidia-open
  systemd-boot-cachyos-signed
  cachyos-eac-signing-key
  cachyos-eac-grub-hook
)

YES=0
DRY_RUN=0
REPO_ADDED_BY_US=0
DB_TOUCHED=0
CACHY_DB_PREEXISTED=0
STATE_CREATED=0
ESP=""
MACHINE_ID=""

# ---------------------------------------------------------------------------
# Basic utilities
# ---------------------------------------------------------------------------

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf '\n[WARN] %s\n' "$*" >&2; }
die()  { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }
section() { printf '\n== %s ==\n' "$*"; }

# Runs a command honoring --dry-run and printing the plan with "+ cmd".
run() {
  printf '+ %s\n' "$(printf '%q ' "$@")"
  if (( DRY_RUN )); then
    return 0
  fi
  "$@"
}

# Same as run(), but silences the command output (resolution gates).
run_silent() {
  printf '+ %s\n' "$(printf '%q ' "$@")"
  if (( DRY_RUN )); then
    return 0
  fi
  if ! "$@" >/dev/null 2>&1; then
    printf '[ERROR] Command failed: %s\n' "$*" >&2
    return 1
  fi
}

# Runs a command redirecting its stdout to a file.
run_to() {
  local dest="$1"
  shift
  printf '+ %s > %q\n' "$(printf '%q ' "$@")" "$dest"
  if (( DRY_RUN )); then
    return 0
  fi
  "$@" > "$dest"
}

cleanup() {
  local rc=$?
  trap - EXIT
  set +e
  if (( ! DRY_RUN )); then
    if (( REPO_ADDED_BY_US )); then
      remove_repo_block
    fi
    if (( DB_TOUCHED )) && (( ! CACHY_DB_PREEXISTED )); then
      rm -f /var/lib/pacman/sync/cachyos.db /var/lib/pacman/sync/cachyos.db.sig
    fi
    if (( STATE_CREATED )) && [[ -n $STATE_DIR && -d $STATE_DIR ]]; then
      rm -rf -- "$STATE_DIR"
    fi
  fi
  exit "$rc"
}

usage() {
  cat <<EOF
$SCRIPT_NAME — second CachyOS EAC kernel (Fortnite) for Arch, reversible

Commands:
  status    Report without root: kernel, Secure Boot/Setup Mode, EAC packages,
            UEFI entry, files, signatures, space and repository leftovers.
  install   Preflight, backup, EAC packages and tools, GRUB with TPM.
            Does NOT enroll keys or enable Secure Boot. Replaces nvidia-open-dkms
            with precompiled nvidia-open. Uses a temporary CachyOS repo.
  enroll    Enrolls keys (Setup Mode or sbctl keys), signs GRUB and the
            normal kernel, and verifies the CachyOS signatures. Secure Boot is
            enabled in the BIOS.
  boot      Verifies Secure Boot is active and runs 'eac-setup boot'.
  verify    Runs eac-status and propagates its exit code.
  update    Updates the 5 EAC packages and re-extracts eac-setup/eac-status.
            Does not re-enroll keys.
  revert    Removes the UEFI entry, files and EAC packages. Does not touch
            sbctl keys or the firmware.
  bios      Reboots directly into the firmware settings.
  help      This help.

Global options:
  --yes       Do not ask for confirmations.
  --dry-run   Prints the commands without executing them; does not require root.
  -h, --help  This help.

The ESP must be /boot and GRUB must be the bootloader. Secure Boot cannot be
active during install. The BIOS steps are manual (ASUS:
Boot -> Secure Boot -> Secure Boot Mode = Custom, Key Management).
EOF
}

require_root() {
  local cmd="$1"
  if (( DRY_RUN )); then
    return 0
  fi
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    die "Run as root: sudo $SCRIPT_PATH $cmd"
  fi
}

confirm() {
  local prompt="$1" word="$2" answer
  if (( DRY_RUN )); then
    printf '[dry-run] assuming confirmation: %s\n' "$prompt"
    return 0
  fi
  if (( YES )); then
    return 0
  fi
  printf '%s\n' "$prompt"
  if ! read -r -p "Type '$word' to continue: " answer; then
    die "Cancelled (no interactive input)."
  fi
  if [[ $answer != "$word" ]]; then
    die "Cancelled."
  fi
}

init_machine_id() {
  MACHINE_ID=""
  if [[ -r /etc/machine-id ]]; then
    MACHINE_ID="$(tr -d '\n' < /etc/machine-id)"
  fi
}

# ---------------------------------------------------------------------------
# Boot / firmware detection
# ---------------------------------------------------------------------------

detect_esp() {
  local detected
  detected="$(bootctl --print-esp-path 2>/dev/null || true)"
  if [[ -z $detected ]]; then
    die "Could not detect the ESP with bootctl --print-esp-path."
  fi
  ESP="$detected"
  if [[ $ESP != "/boot" ]]; then
    die "The ESP is at $ESP; this script requires the ESP mounted at /boot."
  fi
  if ! mountpoint -q "$ESP"; then
    die "$ESP is not a mount point."
  fi
}

detect_esp_lenient() {
  ESP="$(bootctl --print-esp-path 2>/dev/null || true)"
  if [[ -z $ESP ]]; then
    ESP="$(findmnt -no TARGET /boot 2>/dev/null || true)"
  fi
  if [[ -z $ESP ]]; then
    ESP="/boot"
  fi
}

# Reads a boolean efivar (SecureBoot/SetupMode) and answers enabled|disabled|unknown.
efi_var_state() {
  local name="$1" f val
  for f in /sys/firmware/efi/efivars/"$name"-*; do
    if [[ -e $f ]]; then
      val="$(od -An -t u1 -j 4 -N 1 "$f" 2>/dev/null | tr -d ' \n' || true)"
      if [[ $val == "1" ]]; then
        printf 'enabled\n'
        return 0
      fi
      if [[ $val == "0" ]]; then
        printf 'disabled\n'
        return 0
      fi
    fi
  done
  printf 'unknown\n'
}

secure_boot_state() {
  local out line
  if command -v sbctl >/dev/null 2>&1; then
    out="$(sbctl status 2>/dev/null || true)"
    line="$(printf '%s\n' "$out" | grep -F 'Secure Boot:' | head -n1 || true)"
    if [[ $line == *"Enabled"* ]]; then
      printf 'enabled\n'
      return 0
    fi
    if [[ $line == *"Disabled"* ]]; then
      printf 'disabled\n'
      return 0
    fi
  fi
  efi_var_state SecureBoot
}

setup_mode_state() {
  local out line
  if command -v sbctl >/dev/null 2>&1; then
    out="$(sbctl status 2>/dev/null || true)"
    line="$(printf '%s\n' "$out" | grep -F 'Setup Mode:' | head -n1 || true)"
    if [[ $line == *"Enabled"* ]]; then
      printf 'enabled\n'
      return 0
    fi
    if [[ $line == *"Disabled"* ]]; then
      printf 'disabled\n'
      return 0
    fi
  fi
  efi_var_state SetupMode
}

uefi_entry_number() {
  local out
  out="$(efibootmgr 2>/dev/null || true)"
  printf '%s\n' "$out" | awk -v label="$EAC_LABEL" '
    /^Boot[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]/ && index($0, label) {
      print substr($0, 5, 4)
      exit
    }'
}

# ---------------------------------------------------------------------------
# pacman configuration (official repos vs temporary CachyOS repo)
# ---------------------------------------------------------------------------

# Copies pacman.conf removing any [cachyos*] section and our markers.
strip_cachyos_section() {
  local src="$1" dest="$2" line skip=0
  : > "$dest"
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line == "$REPO_BEGIN" || $line == "$REPO_END" ]]; then
      continue
    fi
    if [[ $line == "["* ]]; then
      if [[ $line == "[cachyos"* ]]; then
        skip=1
        continue
      fi
      skip=0
    elif (( skip )); then
      continue
    fi
    printf '%s\n' "$line" >> "$dest"
  done < "$src"
}

prepare_official_config() {
  if (( DRY_RUN )); then
    printf '+ %s\n' "create $OFFICIAL_CONF without the [cachyos*] sections"
    return 0
  fi
  install -d -m 700 "$STATE_DIR"
  STATE_CREATED=1
  strip_cachyos_section /etc/pacman.conf "$OFFICIAL_CONF"
}

prepare_temp_config() {
  if (( DRY_RUN )); then
    printf '+ %s\n' "create $PACMAN_TMP_CONF (pacman.conf + temporary [cachyos])"
    return 0
  fi
  install -d -m 700 "$STATE_DIR" "$PKG_CACHE"
  STATE_CREATED=1
  strip_cachyos_section /etc/pacman.conf "$PACMAN_TMP_CONF"
  {
    printf '\n%s\n' "$REPO_BEGIN"
    printf '[cachyos]\n'
    printf 'SigLevel = PackageRequired\n'
    printf 'Server = %s\n' "$CACHY_BASE"
    printf '%s\n' "$REPO_END"
  } >> "$PACMAN_TMP_CONF"
  DB_TOUCHED=1
}

add_repo_block() {
  if grep -qF "$REPO_BEGIN" /etc/pacman.conf 2>/dev/null; then
    log "The fortnite-eac [cachyos] block already exists; not duplicating it."
    REPO_ADDED_BY_US=1
    return 0
  fi
  if grep -q '^\[cachyos\]' /etc/pacman.conf 2>/dev/null; then
    log "A [cachyos] repository is already configured; using it and not adding another."
    return 0
  fi
  printf '+ %s\n' "add [cachyos] block to /etc/pacman.conf"
  if (( DRY_RUN )); then
    return 0
  fi
  {
    printf '\n%s\n' "$REPO_BEGIN"
    printf '[cachyos]\n'
    printf 'SigLevel = PackageRequired\n'
    printf 'Server = %s\n' "$CACHY_BASE"
    printf '%s\n' "$REPO_END"
  } >> /etc/pacman.conf
  REPO_ADDED_BY_US=1
}

remove_repo_block() {
  if ! grep -qF "$REPO_BEGIN" /etc/pacman.conf 2>/dev/null; then
    return 0
  fi
  if ! grep -qF "$REPO_END" /etc/pacman.conf 2>/dev/null; then
    warn "The fortnite-eac block in /etc/pacman.conf is incomplete (missing '$REPO_END'); not touching it."
    return 0
  fi
  printf '+ %s\n' "remove [cachyos] block from /etc/pacman.conf"
  if (( DRY_RUN )); then
    return 0
  fi
  local tmp line skip=0
  tmp="$(mktemp)"
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line == "$REPO_BEGIN" ]]; then
      skip=1
      continue
    fi
    if (( skip )); then
      if [[ $line == "$REPO_END" ]]; then
        skip=0
      fi
      continue
    fi
    printf '%s\n' "$line"
  done < /etc/pacman.conf > "$tmp"
  cat "$tmp" > /etc/pacman.conf
  rm -f "$tmp"
  REPO_ADDED_BY_US=0
}

remove_cachy_db() {
  if (( CACHY_DB_PREEXISTED )); then
    log "cachyos.db already existed before this run; not deleting it."
    return 0
  fi
  if [[ -f /var/lib/pacman/sync/cachyos.db || -f /var/lib/pacman/sync/cachyos.db.sig ]]; then
    printf '+ %s\n' "rm -f /var/lib/pacman/sync/cachyos.db{,.sig}"
    if (( ! DRY_RUN )); then
      rm -f /var/lib/pacman/sync/cachyos.db /var/lib/pacman/sync/cachyos.db.sig
    fi
  fi
}

# ---------------------------------------------------------------------------
# Backup
# ---------------------------------------------------------------------------

backup_once() {
  local src="$1" dest="$2"
  if [[ ! -f $src ]]; then
    warn "$src does not exist; not backing it up."
    return 0
  fi
  if [[ -e $dest ]]; then
    log "Backup $dest already exists; not overwriting it."
    return 0
  fi
  run cp -a "$src" "$dest"
}

backup_system() {
  log "Saving backup to $BACKUP_DIR"
  if (( DRY_RUN )); then
    printf '+ %s\n' "install -d -m 700 $BACKUP_DIR"
    printf '+ %s\n' "cp -a /etc/pacman.conf, /etc/default/grub, /boot/grub/grub.cfg and /boot/EFI/BOOT/BOOTX64.EFI (if missing)"
    printf '+ %s\n' "efibootmgr -v > $BACKUP_DIR/efibootmgr.txt"
    return 0
  fi
  run install -d -m 700 "$BACKUP_DIR"
  backup_once /etc/pacman.conf "$BACKUP_DIR/pacman.conf"
  backup_once /etc/default/grub "$BACKUP_DIR/default-grub"
  backup_once /boot/grub/grub.cfg "$BACKUP_DIR/grub.cfg"
  run_to "$BACKUP_DIR/efibootmgr.txt" efibootmgr -v || warn "Could not save the efibootmgr output."
  backup_once /boot/EFI/BOOT/BOOTX64.EFI "$BACKUP_DIR/BOOTX64.EFI"
}

backup_efi_vars() {
  local var
  if (( DRY_RUN )); then
    printf '+ %s\n' "efi-readvar -v PK|KEK|db|dbx -o $BACKUP_DIR/old_*.esl (if efitools is present)"
    return 0
  fi
  if ! command -v efi-readvar >/dev/null 2>&1; then
    warn "efitools is not installed; cannot back up PK/KEK/db/dbx."
    return 0
  fi
  if [[ -f "$BACKUP_DIR/old_PK.esl" ]]; then
    log "The EFI variables are already backed up."
    return 0
  fi
  for var in PK KEK db dbx; do
    run efi-readvar -v "$var" -o "$BACKUP_DIR/old_${var}.esl" \
      || warn "Could not back up the EFI variable $var (it may not exist)."
  done
  chmod 600 "$BACKUP_DIR"/old_*.esl 2>/dev/null || true
}

backup_loader_conf() {
  local conf="$ESP/loader/loader.conf"
  local backup="$ESP/loader/loader.conf.fortnite-eac-backup"
  local marker="$ESP/loader/.loader.conf-fortnite-eac-created"
  if (( DRY_RUN )); then
    printf '+ %s\n' "back up $conf to $backup if it exists; otherwise mark that eac-setup will create it"
    return 0
  fi
  if [[ -f $marker || -f $backup ]]; then
    return 0
  fi
  if [[ ! -d $ESP/loader ]]; then
    install -d -m 755 "$ESP/loader"
  fi
  if [[ -f $conf ]]; then
    cp -a "$conf" "$backup"
  else
    : > "$marker"
  fi
}

restore_loader_conf() {
  local conf="$ESP/loader/loader.conf"
  local backup="$ESP/loader/loader.conf.fortnite-eac-backup"
  local marker="$ESP/loader/.loader.conf-fortnite-eac-created"
  if [[ -f $backup ]]; then
    run mv -f "$backup" "$conf"
    return 0
  fi
  if [[ -f $marker ]]; then
    run rm -f "$conf"
    run rm -f "$marker"
    return 0
  fi
  log "loader.conf was not created by this setup; not touching it."
}

# ---------------------------------------------------------------------------
# Version compatibility against the CachyOS repo
# ---------------------------------------------------------------------------

# Prints the exact version `pkg` requires for `dep` (or nothing).
# `conf` is the pacman.conf to query (default: the temporary one with CachyOS).
dep_version() {
  local pkg="$1" dep="$2" conf="${3:-$PACMAN_TMP_CONF}" line tok
  local -a tokens=()
  line="$(pacman -Si --config "$conf" "$pkg" 2>/dev/null \
    | sed -n 's/^Depends On *: *//p' || true)"
  if [[ -z $line ]]; then
    return 0
  fi
  IFS=' ' read -r -a tokens <<< "$line"
  for tok in "${tokens[@]}"; do
    if [[ $tok == "$dep"=* ]]; then
      printf '%s\n' "${tok#"$dep"=}"
      return 0
    fi
  done
}

check_compat() {
  local conf="${1:-$PACMAN_TMP_CONF}" req inst out
  req="$(dep_version linux-cachyos-eac-nvidia-open nvidia-utils "$conf")"
  inst=""
  if out="$(pacman -Q nvidia-utils 2>/dev/null)"; then
    inst="${out##* }"
  fi
  if [[ -z $req ]]; then
    warn "Could not read the nvidia-utils version required by linux-cachyos-eac-nvidia-open."
  elif [[ -z $inst ]]; then
    warn "nvidia-utils is not installed; it will be installed in the next step."
  elif [[ $inst != "$req" && $inst != "$req"-* ]]; then
    die "CachyOS has not rebuilt its modules yet: linux-cachyos-eac-nvidia-open requires nvidia-utils=$req and you have $inst. Wait for CachyOS to publish the rebuild or use the normal kernel."
  else
    log "nvidia-utils compatibility OK ($inst satisfies $req)."
  fi

  req="$(dep_version systemd-boot-cachyos-signed systemd "$conf")"
  inst=""
  if out="$(pacman -Q systemd 2>/dev/null)"; then
    inst="${out##* }"
  fi
  if [[ -z $req ]]; then
    warn "Could not read the systemd version required by systemd-boot-cachyos-signed."
  elif [[ -z $inst ]]; then
    warn "systemd is not installed (non-systemd system?)."
  elif [[ $inst != "$req" && $inst != "$req"-* ]]; then
    die "systemd-boot-cachyos-signed requires systemd=$req and you have $inst. Wait for the CachyOS rebuild or use the normal kernel."
  else
    log "systemd compatibility OK ($inst satisfies $req)."
  fi
}

# ---------------------------------------------------------------------------
# Keys and EAC packages
# ---------------------------------------------------------------------------

download_keyring_and_add() {
  local url="$CACHY_BASE/cachyos-keyring-20240331-1-any.pkg.tar.zst"
  local pkg="$STATE_DIR/cachyos-keyring.pkg.tar.zst"
  local keyring="$STATE_DIR/usr/share/pacman/keyrings/cachyos.gpg"
  local fpr_out
  run curl -fL --retry 3 --connect-timeout 15 -o "$pkg" "$url"
  run bsdtar -xf "$pkg" -C "$STATE_DIR"
  if [[ ! -f $keyring ]]; then
    die "The keyring package does not contain cachyos.gpg."
  fi
  fpr_out="$(gpg --show-keys --with-colons "$keyring" 2>/dev/null \
    | awk -F: '$1 == "fpr" { print $10 }' || true)"
  if ! grep -qx "$KEY_FPR" <<< "$fpr_out"; then
    die "The downloaded keyring does not contain the fingerprint $KEY_FPR."
  fi
  run pacman-key --add "$keyring"
}

import_key() {
  if (( DRY_RUN )); then
    printf '+ %s\n' "pacman-key --init; --recv-keys $KEY_FPR; --lsign-key $KEY_FPR (fallback to official keyring)"
    return 0
  fi
  if pacman-key --list-keys "$KEY_FPR" >/dev/null 2>&1; then
    run pacman-key --lsign-key "$KEY_FPR"
    return 0
  fi
  run pacman-key --init
  local ks ok=0
  for ks in hkps://keyserver.ubuntu.com hkp://keyserver.ubuntu.com hkps://keys.openpgp.org; do
    if pacman-key --recv-keys "$KEY_FPR" --keyserver "$ks" >/dev/null 2>&1; then
      if pacman-key --list-keys "$KEY_FPR" >/dev/null 2>&1; then
        ok=1
        break
      fi
    fi
  done
  if (( ok == 0 )); then
    log "Keyservers unavailable; using the official keyring from the CachyOS mirror."
    download_keyring_and_add
  fi
  run pacman-key --lsign-key "$KEY_FPR"
}

extract_member() {
  local pkg="$1" member="$2" dest="$3" mode="$4"
  printf '+ bsdtar -xOf %q %q > %q\n' "$pkg" "$member" "$dest"
  bsdtar -xOf "$pkg" "$member" > "$dest"
  chmod "$mode" "$dest"
}

extract_eac_tools() {
  local pkg
  log "Extracting eac-setup and eac-status from cachyos-settings (without installing the package)"
  if (( DRY_RUN )); then
    printf '+ %s\n' "pacman -Sw --nodeps --noconfirm --config $PACMAN_TMP_CONF --cachedir $PKG_CACHE cachyos-settings"
    printf '+ %s\n' "bsdtar -xOf <cachyos-settings> usr/bin/eac-setup > /usr/local/bin/eac-setup"
    printf '+ %s\n' "bsdtar -xOf <cachyos-settings> usr/bin/eac-status > /usr/local/bin/eac-status"
    printf '+ %s\n' "chmod 0755 /usr/local/bin/eac-setup /usr/local/bin/eac-status"
    return 0
  fi
  run pacman -Sw --nodeps --noconfirm --config "$PACMAN_TMP_CONF" --cachedir "$PKG_CACHE" cachyos-settings
  pkg="$(find "$PKG_CACHE" -maxdepth 1 -type f -name 'cachyos-settings-*.pkg.tar.zst' -print -quit)"
  if [[ -z $pkg ]]; then
    die "cachyos-settings was not downloaded to $PKG_CACHE."
  fi
  extract_member "$pkg" usr/bin/eac-setup /usr/local/bin/eac-setup 0755
  extract_member "$pkg" usr/bin/eac-status /usr/local/bin/eac-status 0755
}

link_eac_setup() {
  if pacman -Qo /usr/bin/eac-setup >/dev/null 2>&1; then
    warn "/usr/bin/eac-setup belongs to a package; not creating the symlink to /usr/local/bin/eac-setup."
    return 0
  fi
  run ln -sfn /usr/local/bin/eac-setup /usr/bin/eac-setup
}

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------

preflight() {
  log "Preflight: UEFI, ESP, GRUB, TPM2, IOMMU, space and Secure Boot"
  if [[ ! -d /sys/firmware/efi ]]; then
    die "The system did not boot in UEFI mode (/sys/firmware/efi does not exist)."
  fi
  detect_esp
  if [[ -z $MACHINE_ID ]]; then
    die "Could not read /etc/machine-id."
  fi
  if [[ ! -f /boot/grub/grub.cfg ]]; then
    die "GRUB not detected (/boot/grub/grub.cfg). This script assumes GRUB."
  fi
  if ! command -v grub-install >/dev/null 2>&1; then
    die "grub-install is missing (grub package). Install it before continuing."
  fi

  local tpm
  tpm="$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null || true)"
  if [[ $tpm != "2" ]]; then
    die "No TPM 2.0 available (/sys/class/tpm/tpm0/tpm_version_major=${tpm:-absent}). Enable it in the BIOS."
  fi

  if ! compgen -G '/sys/firmware/acpi/tables/IVRS*' >/dev/null && ! compgen -G '/sys/firmware/acpi/tables/DMAR*' >/dev/null; then
    die "No ACPI IVRS or DMAR table; cannot confirm hardware IOMMU."
  fi

  local avail
  avail="$(df -B1 --output=avail "$ESP" 2>/dev/null | tail -n1 | tr -d ' ' || true)"
  if [[ ! $avail =~ ^[0-9]+$ ]]; then
    die "Could not read the free space on $ESP."
  fi
  if (( avail < 419430400 )); then
    die "$((avail / 1048576)) MiB free on $ESP; at least 400 MiB are required for the EAC kernel and its initramfs."
  fi
  log "Free space on $ESP: $((avail / 1048576)) MiB"

  local sb
  sb="$(secure_boot_state)"
  if [[ $sb == "enabled" ]]; then
    die "Secure Boot is already active. Disable it in the BIOS before running install."
  fi
  if [[ $sb == "unknown" ]]; then
    warn "Could not determine the Secure Boot state; continuing, but verify it in the BIOS."
  fi

  if [[ -d /boot/EFI/Microsoft ]]; then
    warn "/boot/EFI/Microsoft exists (Windows/BitLocker?). Save the BitLocker recovery key before touching Secure Boot."
  fi
}

# ---------------------------------------------------------------------------
# Signature verification
# ---------------------------------------------------------------------------

verify_single_cachyos_signature() {
  local f="$1" n
  if [[ ! -f $f ]]; then
    die "$f is missing."
  fi
  if [[ ! -f $EAC_CA ]]; then
    die "$EAC_CA is missing (cachyos-eac-signing-key package)."
  fi
  if ! command -v sbverify >/dev/null 2>&1; then
    die "sbverify is missing (sbsigntools package)."
  fi
  n="$(sbverify --list "$f" 2>/dev/null | grep -c '^signature' || true)"
  if [[ $n -ne 1 ]]; then
    die "$f has $n signatures; exactly 1 is expected (CachyOS)."
  fi
  if ! sbverify --cert "$EAC_CA" "$f" >/dev/null 2>&1; then
    die "$f is not signed by the CachyOS EAC CA."
  fi
  printf '  OK   %s (1 CachyOS EAC signature)\n' "$f"
}

verify_kernel_signature() {
  if (( DRY_RUN )); then
    printf '+ %s\n' "sbverify --cert $EAC_CA /boot/vmlinuz-linux-cachyos-eac"
    return 0
  fi
  verify_single_cachyos_signature /boot/vmlinuz-linux-cachyos-eac
}

verify_sbctl_signed() {
  local f="$1" out
  if [[ ! -f $f ]]; then
    die "$f is missing."
  fi
  if ! command -v sbctl >/dev/null 2>&1; then
    die "sbctl is missing."
  fi
  out="$(sbctl verify "$f" 2>&1 || true)"
  if grep -q '✗' <<< "$out"; then
    die "$f is not signed (sbctl)."
  fi
  if ! grep -q '✓' <<< "$out"; then
    die "sbctl did not confirm the signature of $f."
  fi
  printf '  OK   %s (sbctl)\n' "$f"
}

# ---------------------------------------------------------------------------
# GRUB preparation
# ---------------------------------------------------------------------------

prepare_grub() {
  local before after
  log "Reinstalling GRUB with the TPM module"
  before="$(efibootmgr 2>/dev/null | sed -n 's/^BootOrder: //p' || true)"
  run grub-install --target=x86_64-efi --efi-directory="$ESP" \
    --bootloader-id=GRUB --modules=tpm --disable-shim-lock
  if (( ! DRY_RUN )); then
    if [[ ! -f /boot/EFI/GRUB/grubx64.efi ]]; then
      die "grub-install did not generate /boot/EFI/GRUB/grubx64.efi."
    fi
  fi
  run install -Dm644 /boot/EFI/GRUB/grubx64.efi /boot/EFI/BOOT/BOOTX64.EFI
  if [[ -f /var/lib/sbctl/keys/db/db.key ]] && command -v sbctl >/dev/null 2>&1; then
    log "Re-signing GRUB and BOOTX64.EFI with the existing sbctl keys"
    run sbctl sign -s /boot/EFI/GRUB/grubx64.efi
    run sbctl sign -s /boot/EFI/BOOT/BOOTX64.EFI
    if (( ! DRY_RUN )); then
      verify_sbctl_signed /boot/EFI/GRUB/grubx64.efi
      verify_sbctl_signed /boot/EFI/BOOT/BOOTX64.EFI
    fi
  fi
  after="$(efibootmgr 2>/dev/null | sed -n 's/^BootOrder: //p' || true)"
  if [[ -n $before && -n $after && $before != "$after" ]]; then
    warn "BootOrder changed ($before -> $after). Check 'efibootmgr' before rebooting."
  fi
}

# ---------------------------------------------------------------------------
# Sanitizing the EAC entry (remove iommu=pt and gpu_unlock.targets=all)
# ---------------------------------------------------------------------------

sanitize_eac_entry() {
  local f="$ESP/loader/entries/cachyos-eac.conf"
  if (( DRY_RUN )); then
    printf '+ %s\n' "remove the iommu=pt and gpu_unlock.targets=all tokens from $f"
    return 0
  fi
  if [[ ! -f $f ]]; then
    die "eac-setup did not create $f."
  fi
  local tmp line out tok
  local -a toks=()
  tmp="$(mktemp)"
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line == "options" || $line == options[[:space:]]* ]]; then
      out="options"
      IFS=$' \t' read -r -a toks <<< "${line#options}"
      for tok in "${toks[@]}"; do
        if [[ $tok != "iommu=pt" && $tok != "gpu_unlock.targets=all" ]]; then
          out+=" $tok"
        fi
      done
      printf '%s\n' "$out" >> "$tmp"
    else
      printf '%s\n' "$line" >> "$tmp"
    fi
  done < "$f"
  cat "$tmp" > "$f"
  rm -f "$tmp"
}

verify_entry_options() {
  local f="$ESP/loader/entries/cachyos-eac.conf"
  if [[ ! -f $f ]]; then
    die "$f is missing."
  fi
  if ! grep -qF 'root=' "$f"; then
    die "The EAC entry does not contain root=."
  fi
  if ! grep -qF 'iommu.passthrough=0' "$f"; then
    die "The EAC entry does not contain iommu.passthrough=0."
  fi
  if grep -qF 'iommu=pt' "$f"; then
    die "The EAC entry still contains iommu=pt."
  fi
  if grep -qF 'gpu_unlock.targets=all' "$f"; then
    die "The EAC entry still contains gpu_unlock.targets=all."
  fi
  log "EAC options OK: root=, iommu.passthrough=0, without iommu=pt or gpu_unlock.targets=all."
}

verify_enroll_signatures() {
  local f
  local out
  local -a files=(
    "/boot/vmlinuz-linux-cachyos-eac"
    "$ESP/$MACHINE_ID/linux-cachyos-eac/vmlinuz"
    "$ESP/EFI/cachyos-eac/systemd-bootx64.efi"
  )
  for f in "${files[@]}"; do
    verify_single_cachyos_signature "$f"
  done
  out="$(sbctl list-enrolled-keys 2>/dev/null || true)"
  if ! grep -q 'CachyOS EAC CA' <<< "$out"; then
    die "The 'CachyOS EAC CA' certificate authority does not appear in sbctl list-enrolled-keys."
  fi
  log "CachyOS EAC CA present in the enrolled keys."
  for f in /boot/EFI/GRUB/grubx64.efi /boot/EFI/BOOT/BOOTX64.EFI; do
    verify_sbctl_signed "$f"
  done
  local -a kernels=()
  mapfile -t kernels < <(compgen -G '/boot/vmlinuz-*' || true)
  for f in "${kernels[@]}"; do
    if [[ $f == /boot/vmlinuz-linux-cachyos-eac ]]; then
      continue
    fi
    verify_sbctl_signed "$f"
  done
}

# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------

do_status() {
  detect_esp_lenient
  local kr sb sm out p avail
  kr="$(uname -r)"

  section "Kernel"
  printf 'uname -r: %s\n' "$kr"
  if [[ $kr == *-cachyos-eac ]]; then
    printf 'Kernel EAC: ACTIVE\n'
  else
    printf 'Kernel EAC: inactive (booted with the normal kernel)\n'
  fi

  section "Secure Boot / Setup Mode"
  if command -v sbctl >/dev/null 2>&1; then
    sbctl status 2>&1 || true
  else
    printf 'sbctl: not installed\n'
  fi
  sb="$(secure_boot_state)"
  sm="$(setup_mode_state)"
  printf 'SecureBoot (efivars): %s\n' "$sb"
  printf 'SetupMode  (efivars): %s\n' "$sm"

  section "EAC packages"
  local -A seen=()
  local name
  for p in "${EAC_PKGS[@]}" nvidia-utils nvidia-open nvidia-open-dkms systemd; do
    if out="$(pacman -Q "$p" 2>/dev/null)"; then
      name="${out%% *}"
      if [[ -n ${seen[$name]:-} ]]; then
        continue
      fi
      seen[$name]=1
      printf '  %s\n' "$out"
    else
      if [[ -n ${seen[$p]:-} ]]; then
        continue
      fi
      seen[$p]=1
      printf '  %s: not installed\n' "$p"
    fi
  done

  section "UEFI entry '$EAC_LABEL'"
  if command -v efibootmgr >/dev/null 2>&1; then
    out="$(efibootmgr 2>&1 || true)"
    if grep -qF "$EAC_LABEL" <<< "$out"; then
      printf '  present\n'
    else
      printf '  absent (or efibootmgr could not read it without root)\n'
    fi
    printf '%s\n' "$out" | sed -n '1,10p'
  else
    printf '  efibootmgr: not installed\n'
  fi

  section "EAC files"
  file_line "$ESP/EFI/cachyos-eac/systemd-bootx64.efi"
  file_line "$ESP/loader/entries/cachyos-eac.conf"
  if [[ -n $MACHINE_ID ]]; then
    file_line "$ESP/$MACHINE_ID/linux-cachyos-eac/vmlinuz"
    file_line "$ESP/$MACHINE_ID/linux-cachyos-eac/initramfs"
  else
    printf '  could not read /etc/machine-id\n'
  fi
  file_line "/boot/vmlinuz-linux-cachyos-eac"
  file_line "/boot/initramfs-linux-cachyos-eac.img"

  section "Signatures"
  signature_line "/boot/vmlinuz-linux-cachyos-eac"
  if [[ -n $MACHINE_ID ]]; then
    signature_line "$ESP/$MACHINE_ID/linux-cachyos-eac/vmlinuz"
  fi
  signature_line "$ESP/EFI/cachyos-eac/systemd-bootx64.efi"

  section "Space on $ESP"
  df -h "$ESP" 2>/dev/null || true
  avail="$(df -B1 --output=avail "$ESP" 2>/dev/null | tail -n1 | tr -d ' ' || true)"
  if [[ $avail =~ ^[0-9]+$ ]]; then
    printf 'Free: %s MiB\n' "$((avail / 1048576))"
  fi

  section "Tools"
  if command -v eac-setup >/dev/null 2>&1; then
    printf '  eac-setup: %s\n' "$(command -v eac-setup)"
  else
    printf '  eac-setup: not installed\n'
  fi
  if command -v eac-status >/dev/null 2>&1; then
    printf '  eac-status: %s\n' "$(command -v eac-status)"
  else
    printf '  eac-status: not installed\n'
  fi

  section "Repository leftovers"
  local cachy_sections line
  cachy_sections="$(grep -o '^\[cachyos[^]]*\]' /etc/pacman.conf 2>/dev/null || true)"
  if [[ -n $cachy_sections ]]; then
    printf '  CachyOS repos in /etc/pacman.conf: PRESENT\n'
    while IFS= read -r line; do
      printf '    %s\n' "$line"
    done <<< "$cachy_sections"
  else
    printf '  CachyOS repos in /etc/pacman.conf: absent\n'
  fi
  if [[ -f /var/lib/pacman/sync/cachyos.db ]]; then
    printf '  cachyos.db: PRESENT\n'
  else
    printf '  cachyos.db: absent\n'
  fi
  return 0
}

file_line() {
  local f="$1" size
  if [[ -f $f ]]; then
    size="$(stat -c '%s' "$f" 2>/dev/null || true)"
    printf '  OK     %s (%s bytes)\n' "$f" "${size:-?}"
  else
    printf '  MISSING  %s\n' "$f"
  fi
  return 0
}

signature_line() {
  local f="$1" n
  if [[ ! -f $f ]]; then
    printf '  MISSING  %s\n' "$f"
    return 0
  fi
  if ! command -v sbverify >/dev/null 2>&1; then
    printf '  ?      %s (sbverify missing)\n' "$f"
    return 0
  fi
  n="$(sbverify --list "$f" 2>/dev/null | grep -c '^signature' || true)"
  if [[ -f $EAC_CA ]] && sbverify --cert "$EAC_CA" "$f" >/dev/null 2>&1; then
    printf '  OK     %s (%s signature, CachyOS EAC CA)\n' "$f" "$n"
  else
    printf '  NOTICE %s (%s signature, not verified against CachyOS EAC CA)\n' "$f" "$n"
  fi
  return 0
}

do_install() {
  require_root install
  init_machine_id
  preflight
  backup_system

  confirm "I will update the system with official repos, replace nvidia-open-dkms with nvidia-open and reinstall GRUB with the TPM module. Secure Boot remains disabled." INSTALL

  log "Updating Arch with official repos only"
  remove_repo_block
  remove_cachy_db
  prepare_official_config
  run pacman -Syu --noconfirm --config "$OFFICIAL_CONF"

  local linux_ver expected_kr
  if (( DRY_RUN )); then
    printf '+ %s\n' "compare 'uname -r' with the installed linux version and warn if they differ"
  else
    linux_ver="$(pacman -Q linux 2>/dev/null | awk '{print $2}' || true)"
    if [[ -n $linux_ver ]]; then
      expected_kr="${linux_ver/.arch/-arch}"
      if [[ "$(uname -r)" != "$expected_kr" ]]; then
        warn "The installed kernel changed ($(uname -r) -> $expected_kr). Reboot before playing so nvidia-open and the new kernel are loaded."
      fi
    fi
  fi

  log "Preparing temporary CachyOS repo configuration"
  prepare_temp_config
  import_key
  run pacman -Sy --noconfirm --config "$PACMAN_TMP_CONF"

  log "Checking version compatibility"
  if (( DRY_RUN )); then
    printf '+ %s\n' "(compare installed nvidia-utils and systemd with what the EAC packages require)"
  else
    check_compat
  fi

  log "Verifying nvidia-open resolution against official repos"
  run_silent pacman -S --print --noconfirm --config "$OFFICIAL_CONF" nvidia-open nvidia-utils nvidia-settings lib32-nvidia-utils

  log "Replacing nvidia-open-dkms with precompiled nvidia-open"
  if (( DRY_RUN )); then
    printf '+ %s\n' "pacman -Rns --noconfirm nvidia-open-dkms  # only if installed"
  elif pacman -Q nvidia-open-dkms >/dev/null 2>&1; then
    run pacman -Rns --noconfirm nvidia-open-dkms
  else
    log "nvidia-open-dkms is not installed; nothing to replace."
  fi
  run pacman -S --needed --noconfirm --config "$OFFICIAL_CONF" nvidia-open nvidia-utils nvidia-settings lib32-nvidia-utils

  log "Installing signing and boot tools"
  run pacman -S --needed --noconfirm --config "$OFFICIAL_CONF" sbctl sbsigntools tpm2-tools efibootmgr mokutil efitools libarchive
  backup_efi_vars

  log "Installing EAC packages from the temporary CachyOS repo"
  run_silent pacman -S --print --noconfirm --config "$PACMAN_TMP_CONF" "${EAC_PKGS[@]}"
  run pacman -S --needed --noconfirm --config "$PACMAN_TMP_CONF" "${EAC_PKGS[@]}"

  extract_eac_tools
  link_eac_setup

  log "Verifying EAC kernel and initramfs"
  if (( ! DRY_RUN )); then
    if [[ ! -f /boot/vmlinuz-linux-cachyos-eac ]]; then
      die "/boot/vmlinuz-linux-cachyos-eac did not appear after installing the EAC packages."
    fi
    if [[ ! -f /boot/initramfs-linux-cachyos-eac.img ]]; then
      warn "The EAC initramfs is missing; generating it with mkinitcpio -P."
      run mkinitcpio -P
    fi
  fi

  prepare_grub
  verify_kernel_signature

  log "Base installation complete. Secure Boot is still DISABLED."
  cat <<EOF

Next step:
  1. sudo $SCRIPT_PATH bios
  2. In the ASUS BIOS: Boot -> Secure Boot -> Secure Boot Mode = Custom
  3. Key Management -> Delete all Secure Boot Variables
  4. Save and boot Arch
  5. sudo $SCRIPT_PATH enroll
EOF
}

do_enroll() {
  require_root enroll
  init_machine_id
  detect_esp
  if [[ -z $MACHINE_ID ]]; then
    die "Could not read /etc/machine-id."
  fi
  if ! command -v eac-setup >/dev/null 2>&1; then
    die "eac-setup is missing; run 'sudo $SCRIPT_PATH install' first."
  fi

  local sm keys=0
  sm="$(setup_mode_state)"
  if [[ -f /var/lib/sbctl/keys/KEK/KEK.key && -f /var/lib/sbctl/keys/db/db.key ]]; then
    keys=1
  fi
  if [[ $sm != "enabled" && $keys -eq 0 ]]; then
    warn "Setup Mode is not active and no sbctl keys exist."
    cat <<EOF
Before enrolling:
  1. sudo $SCRIPT_PATH bios
  2. ASUS: Boot -> Secure Boot -> Secure Boot Mode = Custom
  3. Key Management -> Delete all Secure Boot Variables
  4. Save and boot Arch
  5. repeat: sudo $SCRIPT_PATH enroll
EOF
    if (( DRY_RUN )); then
      warn "DRY-RUN: continuing to print the plan without enrolling."
    else
      exit 1
    fi
  fi

  confirm "I will enroll keys (sbctl/CachyOS), sign GRUB and the normal kernel. Secure Boot is NOT enabled here: it is enabled in the BIOS." ENROLL

  backup_loader_conf
  add_repo_block
  if (( REPO_ADDED_BY_US )); then
    DB_TOUCHED=1
  fi
  run pacman -Sy --noconfirm

  log "Checking version compatibility"
  if (( DRY_RUN )); then
    printf '+ %s\n' "(compare installed nvidia-utils and systemd with what the EAC packages require)"
  else
    check_compat /etc/pacman.conf
  fi

  log "Running eac-setup"
  if (( YES )); then
    run eac-setup -y
  else
    run eac-setup
  fi

  remove_repo_block
  if (( DB_TOUCHED )); then
    remove_cachy_db
  fi

  sanitize_eac_entry
  if (( DRY_RUN )); then
    printf '+ %s\n' "verify entry, CachyOS signatures, sbctl keys and GRUB (skipped in dry-run)"
  else
    verify_entry_options
    verify_enroll_signatures
    log "Enrollment and signatures verified."
  fi

  log "Enable Secure Boot in the BIOS:"
  cat <<EOF
ASUS: Boot -> Secure Boot
  OS Type          = Windows UEFI Mode
  Secure Boot Mode = Custom
  Secure Boot      = Enabled
Save and reboot. Then:
  sudo $SCRIPT_PATH boot
EOF
}

do_boot() {
  require_root boot
  if ! command -v eac-setup >/dev/null 2>&1; then
    die "eac-setup is missing; run 'sudo $SCRIPT_PATH install' first."
  fi
  local sb
  sb="$(secure_boot_state)"
  if [[ $sb != "enabled" ]]; then
    if (( DRY_RUN )); then
      warn "DRY-RUN: Secure Boot is not recorded as active (SecureBoot=$sb)."
    else
      die "Secure Boot is not active (SecureBoot=$sb). Enable it in the BIOS and try again."
    fi
  fi
  confirm "I will run 'eac-setup boot': it sets BootNext to the '$EAC_LABEL' entry and reboots." BOOT
  run eac-setup boot
}

do_verify() {
  require_root verify
  local rc=0
  if (( DRY_RUN )); then
    printf '+ %s\n' "eac-status"
    return 0
  fi
  if ! command -v eac-status >/dev/null 2>&1; then
    die "eac-status is missing; run 'sudo $SCRIPT_PATH install'."
  fi
  eac-status || rc=$?
  if [[ "$(uname -r)" != *-cachyos-eac ]]; then
    warn "You are not booted into the EAC kernel ($(uname -r)); eac-status only validated the boot files."
  fi
  return "$rc"
}

do_update() {
  require_root update
  init_machine_id
  detect_esp
  if [[ -z $MACHINE_ID ]]; then
    die "Could not read /etc/machine-id."
  fi

  log "Updating EAC packages from the temporary CachyOS repo"
  confirm "I will update the 5 EAC packages from the temporary CachyOS repo and re-extract eac-setup/eac-status. Keys are not re-enrolled." UPDATE
  prepare_temp_config
  import_key
  run pacman -Sy --noconfirm --config "$PACMAN_TMP_CONF"

  log "Checking version compatibility"
  if (( DRY_RUN )); then
    printf '+ %s\n' "(compare installed nvidia-utils and systemd with what the EAC packages require)"
  else
    check_compat "$PACMAN_TMP_CONF"
  fi

  run pacman -S --needed --noconfirm --config "$PACMAN_TMP_CONF" "${EAC_PKGS[@]}"

  extract_eac_tools
  link_eac_setup

  log "Verifying CachyOS signatures"
  if (( DRY_RUN )); then
    printf '+ %s\n' "verify EAC vmlinuz and systemd-boot signatures (skipped in dry-run)"
  else
    verify_single_cachyos_signature /boot/vmlinuz-linux-cachyos-eac
    verify_single_cachyos_signature "$ESP/EFI/cachyos-eac/systemd-bootx64.efi"
    if [[ -f "$ESP/$MACHINE_ID/linux-cachyos-eac/vmlinuz" ]]; then
      verify_single_cachyos_signature "$ESP/$MACHINE_ID/linux-cachyos-eac/vmlinuz"
    fi
  fi
  log "Update complete. Keys were NOT re-enrolled."
}

# Removes the GRUB_TOP_LEVEL block added by eac-setup (comment + next line).
remove_eac_grub_top_level() {
  local f=/etc/default/grub
  if ! grep -qF '# Added by eac-setup:' "$f" 2>/dev/null; then
    return 0
  fi
  printf '+ %s\n' "remove the GRUB_TOP_LEVEL block from $f"
  if (( DRY_RUN )); then
    return 0
  fi
  local tmp line drop_next=0
  tmp="$(mktemp)"
  while IFS= read -r line || [[ -n $line ]]; do
    if (( drop_next )); then
      drop_next=0
      if [[ $line == GRUB_TOP_LEVEL=* ]]; then
        continue
      fi
    fi
    if [[ $line == "# Added by eac-setup:"* ]]; then
      drop_next=1
      continue
    fi
    printf '%s\n' "$line"
  done < "$f" > "$tmp"
  cat "$tmp" > "$f"
  rm -f "$tmp"
}

do_revert() {
  require_root revert
  init_machine_id
  detect_esp
  local kr
  kr="$(uname -r)"
  if [[ $kr == *-cachyos-eac ]]; then
    die "You are booted into the EAC kernel ($kr). Reboot into the normal kernel before reverting."
  fi

  confirm "I will remove the UEFI entry, the files and the EAC packages. I will not touch the sbctl keys or the firmware; Secure Boot is restored in the BIOS." REVERT

  local num
  num="$(uefi_entry_number)"
  if (( DRY_RUN )); then
    printf '+ %s\n' "efibootmgr -N"
    printf '+ %s\n' "efibootmgr -b <number of '$EAC_LABEL'> -B"
  else
    run efibootmgr -N || true
    if [[ -n $num ]]; then
      run efibootmgr -b "$num" -B
    else
      log "No UEFI entry '$EAC_LABEL'; nothing to delete."
    fi
  fi

  run rm -rf "$ESP/EFI/cachyos-eac"
  run rm -f "$ESP/loader/entries/cachyos-eac.conf"
  restore_loader_conf

  if [[ -n $MACHINE_ID ]]; then
    run rm -rf "$ESP/$MACHINE_ID/linux-cachyos-eac"
    run rm -rf "/boot/$MACHINE_ID/linux-cachyos-eac"
  fi

  local -a installed=()
  local p joined
  if (( DRY_RUN )); then
    printf -v joined '%s ' "${EAC_PKGS[@]}"
    printf '+ pacman -Rns --noconfirm %s\n' "${joined% }"
  else
    for p in "${EAC_PKGS[@]}"; do
      if pacman -Q "$p" >/dev/null 2>&1; then
        installed+=("$p")
      fi
    done
    if (( ${#installed[@]} > 0 )); then
      run pacman -Rns --noconfirm "${installed[@]}"
    else
      log "No EAC package installed; nothing to remove."
    fi
  fi

  run rm -f /boot/vmlinuz-linux-cachyos-eac /boot/initramfs-linux-cachyos-eac.img /boot/initramfs-linux-cachyos-eac-fallback.img

  remove_eac_grub_top_level

  run rm -f /usr/local/bin/eac-setup /usr/local/bin/eac-status
  if [[ -L /usr/bin/eac-setup ]]; then
    local target
    target="$(readlink /usr/bin/eac-setup || true)"
    if [[ $target == "/usr/local/bin/eac-setup" ]]; then
      run rm -f /usr/bin/eac-setup
    fi
  fi
  run rm -f /usr/local/share/applications/cachyos-eac-boot.desktop
  run rm -rf /var/lib/eac-setup

  remove_repo_block
  remove_cachy_db

  if command -v grub-mkconfig >/dev/null 2>&1; then
    run grub-mkconfig -o /boot/grub/grub.cfg
  fi

  log "Software reversion complete. /var/lib/sbctl and the firmware remain untouched."
  cat <<EOF
To disable Secure Boot or restore the OEM keys:
  BIOS -> Boot -> Secure Boot:
    Secure Boot = Disabled (or OS Type = Other OS)
    Key Management -> Restore Factory Keys / Delete all keys
System backup: $BACKUP_DIR
EOF
}

do_bios() {
  require_root bios
  confirm "I will reboot directly into the firmware settings (systemctl reboot --firmware-setup)." BIOS
  run systemctl reboot --firmware-setup
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------

main() {
  local cmd="help" cmd_set=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes)
        YES=1
        ;;
      --dry-run)
        DRY_RUN=1
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      status|install|enroll|boot|verify|update|revert|bios|help)
        if (( cmd_set )); then
          die "Specify only one command (you already gave '$cmd', '$1' is extra)."
        fi
        cmd="$1"
        cmd_set=1
        ;;
      *)
        die "Unknown command or option: $1 (use -h)"
        ;;
    esac
    shift
  done

  init_machine_id
  if [[ -f /var/lib/pacman/sync/cachyos.db ]]; then
    CACHY_DB_PREEXISTED=1
  fi
  trap cleanup EXIT

  case "$cmd" in
    status) do_status ;;
    install) do_install ;;
    enroll) do_enroll ;;
    boot) do_boot ;;
    verify) do_verify ;;
    update) do_update ;;
    revert) do_revert ;;
    bios) do_bios ;;
    help) usage ;;
  esac
}

main "$@"
