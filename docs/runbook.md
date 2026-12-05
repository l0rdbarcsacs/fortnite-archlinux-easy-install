# Runbook: native Fortnite with Secure Boot

> **Tested configuration:** AMD Ryzen 7 7700, NVIDIA RTX 3070 (GA104), Arch Linux x86_64, UEFI, GRUB 2.12, ESP on `/boot` (vfat, 1 GiB, 615 MiB free). The BIOS steps use an ASUS board as the example.
>
> **Goal:** boot a second kernel, `linux-cachyos-eac`, signed by the CachyOS CA, with the full Secure Boot chain (TPM 2.0, IOMMU active, `lockdown=integrity`, `module.sig_enforce=1`), and run Fortnite through Heroic + Proton.
>
> **Tool:** [`scripts/fortnite-eac.sh`](../scripts/fortnite-eac.sh). Phases: `status`, `install`, `enroll`, `boot`, `verify`, `update`, `revert`, `bios`. Heroic and Proton are separate, with [`scripts/fortnite-gaming.sh`](../scripts/fortnite-gaming.sh).
>
> **What the script cannot do:** enter the BIOS, sign in to Epic, or accept the anti-cheat notice. You do that in the GUI.
>
> **Verified end to end (2026-12-05):** after `boot`, the test system reports `uname -r` = `7.3.7-3-cachyos-eac` and `BootCurrent` on the `CachyOS EAC` entry; `sbctl status` shows Secure Boot Enabled (user), Setup Mode Disabled and vendor keys microsoft+custom; `lockdown=integrity`, `module.sig_enforce=Y`, `kexec_load_disabled=1`; the sanitized entry has no `iommu=pt`/`gpu_unlock.targets=all`; `nvidia-open` replaced `nvidia-open-dkms`. `eac-status` was not run at publish time.

Commands run from the repo root. The full technical background is in the deep dive [`cachyos-kernel-route.md`](cachyos-kernel-route.md).

---

## 1. Mapping of the 10 steps

| # | Step you requested | What the script does | What you do | Deviation |
|---|---|---|---|---|
| 1 | Add the CachyOS repo and run `pacman -Syu` | Does not add `[cachyos]` to `/etc/pacman.conf` permanently. The only `pacman -Syu` in `install` uses a temporary config with official repos only; the EAC packages are resolved with a second temporary config (`--config`) that does include `[cachyos]`. | Nothing. | The official `cachyos-repo.tar.xz` installs its own `pacman` 7.1.0 and adds a single ISA-optimized repository chosen from the CPU (`x86-64-v3`, `x86-64-v4` or `znver4`); moreover `[cachyos]` overlaps 49 installed packages. It is discarded entirely. See §2.a. |
| 2 | Install the EAC kernel, prebuilt NVIDIA drivers and tools | First, preflight: ESP on `/boot`, GRUB, TPM 2.0, IVRS/DMAR table, at least 400 MiB free and Secure Boot disabled. Installs the five EAC packages (`linux-cachyos-eac`, `linux-cachyos-eac-nvidia-open`, `systemd-boot-cachyos-signed`, `cachyos-eac-signing-key`, `cachyos-eac-grub-hook`) with the temporary config; installs `sbctl`, `sbsigntools`, `tpm2-tools`, `efibootmgr`, `mokutil`, `efitools` and `libarchive` from the official repos; replaces `nvidia-open-dkms` with prebuilt `nvidia-open`; extracts `eac-setup` and `eac-status` from `cachyos-settings` without installing that package. | Nothing. | `nvidia-open-dkms` is replaced with prebuilt `nvidia-open` (Arch) before installing the EAC modules; the normal kernel keeps NVIDIA and the EAC kernel uses `linux-cachyos-eac-nvidia-open`. See §2.b. |
| 3 | Prepare GRUB for signing | Prepares GRUB (`grub-install` with `--modules=tpm --disable-shim-lock`) and copies `grubx64.efi` to the fallback `BOOTX64.EFI`. The sbctl keys are created by `eac-setup` in `enroll`. | Nothing. | There is no separate manual "prepare GRUB" step: `install` leaves GRUB with TPM and signing happens at enrollment, which is when the keys exist in firmware. |
| 4 | Put the BIOS in Setup Mode | Cannot. It detects the state but does not touch the firmware. | `sudo systemctl reboot --firmware-setup` and, in the BIOS, delete all Secure Boot variables (§5). | An unavoidably manual step. |
| 5 | Run `eac-setup` | `enroll` requires Setup Mode active or existing `sbctl` keys; places the `[cachyos]` block with markers in `/etc/pacman.conf`, runs `eac-setup` (`-y` with `--yes`) and removes it with a `trap` even on failure. Then it sanitizes the `options` entry by removing `iommu=pt` and `gpu_unlock.targets=all`, and verifies: `root=`, `iommu.passthrough=0`, absence of both tokens, exactly one CachyOS signature on the kernel/systemd-boot entry/ESP copy, CA `CachyOS EAC CA` in `sbctl list-enrolled-keys`, and `sbctl verify` on GRUB, `BOOTX64.EFI` and every `/boot/vmlinuz-*` except the EAC kernel. | Nothing, except confirming. | The `[cachyos]` block is temporary: `eac-setup` calls `pacman -S` internally and would fail with "target not found" if the EAC packages were not in a visible repo. |
| 6 | Enable Secure Boot | Cannot touch the BIOS. `boot` checks that Secure Boot is active and aborts if not. | BIOS: `Secure Boot Enabled`, `Secure Boot Mode = Custom`, `OS Type = Windows UEFI Mode` (§5). | Manual step. On ASUS, `Other OS` disables Secure Boot. |
| 7 | `eac-setup boot` | `boot` requires Secure Boot active (otherwise aborts) and runs `eac-setup boot`, which sets `BootNext` to the `CachyOS EAC` entry and reboots. | Confirm the reboot. | `BootNext` is one-shot: the next reboot returns to normal boot on its own. |
| 8 | `eac-status` | `verify` runs `eac-status` and propagates its exit code. If `uname -r` does not end in `-cachyos-eac`, it warns that only boot files were validated. | Nothing. | `eac-status` validates the local chain, not Epic's acceptance of the CA. See §6. |
| 9 | Heroic + `proton-cachyos-slr` + GameMode | Separate phase: `sudo ./scripts/fortnite-gaming.sh install` installs `gamemode` and `lib32-gamemode` from the official repos and `proton-cachyos-slr` 1:11.0.20261015-1 from a temporary CachyOS repo. The CachyOS repo offers `heroic-games-launcher-bin` 2.22.1-2, but the test system already has 2.22.4-1: the script does not downgrade it (it skips Heroic if the local version is greater than or equal to the repo version). | Sign in to Epic inside Heroic. | AUR is avoided: the CachyOS repo provides binaries with the verified versions. See §2.c. |
| 10 | Configure Heroic and play | Nothing. It is GUI. | Heroic settings, install Fortnite, select Proton, GameMode (§7). | A manual step by design. |

**Time and space:** between 1 and 2 hours of manual work (BIOS and downloads included) and about 34 GB for Fortnite. The script part is minutes.

---

## 2. Justified deviations

### a. No `cachyos-repo.tar.xz` and no `pacman -Syu` with `[cachyos]`

- The official repo installer (`cachyos-repo.tar.xz`) installs its **own `pacman` 7.1.0** and adds a single ISA-optimized repository chosen from the CPU (`x86-64-v3`, `x86-64-v4` or `znver4`). That changes the system package manager, not just a repo.
- `[cachyos]` contains 870 packages and **overlaps 49 installed packages**, among them `pacman`, `linux-firmware*`, `mesa`, `nvidia-utils`, `nvidia-settings`, `amd-ucode` and `nodejs`. A `pacman -Syu` with that repo active can downgrade or mix versions across the whole system.
- Therefore the script **never** runs `-Syu` with `[cachyos]` active: the `-Syu` in `install` uses a temporary config with official repos only, and the EAC packages are resolved with another temporary config (`--config`) that contains `[cachyos]` and is removed when done.

### b. `cachyos-settings` is not installed

`cachyos-settings` 1:1.4.8-1 brings unacceptable side effects on the test system: it enables `systemd-resolved`, `systemd-oomd` and `ananicy-cpp`, sets `vm.swappiness=100` and adds module blacklists. Only the `/usr/bin/eac-setup` and `/usr/bin/eac-status` binaries are extracted from its package with `bsdtar`, without installing it.

`install` also replaces `nvidia-open-dkms` with prebuilt `nvidia-open` (Arch) before installing the EAC modules. The EAC boot carries `module.sig_enforce=1` and local DKMS modules are not signed by an accepted CA; the prebuilt also avoids DKMS rebuilds on every update. The normal kernel keeps NVIDIA and the EAC kernel uses `linux-cachyos-eac-nvidia-open`.

### c. Heroic and Proton come from the CachyOS repo, not AUR

- The CachyOS repo offers `heroic-games-launcher-bin` 2.22.1-2 and `proton-cachyos-slr` 1:11.0.20261015-1 as precompiled binaries. The test system first ran `heroic-games-launcher-bin` 2.22.4-1 and later switched to the 3.0 beta (`heroic-games-launcher-git`), so `fortnite-gaming.sh install` leaves **any** installed Heroic variant alone — installing `-bin` next to another Heroic would conflict over `/usr/bin/heroic`. Proton is still installed from the repo with the same temporary pacman config mechanism with `[cachyos]`.
- The AUR alternative exists, but it forces compiling or depending on `-git`, does not pin these versions and adds build time. It is documented as a fallback if the CachyOS repo changes, not as the main route.

---

## 3. Verified versions (2026-12-05)

| Package / element | Version | Requirement or note |
|---|---|---|
| `linux-cachyos-eac` | 7.3.7-3 | Kernel signed by the CachyOS CA; depends on `coreutils`, `kmod`, `initramfs` |
| `linux-cachyos-eac-nvidia-open` | 7.3.7-3 | Requires `nvidia-utils=620.85.02` (installed: 620.85.02-1); `install` compares versions and aborts if they do not match |
| `systemd-boot-cachyos-signed` | 262.2_1-1 | Requires `systemd=262.2-1` (installed: 262.2-1) |
| `cachyos-eac-signing-key` | 1-2 | Installs `/usr/share/cachyos-eac/cachyos-eac-ca.crt` |
| `cachyos-eac-grub-hook` | 1-1 | Hook `/usr/lib/initcpio/post/cachyos-eac-esp`: copies the EAC kernel to the ESP |
| `cachyos-settings` | 1:1.4.8-1 | Only `eac-setup` and `eac-status` are extracted; it is not installed |
| `heroic-games-launcher-bin` | 2.22.1-2 in the repo; 2.22.4-1 installed | The script does not downgrade: it skips Heroic if the local version is greater than or equal to the repo version; the stock `heroic-games-launcher` 2.22.4-2 replaces `-bin` |
| `proton-cachyos-slr` | 1:11.0.20261015-1 | CachyOS repo |
| Current kernel | `linux 7.3.6.arch1-2` | Normal boot; not touched |
| GRUB | 2.12 | Remains the normal boot manager |
| ESP `/boot` | vfat, 615 MiB free | `install` requires ≥400 MiB free; the copied EAC kernel + initramfs use ~40 MiB |
| GPU | RTX 3070 (GA104) | `nvidia-open` 620.85.02-1 (prebuilt) for the normal kernel; `nvidia-open-dkms` is removed in `install` |
| TPM 2.0 | Present | Epic requirement |
| IOMMU | ACPI IVRS present (AMD) | `enroll` removes the `iommu=pt` token from the EAC entry and requires `iommu.passthrough=0` |
| `sbctl` | No keys (`/var/lib/sbctl` does not exist) | Created in `enroll` (`eac-setup`) |
| Secure Boot / Setup Mode | Both disabled (before `install`) | Enabled in the BIOS |

The CachyOS signing key (fpr `882DCFE48E2051D48E2562ABF3B607488DB35A47`) is not imported into the system keyring. To validate the CachyOS repo packages it must be imported and signed locally; the script does this before resolving the packages with the temporary config. That does not install the repo or change the system `pacman.conf`.

---

## 4. Exact sequence

```bash
# 0. Read-only report, no root (optional).
./scripts/fortnite-eac.sh status

# 1. Preflight, backup, EAC packages, tools and GRUB with TPM.
#    Replaces nvidia-open-dkms with nvidia-open. Does not touch the firmware.
sudo ./scripts/fortnite-eac.sh install

# 2. BIOS: Boot -> Secure Boot -> Secure Boot Mode = Custom
#    Key Management -> Delete all Secure Boot Variables  (leaves Setup Mode, SB off)
sudo ./scripts/fortnite-eac.sh bios

# 3. eac-setup: enrolls keys + CachyOS CA, signs GRUB and the normal kernel,
#    creates the "CachyOS EAC" UEFI entry and the loader entries. Then sanitizes
#    iommu=pt and verifies signatures and keys.
sudo ./scripts/fortnite-eac.sh enroll

# 4. BIOS: OS Type = Windows UEFI Mode, Secure Boot Mode = Custom,
#    Secure Boot Enabled.
sudo ./scripts/fortnite-eac.sh bios

# 5. Requires Secure Boot active; eac-setup boot sets BootNext and reboots.
sudo ./scripts/fortnite-eac.sh boot

# 6. In the EAC kernel: full eac-status, with its exit code.
sudo ./scripts/fortnite-eac.sh verify

# 7. Heroic, Proton and GameMode (separate script).
sudo ./scripts/fortnite-gaming.sh install
```

Sequence notes:

- `bios` is equivalent to `systemctl reboot --firmware-setup`.
- `boot` **reboots**. It sets `BootNext`, which is one-shot: on the next reboot the firmware returns to the normal entry (GRUB) without you changing anything in the BIOS. If GRUB ordered `linux-cachyos-eac` first, `eac-setup` sets `GRUB_TOP_LEVEL` to the normal kernel in `/etc/default/grub` and regenerates `grub.cfg`. The EAC kernel still appears in the menu, but it is not the default.
- `boot` aborts if Secure Boot is not active; enable it in the BIOS and retry.
- `verify` runs `eac-status` and propagates its exit code. If you are not in the EAC kernel, it warns that it only validated boot files.
- `update` re-syncs the five EAC packages, re-extracts `eac-setup`/`eac-status` and verifies signatures, without re-enrolling. Use it after an Arch or CachyOS update.
- If `install` warns that Secure Boot is already active, disable it in the BIOS before continuing.
- Do not enable Secure Boot between `install` and `enroll`: enrollment needs Setup Mode.

---

## 5. BIOS steps (ASUS example)

### Before touching keys

- Suspend BitLocker if you ever add Windows, and keep the recovery key at hand. The test system has no Windows or LUKS detected, but the warning applies to any disk you add.
- Have an Arch live USB and the motherboard manual. Deleting Secure Boot variables is reversible, but if normal boot fails you will not want to improvise.
- `install` already makes this backup in `/root/fortnite-eac-backup`; the manual block is only to verify or repeat it. No script restores the firmware:

  ```bash
  sudo pacman -S --needed efitools
  sudo mkdir -p /root/secureboot-backup
  cd /root/secureboot-backup
  for var in PK KEK db dbx; do sudo efi-readvar -v "$var" -o "old_${var}.esl"; done
  ```

### Setup Mode (step 4)

1. `Boot` -> `Secure Boot`.
2. `Secure Boot Mode` = `Custom`.
3. `Key Management` -> `Delete all Secure Boot Variables`.
4. Save and exit. The machine boots with Secure Boot disabled and in Setup Mode.

### Enable Secure Boot (step 6)

1. `Boot` -> `Secure Boot`.
2. `OS Type` = `Windows UEFI Mode`. On ASUS, `Other OS` disables Secure Boot.
3. `Secure Boot Mode` = `Custom`.
4. `Secure Boot` = `Enabled`.
5. Save and exit.

---

## 6. Verification and what it means

In the EAC kernel:

```bash
sudo ./scripts/fortnite-eac.sh verify
```

The `eac-status` output must end in `All checks passed`; `verify` propagates that exit code. It validates, among other things, that:

- the running kernel is the EAC one (`uname -r` ends in `-cachyos-eac`);
- Secure Boot is active and the `CachyOS EAC CA` CA appears in the enrolled keys;
- `eac-status` requires on the cmdline `iommu.passthrough=0`, `lockdown=integrity`, `lsm=...bpf`, `module.sig_enforce=1` and `sysctl.kernel.kexec_load_disabled=1` (`intel_iommu=on` only on Intel), and checks the IOMMU groups;
- the absence of `iommu=pt` and `gpu_unlock.targets=all` is not enforced by `eac-status`: it is enforced by `enroll` (`verify_entry_options`), which also requires `root=` and `iommu.passthrough=0`;
- the boot files (`vmlinuz-linux-cachyos-eac`, signed systemd-boot, copy in `$ESP/$MACHINE_ID/linux-cachyos-eac/vmlinuz`) have **a single signature**, the CachyOS one;
- TPM 2.0 and IOMMU are present.

`enroll` sanitizes the `options` line and removes two tokens inherited from `/proc/cmdline`: `iommu=pt` and `gpu_unlock.targets=all`. The validation requires `root=`, `iommu.passthrough=0` and the absence of `iommu=pt` and `gpu_unlock.targets=all`.

Outside the EAC kernel, `eac-status` only checks the boot files and `verify` says so explicitly; it does not expect to be in the EAC kernel.

**Important limit:** `eac-status` validates the local chain (signatures, cmdline, firmware). It does **not** validate that Epic accepts the CachyOS CA. If `eac-status` passes and Fortnite answers "system not supported", you are at the known limit of the beta: the chain is correct but the anti-cheat service does not accept this system. It is not a configuration fault that reinstalling fixes.

---

## 7. Heroic step by step

Install the pieces and check the result:

```bash
sudo ./scripts/fortnite-gaming.sh install
./scripts/fortnite-gaming.sh status
```

1. Open Heroic and sign in with your Epic account. Do not open the Epic launcher separately.
2. If Fortnite appears as not installable, enable this setting in Heroic: **"Allow installation of games with broken or denied anticheat"** (description: "Install titles even when their anticheat is known not to work on this system"). Epic marked it as beta and Heroic shows its own "Fortnite on Linux (beta)" dialog.
3. Install Fortnite. Heroic shows a dialog titled **"Fortnite on Linux (beta)"** with the text: "Epic has enabled Easy Anti-Cheat for Linux in Fortnite. Fortnite runs in Heroic through Proton on systems that meet Epic's requirements: Secure Boot (using your distro's keys), TPM 2.0, and IOMMU enabled." Press **"Continue installation"**. The dialog note makes it clear: "Steam Deck and SteamOS are not supported for Fortnite yet."
4. In the game settings, **WINE** tab, select **`Proton - proton-cachyos-slr`** as the Proton version.
5. Enable **GameMode** for the title.
6. First launch: Fortnite installs and registers Easy Anti-Cheat for Linux. Let it finish before closing; if interrupted, the next launch retries.
7. If something fails, open the game **logs** from Heroic (the title's log view) and inspect the Proton prefix before changing the configuration.

Heroic is already installed on the test system (`heroic-games-launcher-bin` 2.22.4-1). The CachyOS repo offers `-bin` 2.22.1-2 and the stock `heroic-games-launcher` 2.22.4-2, which replaces `-bin`; `fortnite-gaming.sh install` skips Heroic if the local version is greater than or equal to the repo version, so it does not downgrade it. Proton is installed from the repo.

Do not run the Epic launcher from Steam or from a desktop entry: the supported route is Heroic with the selected Proton.

---

## 8. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `uname -r` does not contain `cachyos-eac` after `boot` | `BootNext` pointed to the normal entry, the `CachyOS EAC` UEFI entry does not exist, or `boot` aborted because Secure Boot was not active | Enable Secure Boot and check `efibootmgr` and `$ESP/EFI/cachyos-eac/systemd-bootx64.efi`; retry `boot` |
| The EAC entry carries `iommu=pt` | `eac-setup` builds the cmdline from `/proc/cmdline` and **does not** remove `iommu=pt`; with that parameter the IOMMU stays in passthrough | `enroll` removes two tokens from `options`: `iommu=pt` and `gpu_unlock.targets=all`; it requires `iommu.passthrough=0`. Check the entry and re-run `enroll` |
| IOMMU not active / EAC does not see IOMMU | Missing `amd_iommu=on` or IOMMU disabled in firmware | Keep `amd_iommu=on` and `iommu.passthrough=0`; check `dmesg` for `AMD-Vi` and the firmware IOMMU option |
| Double signature on the EAC kernel or systemd-boot | `sbctl` signed CachyOS files (for example with `sbctl sign-all`) | `sbctl remove-file <file>` and reinstall the CachyOS package; the valid signature is only the `CachyOS EAC CA` one (`sbverify --cert /usr/share/cachyos-eac/cachyos-eac-ca.crt`) |
| `install` aborts due to version incompatibility | `linux-cachyos-eac-nvidia-open` requires `nvidia-utils=620.85.02` and `systemd-boot-cachyos-signed` requires `systemd=262.2-1`; `install` checks this before installing | Do not force versions or enable `[cachyos]` globally; update with official repos, wait for the CachyOS rebuild if Arch bumped `nvidia-utils` or `systemd` first, and retry `install`/`update` |
| `/boot` out of space | The ESP is 1 GiB with 615 MiB free; fallback initramfs and old kernels take too much | `install` requires ≥400 MiB free. Delete unused `initramfs-*-fallback.img` and old kernels; the copied EAC files use ~40 MiB |
| After rebooting it returns to the EAC entry | `GRUB_DEFAULT=saved` with `GRUB_SAVEDEFAULT=true` (or a manual `grub-set-default` to the EAC entry) | Adjust `/etc/default/grub` (remove `GRUB_SAVEDEFAULT` or use `grub-set-default` to the normal kernel), run `grub-mkconfig -o /boot/grub/grub.cfg` |
| DKMS modules do not load under EAC | `module.sig_enforce=1` and the custom modules are not signed by an accepted CA (`kvmfr`, `zenergy`/`zenpower3`, `virtualbox`). NVIDIA is no longer DKMS: `install` left `nvidia-open` precompiled | Expected: those modules are unavailable in the EAC entry; do not try to bypass signing, use normal boot for them |
| `sbctl verify` flags the EAC kernel as unsigned | `sbctl` only knows your key; the EAC kernel is signed by CachyOS | Normal. Verify with `sbverify --cert /usr/share/cachyos-eac/cachyos-eac-ca.crt`; do not sign it again |
| `eac-status` passes but Fortnite says "system not supported" | Epic does not accept the CachyOS CA (beta) | No local fix; document the case and use the cloud route in [`cloud-gaming.md`](cloud-gaming.md) |

---

## 9. Rollback

From the normal kernel (`revert` refuses if `uname -r` ends in `-cachyos-eac`):

```bash
sudo ./scripts/fortnite-eac.sh revert
```

`revert`:

- deletes `BootNext` and the `CachyOS EAC` UEFI entry, plus `EFI/cachyos-eac/`;
- deletes the `loader` entry and restores `loader.conf` from the backup;
- deletes `$ESP/$MACHINE_ID/linux-cachyos-eac/` and its copy in `/boot`;
- uninstalls the five EAC packages (`linux-cachyos-eac`, `linux-cachyos-eac-nvidia-open`, `systemd-boot-cachyos-signed`, `cachyos-eac-signing-key`, `cachyos-eac-grub-hook`);
- deletes `/usr/local/bin/eac-setup`, `/usr/local/bin/eac-status` and the `/usr/bin/eac-setup` symlink;
- removes the `[cachyos]` block from `pacman.conf` and `cachyos.db`.

What it does **not** do:

- does not delete the `sbctl` keys in `/var/lib/sbctl`;
- does not restore the firmware OEM keys;
- does not disable Secure Boot (that is BIOS);
- does not reinstall `nvidia-open-dkms`: the normal kernel keeps prebuilt `nvidia-open`.

The backup of the previous configuration stays in `/root/fortnite-eac-backup`.

After `revert`, in the BIOS: `Secure Boot` = `Disabled` and, if you want to return to the factory state, `Key Management` -> the restore factory keys option (`Restore Factory Keys` in the usual ASUS naming; if it does not appear, a CMOS/BIOS reset restores them). Restore with Secure Boot disabled: if you re-enable it with OEM keys without re-signing GRUB, normal boot may fail.

---

## 10. Risks and limits

- **Firmware key changes:** deleting and replacing `PK`/`KEK`/`db` affects any other system on the disk. BitLocker must be suspended beforehand; the test system has no Windows or LUKS, but the risk exists if you add disks.
- **Beta:** EAC support for Linux in Fortnite is beta. Epic may change the requirements or remove it.
- **Unconfirmed CA:** whether Epic accepts the `CachyOS EAC CA` CA is not publicly confirmed. A green `eac-status` does not guarantee it.
- **Not a bypass:** this does not evade the anti-cheat or enable cheats. It is the supported chain (Secure Boot, TPM 2.0, IOMMU). Manipulating signatures or the kernel for another purpose breaks the requirement and the support.
- **Space and time:** ~34 GB for Fortnite and 1-2 hours of work, with two BIOS reboots.
- **Not supported:** Steam Deck/SteamOS and tournaments are not supported for this route. If your requirement is "without changing the kernel", the answer remains the cloud route in the README ([`../README.md`](../README.md); step by step in [`cloud-gaming.md`](cloud-gaming.md)).
