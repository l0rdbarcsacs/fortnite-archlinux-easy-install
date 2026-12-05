# Fortnite on Arch Linux — Easy Install

This repository installs a second, CachyOS-signed kernel (`linux-cachyos-eac`) alongside your normal Arch Linux kernel, with its own UEFI boot entry, so Easy Anti-Cheat can see the boot chain it expects: Secure Boot enabled with a distro CA, TPM 2.0, and IOMMU. Your GRUB setup, your default kernel, and your normal boot entry are left alone. The kernel work and the gaming stack each have a script, and the kernel changes are reversible.

> [!WARNING]
> This is a **beta** route, not a bypass and not a cheat. It does not evade Easy Anti-Cheat; it builds the chain Epic requires.
>
> Replacing Secure Boot keys (`PK`, `KEK`, `db`) changes firmware state for **every** operating system on the disk. If Windows or another OS uses BitLocker, suspend it and keep its recovery key. If you use LUKS, know your recovery path. A mistake here can leave a machine unable to boot.
>
> Whether Epic accepts the CachyOS EAC CA is **not publicly confirmed**. A green `eac-status` proves only that the local chain is valid.
>
> Keep an Arch live USB and your motherboard manual ready. Use at your own risk; there is no warranty.

## What it does

- Installs `linux-cachyos-eac` 7.3.7-3 with its prebuilt NVIDIA open modules (`linux-cachyos-eac-nvidia-open` 7.3.7-3).
- Adds a dedicated UEFI entry named **CachyOS EAC**, backed by a signed systemd-boot binary in `EFI/cachyos-eac`, so the EAC kernel boots without going through GRUB.
- Leaves GRUB, the normal kernel, and the normal boot order intact. `boot` sets `BootNext` for one boot only.
- Installs the gaming stack separately: Heroic Games Launcher, `proton-cachyos-slr` 1:11.0.20261015-1, and GameMode.
- Provides a `revert` path that removes the entry, files, and packages it added.

## Verified end to end

The full flow was executed on the test system on 2026-12-05. After `boot`:

- `uname -r` was `7.3.7-3-cachyos-eac` and `BootCurrent` pointed to the `CachyOS EAC` entry.
- `sbctl status` showed `Secure Boot: Enabled (user)`, `Setup Mode: Disabled`, vendor keys `microsoft custom`.
- `/sys/kernel/security/lockdown` was `integrity`, `sig_enforce` was `Y`, and `kexec_load_disabled` was `1`.
- The EAC kernel command line had no `iommu=pt` or `gpu_unlock.targets=all`.
- `nvidia-open` replaced `nvidia-open-dkms`.

`eac-status` itself was not run at publish time (it needs root). Boot the EAC entry and run `sudo ./scripts/fortnite-eac.sh verify`; it should end with `All checks passed`.

## Requirements

| Requirement | Detail |
|---|---|
| Firmware | UEFI. Legacy/CSM boot is not supported. |
| TPM | TPM 2.0, enabled in firmware. |
| IOMMU | AMD-Vi or Intel VT-d enabled, with ACPI `IVRS` or `DMAR` tables present. |
| Boot loader | GRUB. `install` reinstalls it with the TPM module. |
| ESP | Mounted at `/boot`. Other mount points are rejected. |
| Free space | At least 400 MiB free on the ESP for the EAC kernel and initramfs. |
| GPU | NVIDIA Turing or newer for the prebuilt open modules. Older cards use the `nvidia-580xx` legacy branch, which is outside this project's tested path. |
| Network | Needed to reach the Arch mirrors and the CachyOS mirror. |
| Privileges | Root for `install`, `enroll`, `boot`, `verify`, and `update`. |

## Quick start

Run `./scripts/fortnite-eac.sh status` first for a read-only report. Then follow the six steps below. Details, BIOS steps, and caveats are in [`docs/runbook.md`](docs/runbook.md).

```bash
# 1. Preflight, backup, EAC packages, signing tools, GRUB with TPM.
#    Does not touch firmware. Replaces nvidia-open-dkms with nvidia-open.
sudo ./scripts/fortnite-eac.sh install

# 2. BIOS: Boot -> Secure Boot -> Secure Boot Mode = Custom
#    Key Management -> Delete all Secure Boot Variables (leaves Setup Mode).
sudo ./scripts/fortnite-eac.sh bios

# 3. Enroll your keys and the CachyOS EAC CA, sign GRUB and the normal
#    kernel, and create the "CachyOS EAC" entry.
sudo ./scripts/fortnite-eac.sh enroll

# 4. BIOS: OS Type = Windows UEFI Mode, Secure Boot Mode = Custom,
#    Secure Boot = Enabled.
sudo ./scripts/fortnite-eac.sh bios

# 5. Requires Secure Boot active. Sets BootNext and reboots into the EAC entry.
sudo ./scripts/fortnite-eac.sh boot

# 6. On the EAC kernel: run the full local check.
sudo ./scripts/fortnite-eac.sh verify
```

`--yes` skips confirmations; `--dry-run` prints the commands without running them and does not require root. Use `update` after an Arch or CachyOS update to resync the five EAC packages without re-enrolling keys.

## What changes on your system

| Path or setting | Change |
|---|---|
| `/var/lib/fortnite-eac/` | Temporary pacman configs, package cache, and state. Removed when the script exits. |
| `/etc/pacman.conf` | A `[cachyos]` block is added only while `enroll` runs `eac-setup`, then removed by a trap. |
| `/var/lib/sbctl` | `sbctl` keys, created by `eac-setup` during `enroll`. |
| `EFI/GRUB/grubx64.efi`, `EFI/BOOT/BOOTX64.EFI` | GRUB reinstalled with `--modules=tpm --disable-shim-lock` and signed. |
| `EFI/cachyos-eac/systemd-bootx64.efi` | Signed systemd-boot used by the **CachyOS EAC** entry. |
| `$ESP/<machine-id>/linux-cachyos-eac/` | Signed kernel copy on the ESP, plus `/boot/vmlinuz-linux-cachyos-eac` and its initramfs. |
| UEFI boot entries | A new **CachyOS EAC** entry; `BootNext` is used only for the next boot. |
| Packages | The five EAC packages above; `sbctl`, `sbsigntools`, `tpm2-tools`, `efibootmgr`, `mokutil`, `efitools`, `libarchive`. |
| NVIDIA stack | `nvidia-open-dkms` is replaced by the prebuilt `nvidia-open` before the EAC modules are installed. |
| `/usr/local/bin/eac-setup`, `/usr/local/bin/eac-status` | Extracted from the `cachyos-settings` package; `/usr/bin/eac-setup` is a symlink. |
| `/root/fortnite-eac-backup` | Backup of the previous pacman, GRUB, and loader configuration. |

## Why this does not run `cachyos-repo.sh`

The official `cachyos-repo.tar.xz` is not used, and neither is `cachyos-repo.sh`. It would:

- install its own `pacman` 7.1.0, replacing the Arch package manager;
- add one ISA-optimized repository depending on the CPU: `cachyos-v3` (x86-64-v3), `cachyos-v4` (x86-64-v4), or `cachyos-znver4`;
- pull a `[cachyos]` repository that overlapped **49 installed packages on the test system**, including `pacman`, `linux-firmware*`, `mesa`, and `nvidia-utils`.

Running `pacman -Syu` with any `[cachyos*]` repository active can partially upgrade the system and break it. The installer instead points pacman at a temporary `--config` file that contains only the official repositories plus one `[cachyos]` stanza for the five EAC packages. Before the official `-Syu`, it strips **every** `[cachyos*]` section from the generated config, so the system update never sees a CachyOS repository.

## Why `cachyos-settings` is not installed

`cachyos-settings` 1:1.4.8-1 would enable `systemd-resolved`, `systemd-oomd`, and `ananicy-cpp`, set `vm.swappiness=100`, and add module blacklists. Those are system-wide behavior changes unrelated to Fortnite. The installer extracts only two binaries from the package with `bsdtar` — `eac-setup` and `eac-status` — and installs them to `/usr/local/bin`. The package itself is never installed.

## Verify

```bash
sudo ./scripts/fortnite-eac.sh verify
```

`verify` runs `eac-status` and propagates its exit code. The expected final line is:

```text
All checks passed
```

This validates the local chain: signatures, kernel command line, Secure Boot state, TPM, and IOMMU. It does **not** check whether Epic's servers accept the CachyOS EAC CA. If `eac-status` passes and Fortnite still reports an unsupported system, you have hit the known beta limit, not a configuration bug. Running `verify` outside the EAC kernel only validates the boot files and prints a warning.

## Play

Install the gaming stack once:

```bash
sudo ./scripts/fortnite-gaming.sh install
./scripts/fortnite-gaming.sh status
```

If any Heroic package is already installed — including the 3.0 beta
(`heroic-games-launcher-git`) — the script leaves it in place and only installs
Proton and GameMode. `heroic-games-launcher-bin` would conflict with another
Heroic over `/usr/bin/heroic`.

Then, in Heroic:

1. Open Heroic and sign in with your Epic account. Do not launch the Epic launcher separately.
2. If Fortnite is not installable, enable **"Allow installation of games with broken or denied anticheat"** in Heroic's settings.
3. Install Fortnite. Heroic shows the **"Fortnite on Linux (beta)"** dialog; choose **Continue installation**.
4. In the game's settings, open the **WINE** tab and select **`Proton - proton-cachyos-slr`**.
5. Enable **GameMode** for the title.

Always boot the **CachyOS EAC** entry before playing. The normal GRUB entry does not carry the EAC kernel command line. Steam Deck and SteamOS are not supported for this route.

## Rollback

Boot the normal kernel first; `revert` refuses to run while `uname -r` ends in `-cachyos-eac`.

```bash
sudo ./scripts/fortnite-eac.sh revert
```

`revert` removes the **CachyOS EAC** entry and `EFI/cachyos-eac/`, the kernel copy and `/boot` files, the loader entry, the five EAC packages, and the extracted tools. It restores `loader.conf` from backup and removes the temporary `[cachyos]` block and `cachyos.db`.

It does **not** delete the `sbctl` keys in `/var/lib/sbctl`, restore OEM firmware keys, disable Secure Boot, or reinstall `nvidia-open-dkms`. In BIOS, set Secure Boot to `Disabled` and restore the factory keys if you want the original firmware state. Restore keys with Secure Boot off: enabling it with OEM keys while GRUB is signed by your keys can break normal boot.

## Troubleshooting

- **`uname -r` has no `-cachyos-eac` after `boot`.** Secure Boot may not have been active, the UEFI entry may be missing, or `BootNext` pointed elsewhere. Check `efibootmgr` and `$ESP/EFI/cachyos-eac/systemd-bootx64.efi`, then run `boot` again.
- **The EAC entry contains `iommu=pt`.** `eac-setup` copies `/proc/cmdline`; `enroll` removes `iommu=pt` and `gpu_unlock.targets=all` and requires `iommu.passthrough=0`. Re-run `enroll`.
- **`eac-status` passes but Fortnite says the system is unsupported.** Epic does not accept this CA yet. There is no local fix; use the cloud route in [`docs/cloud-gaming.md`](docs/cloud-gaming.md).
- **`boot` aborts.** Secure Boot is not enabled. Set `Secure Boot = Enabled` in BIOS and retry.
- **Package version conflicts.** The EAC modules require `nvidia-utils=620.85.02` and `systemd=262.2-1`. Update Arch first, then rerun `install`.
- **`install` stops on free space.** The ESP needs 400 MiB free; the EAC kernel and initramfs do not fit otherwise.

More cases are covered in [`docs/runbook.md`](docs/runbook.md).

## Documentation

- [`docs/runbook.md`](docs/runbook.md) — exact sequence, BIOS steps, Heroic setup, risks, rollback.
- [`docs/cachyos-kernel-route.md`](docs/cachyos-kernel-route.md) — long-form technical route: why the Arch kernel fails EAC, key enrollment, and signature checks.
- [`docs/cloud-gaming.md`](docs/cloud-gaming.md) — playing Fortnite without changing the kernel (Xbox Cloud Gaming, GeForce NOW, Amazon Luna).
- [`scripts/fortnite-eac.sh`](scripts/fortnite-eac.sh) — kernel, boot entry, keys, and rollback (`status`, `install`, `enroll`, `boot`, `verify`, `update`, `revert`, `bios`).
- [`scripts/fortnite-gaming.sh`](scripts/fortnite-gaming.sh) — Heroic, Proton, and GameMode (`install`, `status`).

## Tested on

- Arch Linux x86_64, UEFI
- GRUB 2.12
- ESP mounted at `/boot` (1 GiB)
- AMD Ryzen 7 7700
- NVIDIA GeForce RTX 3070
- TPM 2.0
- IOMMU with ACPI `IVRS`

Other distributions, boot loaders, and filesystems are untested. The script assumes Arch's package layout and GRUB.

## License

MIT.
