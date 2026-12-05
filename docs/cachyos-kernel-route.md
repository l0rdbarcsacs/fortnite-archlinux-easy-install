---
title: "Fortnite on Arch Linux with Easy Anti-Cheat Linux v2 (beta)"
status: "beta / research"
last_verified: "2026-12-02"
scope: "Arch Linux x86_64, UEFI, AMD Ryzen 7700 + NVIDIA RTX 3070"
---

# Fortnite on Arch Linux with EAC Linux v2

> **OPTIONAL APPENDIX — REQUIRES A SECOND KERNEL.** This guide is NOT the "without changing the kernel" route. It installs `linux-cachyos-eac` and a CachyOS-signed systemd-boot. The cloud-gaming route (without changing the kernel) is in [`cloud-gaming.md`](cloud-gaming.md); the project front page is [`../README.md`](../README.md).

> **Dated research snapshot (2026-12-02).** Package versions and measurements in this document are from that date; see [`../README.md`](../README.md) and [`runbook.md`](runbook.md) for the current verified set.

> **Short answer:** yes, since **2 December 2026** Fortnite can be played on Linux in **beta**, but it is not a native client: it is the Windows build running under **Proton** and protected by **Easy Anti-Cheat Linux v2**. On **pure Arch Linux it is not officially tested**; Epic tested Bazzite, CachyOS, Fedora, Omarchy, and Ubuntu. The only known route on Arch is to use the **signed `linux-cachyos-eac` kernel** and the **CachyOS-signed systemd-boot**, keeping GRUB as the normal boot. It is an **unofficial, experimental** route, with firmware and boot-chain risk, and **EAC's acceptance of the CachyOS CA is not publicly confirmed** (it is inferred from the fact that Epic tested CachyOS).

This document keeps the full research, the state of the test system, the step-by-step tutorial, and error diagnosis. Claims are marked as **official**, **reported**, or **inference**.

---

## Index

1. [Summary and current state](#1-summary-and-current-state)
2. [What changed and what it means](#2-what-changed-and-what-it-means)
3. [Hard requirements of EAC Linux v2](#3-hard-requirements-of-eac-linux-v2)
4. [Which distros are tested (and which are not)](#4-which-distros-are-tested-and-which-are-not)
5. [State of the test system](#5-state-of-the-test-system)
6. [Possible routes on Arch](#6-possible-routes-on-arch)
7. [Tutorial: Arch + CachyOS EAC kernel](#7-tutorial-arch--cachyos-eac-kernel)
8. [Installing the Epic Games Launcher and Fortnite](#8-installing-the-epic-games-launcher-and-fortnite)
9. [Verification and maintenance](#9-verification-and-maintenance)
10. [Troubleshooting](#10-troubleshooting)
11. [Risks, limits, and frequently asked questions](#11-risks-limits-and-frequently-asked-questions)
12. [Sources](#12-sources)
13. [Appendix A: quick diagnosis](#appendix-a-quick-diagnosis)
14. [Appendix B: printable checklist](#appendix-b-printable-checklist)

---

## 1. Summary and current state

**Official (Epic, 2 Dec 2026):**

- The Windows version of Fortnite is available on Linux through **Proton**, in **beta**.
- It is installed with the **new Epic Games Launcher** (Preview), which already has a native Linux build.
- EAC Linux v2 **does not install a kernel module**. It uses Secure Boot, TPM 2.0, IOMMU, kernel lockdown, kexec disabled, BPF LSM, an anti-cheat systemd service, and its own eBPF logic.
- The anti-cheat service **only runs while the protected game is open**.
- **Steam Deck / Steam Machine are not supported** in the beta: they do not meet the Secure Boot requirements that EAC v2 demands.
- **Tournaments are not supported** on Linux yet.
- Epic successfully tested **Bazzite, CachyOS, Fedora, Omarchy, and Ubuntu**. The EAC setup guide also includes **Debian**.

**What this means for Arch:**

- Arch Linux **does not appear** in the list of distros tested by Epic.
- Arch's official kernel (`linux`) **is not signed by a CA that EAC recognizes**. Signing it with your own keys **does not help**: EAC requires "well-known" keys; self-generated keys/MOKs do not pass the filter.
- The only known technical route without changing distro is to use the **CachyOS EAC kernel** (`linux-cachyos-eac`), its **signed systemd-boot**, and its **`CachyOS EAC CA` CA**, keeping your normal GRUB. It is an **Arch + CachyOS packages hybrid**: unofficial and not publicly confirmed on pure Arch.
- If you want the route with real support, install **CachyOS** (or Bazzite/Fedora/Ubuntu) instead of fighting Arch.

**State of the test system (audit of 2026-12-02):**

| Requirement | Current state | Missing |
|---|---|---|
| UEFI | Yes (`efivarfs`) | — |
| Secure Boot | **Disabled** | Enable and enroll keys |
| Setup Mode | **Disabled** | Enter Setup Mode to enroll keys |
| Own MOKs | **Not audited** (`mokutil` not installed) | Check `mokutil --list-enrolled`; EAC requires all MOKs to be well-known |
| TPM 2.0 | **Yes** (`tpm0`, version 2) | Verify fTPM in BIOS |
| IOMMU | `amd_iommu=on`, IVRS present, but `iommu=pt` and groups in `identity` | Remove `iommu=pt`, add `iommu.passthrough=0` |
| Kernel signed by a known CA | **No**: `linux 7.3.6-arch1-1` | Install `linux-cachyos-eac` |
| Signed modules | `nvidia-open-dkms` (DKMS) | Install `linux-cachyos-eac-nvidia-open` |
| Lockdown | `[none]` | `lockdown=integrity` on the EAC entry |
| kexec | `0` | `sysctl.kernel.kexec_load_disabled=1` |
| BPF LSM | Active (`bpf`) | Add `integrity` and the exact order in `lsm=` |
| Measured boot | GRUB, `Measured OS: no` | Boot the EAC entry with signed systemd-boot |
| Boot manager | GRUB 2.12 at `/boot/EFI/BOOT/BOOTX64.EFI` | Create a separate "CachyOS EAC" UEFI entry |
| GPU | RTX 3070 (Ampere) | `linux-cachyos-eac-nvidia-open` |
| CPU | Ryzen 7 7700 (AMD-Vi/fTPM) | IOMMU in BIOS |
| ESP | `/boot`, 1 GB, ~615 MB free | Enough for kernel + initramfs |
| Launcher | Not installed; `fuse2` present | Install launcher |
| Space | ext4 root with ~192 GB free | Fortnite: 34.4 GB download / 37.1 GB write observed |

> **Audit conclusion:** the machine has TPM 2.0, hardware IOMMU, and BPF LSM, but **it does not have Secure Boot, a signed kernel, or the boot chain that EAC accepts**. A separate EAC boot entry must be built. Installing Fortnite is not enough.

---

## 2. What changed and what it means

### 2.1. Timeline

| Date | Event | Source |
|---|---|---|
| 14 Oct 2026 | Epic announces EAC Linux v2; Fortnite will be the first pilot; no release date | [Epic Online Services](https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2) |
| 22 Nov 2026 | CachyOS publishes `linux-cachyos-eac`, `eac-setup`, `eac-status`, signed systemd-boot, and NVIDIA/ZFS/r8125 modules | [CachyOS release](https://cachyos.org/blog/2611-november-release/) |
| 30 Nov 2026 | Launcher 0.124 fixes the Wayland crash "Error 71" | [Release notes](https://launcher.epicgames.com/release-notes) |
| 2 Dec 2026 | Fortnite Linux beta; Epic names Bazzite, CachyOS, Fedora, Omarchy, and Ubuntu as tested | [Epic](https://onlineservices.epicgames.com/news/eac-linux-v2-brings-fortnite-to-linux-in-beta) |

### 2.2. What EAC Linux v2 is (and is not)

- It is **not** a kernel driver or a `.ko` module. It is a set of boot-integrity checks + a systemd service + eBPF programs.
- It **does** require the firmware to boot a signed chain: bootloader and kernel with signatures from a CA that Epic recognizes.
- It **does** require TPM 2.0 and measured boot: the firmware/boot manager must measure the components into the TPM PCRs.
- It **does** require IOMMU enabled and **without passthrough**; it blocks DMA from cheat hardware.
- It **does** require `lockdown=integrity`, `kexec` disabled, and **BPF LSM** active.
- You must **not** use self-generated Secure Boot keys as the only chain: EAC rejects them. Epic's FAQ allows your own keys for *other* boot entries, but **all MOKs must be well-known** and the chain where the game runs must verify against an accepted CA.

> **Inference:** EAC validates the boot chain and the keys, not the distro name. That is why an Arch with kernel and bootloader signed by CachyOS *could* pass. There is no public confirmation from Epic or CachyOS for "pure Arch + CachyOS packages"; treat it as experimental.

---

## 3. Hard requirements of EAC Linux v2

The eight official requirements, summarized:

| # | Requirement | What EAC checks | On the test system |
|---|---|---|---|
| 1 | **Signed kernel and modules** | Kernel signed by a well-known CA; out-of-tree modules (NVIDIA) signed by an organization with a well-known CA | Missing EAC kernel and EAC modules |
| 2 | **TPM 2.0** | TPM present and enabled in BIOS | OK (`tpm0`, v2) |
| 3 | **Secure Boot** | Secure Boot active; only well-known keys in the chain | Missing |
| 4 | **Measured boot** | The bootloader measures kernel/initramfs into PCRs; there is an event log | Missing (GRUB does not measure the OS here) |
| 5 | **IOMMU** | IOMMU active and without passthrough; DMA groups, not `identity` | Missing: remove `iommu=pt` |
| 6 | **Kernel lockdown integrity** | Explicit `lockdown=integrity` | Missing |
| 7 | **Kexec disabled** | `kernel.kexec_load_disabled=1` at boot | Missing |
| 8 | **BPF LSM** | BPF LSM loaded and active | `bpf` active; missing the exact `lsm=` with `integrity` |

**Requirements and parameters: what Epic asks for and what CachyOS adds**

Epic/easy.ac requires Secure Boot, TPM 2.0, and IOMMU active, distro-managed keys (not self-signed), and, depending on the distro, these boot parameters:

- Base (Bazzite/Fedora/Debian/Ubuntu 26.10+): `lockdown=integrity iommu.passthrough=0 intel_iommu=on sysctl.kernel.kexec_load_disabled=1`
- Ubuntu 26.04 or earlier: adds `lsm=landlock,lockdown,yama,integrity,apparmor,bpf`
- On AMD, `intel_iommu=on` does not apply; the AMD IOMMU is usually on by default (you can add `amd_iommu=on` if your motherboard/boot needs it) and CachyOS uses its own `lsm=landlock,lockdown,yama,integrity,bpf`
- CachyOS also adds `module.sig_enforce=1` to enforce module signatures on its EAC kernel ([CachyOS guide](https://wiki.cachyos.org/configuration/easy_anti_cheat/)). **This last part is from CachyOS, not from the easy.ac guide**; Epic requires the requirement (signed modules), but does not dictate that specific parameter. Do not copy Ubuntu's `lsm=` on Arch: on Arch/CachyOS the order and the LSMs are different.

> The `sysctl.*=` parameter belongs to the **kernel**, not to systemd: the kernel applies the sysctl right before launching `init` ([kernel documentation](https://docs.kernel.org/admin-guide/kernel-parameters.html)). That is why `sysctl.kernel.kexec_load_disabled=1` works on the command line and leaves `/proc/sys/kernel/kexec_load_disabled` at `1`.

---

## 4. Which distros are tested (and which are not)

| Distro | Status as of 2 Dec 2026 | Note |
|---|---|---|
| **CachyOS** | Tested by Epic | Its own EAC kernel, signed systemd-boot, `eac-setup`/`eac-status`; the best-documented route |
| **Bazzite** | Tested by Epic | Universal Blue; setup with `rpm-ostree kargs` |
| **Fedora** | Tested by Epic | Setup with `grubby`; GRUB |
| **Ubuntu** | Tested by Epic | Canonical Secure Boot; setup with a GRUB drop-in |
| **Omarchy** | Tested by Epic | Arch + Hyprland; **its manual still says to disable Secure Boot** and there is no clear public recipe for EAC v2; do not use it as a tutorial |
| **Debian** | EAC guide, not in Epic's "tested" list | Setup with a GRUB drop-in |
| **Arch Linux** | **Not tested / unofficial** | Kernel not signed by a recognized CA; hybrid route with CachyOS packages |
| **Steam Deck / SteamOS** | **Not supported** | Epic says Secure Boot is missing; "the ball is in Valve's court" |
| **Linux Mint, Silverblue, Bluefin, Aurora, openSUSE** | No confirmation from Epic | Having a recognized CA does not mean Fortnite has been tested |

> **Contradiction / inference:** Epic names CachyOS as tested and CachyOS says its kernel is signed with a key that Epic trusts. But Epic **has not published** the full key list or an entry naming the CachyOS CA; the public list in the 14 October post does not enumerate it. Therefore, acceptance of the CachyOS CA **is inferred** from the fact that Epic tested CachyOS; it is not publicly verified. `eac-status` only validates the local chain; it does not prove that EAC accepts the CA. If EAC rejects it, Route B fails and the safe option is official CachyOS.

---

## 5. State of the test system

A read-only audit performed on **2026-12-02**. The system was not modified.

```text
Kernel:          7.3.6-arch1-1 (official Arch, no well-known CA signature)
Bootloader:      GRUB 2.12; UEFI entry "UEFI OS" -> /boot/EFI/BOOT/BOOTX64.EFI
Firmware:        UEFI, Secure Boot disabled, Setup Mode disabled
TPM:             tpm0, version 2
IOMMU:           IVRS present; cmdline "amd_iommu=on iommu=pt";
                 all iommu_groups in "identity"
Lockdown:        [none]
LSM:             capability,landlock,lockdown,yama,bpf
kexec:           kernel.kexec_load_disabled = 0
Kernel config:   CONFIG_BPF_LSM=y, CONFIG_SECURITY_LOCKDOWN_LSM=y,
                 CONFIG_INTEGRITY=y, CONFIG_AMD_IOMMU=y,
                 CONFIG_MODULE_SIG=y (does not enforce signatures)
GPU:             NVIDIA GA104 [RTX 3070], nvidia-open-dkms 620.73.04 driver
CPU:             AMD Ryzen 7 7700
ESP:             /dev/nvme0n1p1, FAT32, mounted at /boot, ~615 MB free
Root:            ext4, no LUKS detected
Packages:        fuse2 2.9.9-6, systemd 262.2-1, nvidia-utils 620.73.04-1
```

**Technical reading:**

1. **TPM and hardware IOMMU are present**, but the IOMMU is in passthrough mode (`iommu=pt`); EAC requires `iommu.passthrough=0` and DMA groups.
2. **Secure Boot is off and the firmware is in user mode**, not in Setup Mode. To enroll keys you must clear/enter Setup Mode from the BIOS.
3. **The Arch kernel does not work** for EAC. Do not try to sign it with `sbctl` and expect it to pass: your own CA is not well-known.
4. **NVIDIA via DKMS will not load** on the EAC kernel (`module.sig_enforce=1` and DKMS modules without a kernel signature). You must use the `linux-cachyos-eac-nvidia-open` package.
5. **GRUB can stay as the normal boot**; the EAC entry uses a separate signed systemd-boot. There is no need to convert the whole system to systemd-boot.
6. **No LUKS was detected on the root** of the test system, which reduces the risk of losing data access when changing keys. A possible Windows/BitLocker partition was not audited: if one exists, have the recovery key. Even so, keep a recovery USB and a copy of important data on hand.

---

## 6. Possible routes on Arch

The central idea: **normal boot and EAC boot are two separate paths**. The firmware can boot GRUB by default and, only to play, boot once into the CachyOS-signed systemd-boot with the EAC kernel.

```mermaid
flowchart TD
  FW["UEFI firmware<br/>Secure Boot + TPM 2.0"] -->|normal BootOrder| GRUB["GRUB signed with your key"]
  GRUB --> NORMAL["Normal Arch<br/>linux 7.3.x + DKMS"]
  FW -->|BootNext once| SB["systemd-boot signed by CachyOS"]
  SB --> EACK["linux-cachyos-eac<br/>+ EAC initramfs"]
  EACK --> SVC["Easy Anti-Cheat v2 service"]
  SVC --> GAME["Fortnite (Windows build)<br/>+ Proton/GE-Proton"]
```

### Route A — Official CachyOS (the safest)

Install **CachyOS** (Arch-based) and use its supported flow:

```bash
sudo eac-setup
# choose Setup Mode / enroll keys when prompted
sudo eac-setup boot
sudo eac-status
```

Advantages: Epic tested it; `eac-setup` handles systemd-boot/Limine/rEFInd/GRUB; coordinated packages and kernels. Disadvantage: it is not "pure Arch"; you change distro or add a dual installation. On CachyOS, **GRUB is still experimental**; the best-documented routes are systemd-boot, Limine, and rEFInd.

### Route B — Pure Arch + CachyOS EAC kernel (this tutorial)

You keep Arch and GRUB, but install:

- `linux-cachyos-eac` (CachyOS-signed kernel)
- `linux-cachyos-eac-nvidia-open` (signed NVIDIA modules for that kernel)
- `systemd-boot-cachyos-signed` (CachyOS-signed bootloader)
- `cachyos-eac-signing-key` (CachyOS EAC CA for the Secure Boot `db`)

You create a separate "CachyOS EAC" UEFI entry. Normal boot remains GRUB. It is **unofficial**, but it is the only known way to keep Arch and satisfy the signed chain. **There is no public confirmation for pure Arch, nor that EAC accepts the CachyOS CA**: `eac-status` only checks the local chain; if it passes but the game rejects it, the problem may be EAC's acceptance of the CA.

### Route C — Omarchy (tested by Epic, but no public recipe)

Omarchy is Arch + Hyprland and Epic names it among the tested distros. But as of 2 Dec 2026:

- The Omarchy manual still says: "You must turn off Secure Boot and/or TPM in the BIOS".
- The systemd-boot/Secure Boot work was merged on 25 Nov 2026, but it was not enabled by default.
- An independent report from 2 Dec 2026 on Omarchy (linux-omarchy 7.2.15-4, Limine, LUKS) shows that the launcher installs the `easyanticheat_eos` service, but Fortnite fails with **"This game requires Secure Boot to be enabled"**. The report itself concludes that Secure Boot alone is not enough: you need a CA accepted by Epic, and self-signed `sbctl` keys are rejected; CachyOS solves this with its signed kernel and its systemd-boot.
- There is no complete public guide for "Omarchy + EAC v2 + Fortnite" equivalent to CachyOS's.

**Do not use Omarchy as a recipe for a clean Arch.** If you already use Omarchy, wait for its official guide or use the CachyOS route. The fact that Epic names it "tested" does not mean a standard installation with Secure Boot off works.

### What does NOT work

- Signing the Arch kernel with `sbctl` and your own keys: EAC does not accept that CA.
- Enabling Secure Boot without a well-known CA: EAC shows an error, the game does not start.
- Booting `linux-cachyos-eac` from the GRUB/Limine menu: it does not pass verification/measurement; you must boot the "CachyOS EAC" UEFI entry.
- Using DKMS (NVIDIA, VirtualBox, ZFS, r8125) on the EAC entry: they do not load.
- Steam Deck: not supported; do not force Secure Boot changes on the Deck.
- Anti-cheat bypasses: no; besides violating the terms, the goal of this document is a legitimate configuration.

---

## 7. Tutorial: Arch + CachyOS EAC kernel

> **Prerequisites:** Arch x86_64 on UEFI, TPM 2.0, hardware IOMMU, Secure Boot capable, **ESP mounted at `/boot`** (systemd-boot only reads kernels/initramfs from the ESP; if your ESP is at `/boot/efi`, this route does not work as-is: copy the kernel and initramfs to the ESP or use CachyOS's GRUB pattern), GRUB as normal boot. This guide was written for the audited machine (Ryzen 7700 + RTX 3070 + GRUB + ESP at `/boot`). If you use LUKS, adapt the steps.

### Step 0 — Backup and recovery plan

1. Copy your important data.
2. Have an **Arch live USB** and know how to enter the BIOS/UEFI.
3. If you have Windows/BitLocker or LUKS with TPM, have the **recovery key/passphrase**. Changing Secure Boot keys changes what the TPM measures and may trigger recovery.
4. Do not do this on a production machine without a maintenance window.

### Step 1 — Initial diagnosis

```bash
uname -r
cat /proc/cmdline
bootctl status
cat /sys/kernel/security/lockdown
cat /sys/kernel/security/lsm
cat /proc/sys/kernel/kexec_load_disabled
cat /sys/class/tpm/tpm0/tpm_version_major
ls /sys/firmware/acpi/tables/IVRS /sys/firmware/acpi/tables/DMAR 2>/dev/null
for f in /sys/kernel/iommu_groups/*/type; do printf '%s: ' "$f"; cat "$f"; done | head
```

Expected before starting (test system): TPM 2, IVRS, `lockdown [none]`, `kexec 0`, IOMMU groups `identity` due to `iommu=pt`. **It does not matter that it still fails**: this is the baseline.

### Step 2 — Firmware: TPM, IOMMU, UEFI, and Setup Mode

Enter the BIOS:

```bash
systemctl reboot --firmware-setup
```

Enable/verify:

- **UEFI** (not CSM/legacy).
- **Fast Boot** disabled (recommended so the firmware shows and saves key changes).
- **TPM 2.0** / AMD fTPM (on AMD it is usually called "AMD fTPM switch" or "Firmware TPM").
- **IOMMU** / AMD-Vi (on AMD: "IOMMU"; on Intel: "VT-d").
- **Secure Boot**: first **disabled**.
- **Setup Mode**: you need the firmware to be in Setup Mode to enroll keys. On many motherboards: "Clear Secure Boot keys", "Delete all Secure Boot variables", or "Restore Factory Keys" and then delete the PK. Names vary by vendor.
- Save and reboot.

Verify:

```bash
sudo pacman -S --needed sbctl sbsigntools tpm2-tools efibootmgr
sudo sbctl status
```

It must say `Setup Mode: Enabled` and `Secure Boot: Disabled`. If it still says `Setup Mode: Disabled`, go back to the BIOS and clear the keys; on some motherboards you must set an administrator password to enable the option.

> **Risk:** if you get the keys wrong you can leave the machine unable to boot. Have the live USB and your motherboard manual. ASUS/MSI have different menus and policies; the CachyOS guide documents specific cases.

### Step 3 — Add the CachyOS repository (EAC packages only)

> **Warning:** mixing CachyOS repositories with Arch is not supported by Arch or by CachyOS. The packages are built for Arch and the current versions match, but an update can break dependencies. If you do not accept this risk, use Route A (CachyOS). Before adding the repo, update Arch with `sudo pacman -Syu`; afterward, always do full upgrades (`pacman -Syu`), not `pacman -Sy` followed by `pacman -S` (partial upgrade).

Import the CachyOS key (the same one its keyring uses):

```bash
sudo pacman-key --init
sudo pacman-key --recv-keys 882DCFE48E2051D48E2562ABF3B607488DB35A47 \
  --keyserver hkps://keyserver.ubuntu.com
sudo pacman-key --lsign-key 882DCFE48E2051D48E2562ABF3B607488DB35A47
```

Add the repo **after** the official repos in `/etc/pacman.conf`:

```ini
[cachyos]
SigLevel = PackageRequired
Server = https://mirror.cachyos.org/repo/$arch/$repo
```

Update the system and install the tools and the EAC packages:

```bash
# Check that the versions match CachyOS's exact dependencies.
# As of this writing: systemd 262.2-1 and nvidia-utils 620.73.04-1.
pacman -Q systemd nvidia-utils

# Only if the versions match the ones above:
sudo pacman -Syu
sudo pacman -S --needed sbctl sbsigntools tpm2-tools efibootmgr
sudo pacman -S --needed \
  cachyos-eac-signing-key \
  linux-cachyos-eac \
  linux-cachyos-eac-nvidia-open \
  systemd-boot-cachyos-signed
```

> If `systemd` or `nvidia-utils` no longer match, **do not force** the installation: wait for CachyOS to rebuild its packages or use the normal kernel in the meantime. A `pacman -Syu` can bump those dependencies and leave `systemd-boot-cachyos-signed` or the EAC NVIDIA module without a compatible version.

> **Do not install `linux-cachyos-eac-headers`.** The CachyOS guide forbids it for this setup: DKMS modules must not be built for the EAC kernel. The EAC NVIDIA package already ships the signed modules.

Verify the CA you are going to enroll:

```bash
openssl x509 -in /usr/share/cachyos-eac/cachyos-eac-ca.crt \
  -noout -subject -dates -fingerprint -sha256
```

As of the date of this document: `CN=CachyOS EAC CA`, valid until 2056, SHA-256 `2D:EC:B6:43:0E:3A:D1:22:1A:4E:6F:D3:20:00:29:7F:13:BE:51:DC:76:AB:76:F4:1F:26:FE:44:C5:E8:36:AD`. If the fingerprint does not match, do not continue.

Verify versions and files:

```bash
pacman -Q linux-cachyos-eac linux-cachyos-eac-nvidia-open \
  systemd-boot-cachyos-signed cachyos-eac-signing-key \
  nvidia-utils systemd
ls -l /boot/vmlinuz-linux-cachyos-eac /boot/initramfs-linux-cachyos-eac.img
```

If the kernel/initramfs does not exist:

```bash
sudo mkinitcpio -P
```

> As of the date of this document, CachyOS publishes `linux-cachyos-eac 7.3.5-2`, `linux-cachyos-eac-nvidia-open 7.3.5-2` (depends on `nvidia-utils=620.73.04`), `systemd-boot-cachyos-signed 262.2_1-1` (depends on `systemd=262.2-1`), and `cachyos-eac-signing-key 1-2`. The test system has exactly `nvidia-utils 620.73.04-1` and `systemd 262.2-1`, which is why they match. If Arch updates `systemd` or `nvidia-utils` before CachyOS rebuilds, pacman may block the installation; do not force incompatible versions.

### Step 4 — Enroll keys and sign normal boot

Before creating keys, check whether you have **your own MOKs** (typical if you used DKMS/NVIDIA/ZFS/VirtualBox). Epic requires that **all MOKs be well-known**; a self-signed MOK can make EAC reject the system even if the main chain uses CachyOS.

```bash
sudo pacman -S --needed mokutil
mokutil --list-enrolled
```

If keys appear that are not from Canonical/Fedora/Universal Blue/Debian/openSUSE/SUSE/Rocky/AlmaLinux/Microsoft/CachyOS, remove them before continuing:

```bash
# Example: export the key to a .der and delete it; MokManager will ask for confirmation on reboot.
sudo mokutil --export
sudo mokutil --delete "<file.der>"
```

> Advanced alternative: move those own keys to `db` (not to MOK) if you need to sign modules for normal boot. Epic's FAQ allows your own keys in `db` for other entries, but **not** as MOKs. If you are unsure, do not touch MOKs and use the EAC entry only after verifying with `eac-status`.

Create your keys and enroll **your key + Microsoft + the CachyOS CA**:

```bash
sudo sbctl create-keys
sudo sbctl enroll-keys --microsoft --firmware-builtin --custom
```

If it fails with `could not enroll built-in firmware keys`, repeat without `--firmware-builtin`:

```bash
sudo sbctl enroll-keys --microsoft --custom
```

On some motherboards (MSI/ASUS) the `--firmware-builtin` option duplicates entries and causes "Secure Boot Violation"; the CachyOS guide recommends `--microsoft --custom` as the last command in those cases. If you already used Secure Boot with `sbctl`, instead of creating keys from scratch:

```bash
sudo sbctl enroll-keys --append --partial db --custom --ignore-immutable
```

Verify that the CA is in `db`:

```bash
sudo sbctl list-enrolled-keys | grep -i 'CachyOS EAC CA'
```

Sign normal boot (GRUB) and the Arch kernel so the machine can still boot with Secure Boot enabled:

```bash
sudo sbctl sign -s /boot/EFI/BOOT/BOOTX64.EFI
sudo sbctl sign -s /boot/vmlinuz-linux
```

If your GRUB is at another path (`/boot/EFI/grub/grubx64.efi`, etc.), sign it too:

```bash
sudo find /boot/EFI -name 'grubx64.efi' -exec sudo sbctl sign -s {} \;
```

**Do not sign the EAC kernel or the CachyOS systemd-boot with `sbctl`.** If they are already in the `sbctl` database, remove them and reinstall the packages to restore the CachyOS signatures:

```bash
sudo sbctl list-files
# if /boot/vmlinuz-linux-cachyos-eac or .../systemd-bootx64.efi appears:
sudo sbctl remove-file /boot/vmlinuz-linux-cachyos-eac
sudo sbctl remove-file /usr/lib/systemd/boot/efi/systemd-bootx64.efi
sudo pacman -S linux-cachyos-eac systemd-boot-cachyos-signed
```

Check the CachyOS signatures:

```bash
sudo sbverify --list /boot/vmlinuz-linux-cachyos-eac
sudo sbverify --cert /usr/share/cachyos-eac/cachyos-eac-ca.crt \
  /boot/vmlinuz-linux-cachyos-eac
```

There must be **a single signature**, from `CachyOS EAC CA`, and `Signature verification OK`. `sbctl verify` may say it is not signed with *your* key; that is normal: it is signed by CachyOS and **you must not re-sign it**.

### Step 5 — Install the signed systemd-boot as a separate entry

Copy the signed binary to its own directory on the ESP:

```bash
ESP="$(bootctl --print-esp-path)"       # on the test system: /boot
sudo install -Dm644 \
  /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed \
  "$ESP/EFI/cachyos-eac/systemd-bootx64.efi"
```

> If `bootctl --print-esp-path` does not return `/boot`, **do not follow this route as-is**: systemd-boot cannot read `/boot/vmlinuz-*` if `/boot` is not the ESP. Copy the kernel/initramfs to the ESP and adjust the entry paths, or use CachyOS's GRUB pattern (`eac-setup` experimental) on a CachyOS installation.

Create the "CachyOS EAC" UEFI entry without changing the boot order:

```bash
ESP_DEV="$(findmnt -no SOURCE "$ESP")"
ESP_DISK="/dev/$(lsblk -no PKNAME "$ESP_DEV")"
ESP_PART="$(cat "/sys/class/block/$(basename "$ESP_DEV")/partition")"

sudo efibootmgr --create-only \
  --disk "$ESP_DISK" --part "$ESP_PART" \
  --label "CachyOS EAC" \
  --loader '\EFI\cachyos-eac\systemd-bootx64.efi'
```

Verify:

```bash
efibootmgr | grep -E 'BootOrder|CachyOS EAC'
```

`BootOrder` must still start with your normal entry (GRUB/UEFI OS). "CachyOS EAC" remains as a secondary entry; it will be used with `BootNext`.

> The `systemd-boot-cachyos-signed` package ships a pacman hook that automatically updates `$ESP/EFI/cachyos-eac/systemd-bootx64.efi` as long as that directory exists. Do not run `bootctl install`: you would change the default bootloader and could overwrite the normal entry.

### Step 6 — Create the EAC entry and its command line

The EAC entry must boot the `linux-cachyos-eac` kernel from the ESP, with its own initramfs and the EAC parameters. The test system has the ESP at `/boot`, so systemd-boot can read `/vmlinuz-linux-cachyos-eac` directly.

Generate a command line from the current one, removing what gets in the way and adding what is mandatory:

```bash
EAC_OPTS="$(
  tr ' ' '\n' < /proc/cmdline \
    | grep -vE '^(BOOT_IMAGE|initrd)=|^iommu=pt$|^gpu_unlock\.targets=all$|^(lockdown|lsm|iommu\.passthrough|amd_iommu|intel_iommu|module\.sig_enforce|sysctl\.kernel\.kexec_load_disabled)=' \
    | tr '\n' ' '
)"
EAC_OPTS+="lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0"
if grep -qm1 '^vendor_id.*GenuineIntel' /proc/cpuinfo; then
  EAC_OPTS+=" intel_iommu=on"
else
  EAC_OPTS+=" amd_iommu=on"
fi
EAC_OPTS+=" module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1"

echo "$EAC_OPTS"
```

Check that `root=`, `rw`, and the EAC parameters appear. If your `root=` is btrfs/LUKS, do not remove the necessary parameters (`rootflags=`, `rd.luks.*`, etc.). **Do not include `iommu=pt`**: it leaves `identity` groups and EAC fails. **Do not include `gpu_unlock.targets=all`** unless you know exactly why you need it; it is not necessary for Fortnite.

Create the entry:

```bash
sudo install -Dm644 /dev/stdin "$ESP/loader/entries/cachyos-eac.conf" <<EOF
title   CachyOS (EAC)
linux   /vmlinuz-linux-cachyos-eac
initrd  /initramfs-linux-cachyos-eac.img
options $EAC_OPTS
EOF
```

Since this systemd-boot is only used for EAC, make it boot that entry without a menu:

```bash
printf 'default cachyos-eac.conf\ntimeout 0\n' \
  | sudo install -Dm644 /dev/stdin "$ESP/loader/loader.conf"
```

> If you want to see the systemd-boot menu, hold down the space bar while booting.

Expected content (example; yours will have your UUID and flags):

```ini
title   CachyOS (EAC)
linux   /vmlinuz-linux-cachyos-eac
initrd  /initramfs-linux-cachyos-eac.img
options root=UUID=<your-uuid> rw zswap.enabled=0 rootfstype=ext4 loglevel=3 quiet mem_encrypt=on kvm_amd.sev=1 splash acpi_enforce_resources=lax nvidia-drm.modeset=1 nvidia_drm.fbdev=1 lockdown=integrity lsm=landlock,lockdown,yama,integrity,bpf iommu.passthrough=0 amd_iommu=on module.sig_enforce=1 sysctl.kernel.kexec_load_disabled=1
```

> **Important:** the `options` line must remain on **a single logical line**, without `\` or line breaks. Verify with `cat "$ESP/loader/entries/cachyos-eac.conf"`.

### Step 7 — Enable Secure Boot and boot the EAC entry

1. Reboot into the BIOS and **enable Secure Boot**.
2. Save and re-enter.
3. Boot the "CachyOS EAC" entry once:

```bash
EAC_BOOTNUM="$(efibootmgr | sed -n 's/^Boot\([0-9A-F]\{4\}\)\*\? CachyOS EAC.*/\1/p')"
echo "BootNext=$EAC_BOOTNUM"
sudo efibootmgr --bootnext "$EAC_BOOTNUM"
sudo systemctl reboot
```

You can also choose "CachyOS EAC" from the firmware boot menu. **Do not** boot the `linux-cachyos-eac` kernel from the GRUB menu: it does not pass verification/measurement. If something fails and it does not boot, enter the BIOS, temporarily disable Secure Boot, and fix it.

### Step 8 — Verify with `eac-status`

`eac-status` is CachyOS's verifier. To avoid installing all of `cachyos-settings` on Arch, extract only the script from the package (or install the package if you accept its configs):

```bash
cd /tmp
curl -fLO "https://mirror.cachyos.org/repo/x86_64/cachyos/cachyos-settings-1:1.4.6-1-any.pkg.tar.zst"
bsdtar -xOf cachyos-settings-1:1.4.6-1-any.pkg.tar.zst usr/bin/eac-status \
  | sudo tee /usr/local/bin/eac-status >/dev/null
sudo chmod 755 /usr/local/bin/eac-status
```

> If the package version changed, check the current name in the repo:
> `curl -s https://mirror.cachyos.org/repo/x86_64/cachyos/cachyos.db | tar -tf - | grep cachyos-settings`.
> Alternative: install `cachyos-settings` in full from the CachyOS repo; on Arch it can overwrite configurations (sysctl, udev, zram, oomd, limits). That is why extracting only the script is recommended.

With the EAC entry booted:

```bash
uname -r
sudo eac-status
```

Expected:

```text
[ OK ] Secure Boot is enabled
[ OK ] Setup Mode is disabled
[ OK ] TPM 2.0 found
[ OK ] SHA-256 PCR bank is active
[ OK ] CachyOS EAC CA is enrolled
[ OK ] /boot/vmlinuz-linux-cachyos-eac is signed by CachyOS
[ OK ] /boot/EFI/cachyos-eac/systemd-bootx64.efi is signed by CachyOS
[ OK ] lockdown=integrity
[ OK ] lsm=landlock,lockdown,yama,integrity,bpf
[ OK ] iommu.passthrough=0
[ OK ] module.sig_enforce=1
[ OK ] sysctl.kernel.kexec_load_disabled=1
[ OK ] Lockdown is in integrity mode
[ OK ] BPF LSM is active
[ OK ] Module signatures are enforced
[ OK ] kexec is disabled
[ OK ] BTF is available
[ OK ] The kernel does not load ACPI tables from the initramfs
[ OK ] IOMMU is enabled
[ OK ] Boot was verified by CachyOS EAC CA
All checks passed. This boot meets the requirements of Easy Anti-Cheat Linux v2.
```

> The output above is from `cachyos-settings 1.4.6` on the test system (AMD + NVIDIA). On an Intel CPU the line `[ OK ] intel_iommu=on` will also appear. On AMD it is neither required nor shown; the IOMMU check is performed anyway.

> **`eac-status` is not a guarantee:** it checks your system, but it does not prove that EAC accepts the CachyOS CA or that the game will start. It is a necessary condition, not a sufficient one. The CachyOS wiki itself says: "Whether a game starts is still up to Easy Anti-Cheat and the game". If EAC rejects the CA, Route B does not work.

On the test system the `[WARN] IOMMU is bypassed by the AMD GPU` should **not** appear because the GPU is NVIDIA. If it does appear, EAC may or may not accept it; the guide marks it as a warning. A `[FAIL] IOMMU is bypassed by <devices>` is a real blocker: check BIOS/IOMMU/ACS and try a newer kernel.

If `eac-status` is not available, verify manually:

```bash
uname -r                                  # must end in -cachyos-eac
grep -E 'lockdown=integrity|lsm=landlock,lockdown,yama,integrity,bpf|iommu.passthrough=0|module.sig_enforce=1|sysctl.kernel.kexec_load_disabled=1' /proc/cmdline
cat /sys/kernel/security/lockdown          # [integrity]
cat /sys/kernel/security/lsm               # must include bpf
cat /sys/module/module/parameters/sig_enforce   # Y
cat /proc/sys/kernel/kexec_load_disabled   # 1
for f in /sys/kernel/iommu_groups/*/type; do cat "$f"; done | sort | uniq -c
sudo sbverify --cert /usr/share/cachyos-eac/cachyos-eac-ca.crt /boot/vmlinuz-linux-cachyos-eac
```

### Step 9 — Return to normal boot

`BootNext` is single-use. When you reboot after playing, the firmware returns to `BootOrder` and boots normal GRUB/Arch. If your motherboard ignores `BootNext`, choose "CachyOS EAC" only when you are going to play.

To return to the normal entry manually:

```bash
sudo efibootmgr --delete-bootnext
sudo systemctl reboot
```

---

## 8. Installing the Epic Games Launcher and Fortnite

> **Current path:** this repository installs **Heroic Games Launcher** with `proton-cachyos-slr` (`scripts/fortnite-gaming.sh`; step-by-step in [`runbook.md`](runbook.md)). The AUR Epic Games Launcher instructions below are kept as an alternative.

### 8.1. Launcher requirements

From the official FAQ:

- Linux: **Ubuntu 22.04 LTS or later / Debian 12 or later** (`.deb`), **Fedora 43 or later** (AppImage). Other distros "may work" but are **not tested or supported**.
- 64-bit x86-64, 2 GHz dual-core, 4 GB RAM, 2 GB free for the launcher; Internet connection.
- The launcher is native, but Windows games use a compatibility layer (Proton). In practice it downloads **GE-Proton** (`GE-Proton10-34` was observed) the first time you launch a Windows game.

Arch is not on the official list. The AUR package `epic-games-launcher-bin` packages the official `.deb` and works on Arch; it is the most integrated way. The official AppImage is the alternative.

### 8.2. Option A — AUR (recommended on Arch)

```bash
yay -S epic-games-launcher-bin
epic-games-launcher
```

If you do not use `yay`:

```bash
git clone https://aur.archlinux.org/epic-games-launcher-bin.git
cd epic-games-launcher-bin
makepkg -si
```

> As of 2 Dec 2026 the AUR packages `0.125.0`; Epic published `0.126.0` that same day. If the AUR lags behind, update or use the official AppImage. The launcher can self-update; the AUR package disables self-update (`EGL_DISABLE_SELF_UPDATE=1`), so updates arrive through the AUR.

### 8.3. Option B — Official AppImage

```bash
mkdir -p ~/Applications
curl -fL -o ~/Applications/EpicGamesLauncher-x86_64.AppImage \
  "https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncher-x86_64.AppImage"
chmod +x ~/Applications/EpicGamesLauncher-x86_64.AppImage
~/Applications/EpicGamesLauncher-x86_64.AppImage
```

It needs FUSE 2. On Arch:

```bash
sudo pacman -S --needed fuse2
```

If the AppImage does not mount:

```bash
~/Applications/EpicGamesLauncher-x86_64.AppImage --appimage-extract-and-run
```

### 8.4. Install Fortnite

1. Open the launcher and sign in (the flow opens the browser; `xdg-utils` helps).
2. Library → Fortnite → Install.
3. The download observed on an Arch user was **34.4 GB** with **37.1 GB written**. Keep ~50 GB free.
4. On the first Windows game, the launcher offers a one-time compatibility setup (~493 MB) and downloads GE-Proton. Accept it.
5. When launching Fortnite for the first time, the launcher asks to **install the Easy Anti-Cheat service**. Accept it. The service is reported as `easyanticheat_eos` and is only active while the game runs; it is not a kernel module. You can check it with `systemctl status easyanticheat_eos` (the exact name may vary; use `systemctl list-units | grep -i easy`).
6. If the EAC dialog fails or does not appear, run the launcher from a terminal to see the error, check `journalctl` and the official EAC logs on Linux:
   ```bash
   ls -l ~/.cache/com.epicgames.easyanticheat/anticheatlauncher.log
   ls -l ~/.cache/com.epicgames.easyanticheat/*/*/loader.log 2>/dev/null
   journalctl --since "10 min ago" | grep -iE 'easy|eac|anticheat|fortnite' || true
   ```
   On Flatpak there is a specific helper (see [EAC Setup Steps](https://www.easy.ac/support/articles#linux-setup)).

### 8.5. Launch

- Make sure you are on the **CachyOS EAC** entry (`uname -r` ends in `-cachyos-eac`).
- Launch Fortnite from the launcher.
- If EAC shows "system not supported", run `sudo eac-status` and fix the first `[FAIL]`. It is almost always because you booted the wrong entry.
- If the game does not open on Wayland/Hyprland, try an X11 session or update the launcher (0.124 fixed the "Error 71" crash on Wayland). It is not an EAC problem if the launcher does not even open.

---

## 9. Verification and maintenance

### 9.1. Minimum verification before playing

```bash
uname -r
sudo eac-status
```

Everything must pass. If `eac-status` does not exist, use the manual block from Step 8.

### 9.2. After updating

- **EAC kernel**: the package updates `/boot/vmlinuz-linux-cachyos-eac` and the initramfs; the systemd-boot entry points to those files. Reboot and check again.
- **Signed systemd-boot**: the `systemd-boot-cachyos-signed` hook copies the updated binary to `EFI/cachyos-eac/` if the directory exists. Verify the signature with `sbverify`.
- **`sbctl`**: if you signed CachyOS files by mistake, `eac-status` will show "2 signatures" or "Boot was also verified by Database Key". Remove those files from the `sbctl` database and reinstall the CachyOS packages.
- **NVIDIA**: `linux-cachyos-eac-nvidia-open` must match `nvidia-utils`. If Arch bumps `nvidia-utils` and CachyOS has not rebuilt, do not force it; wait or use the normal kernel in the meantime.
- **systemd**: `systemd-boot-cachyos-signed` depends on an exact systemd version. A systemd update can block the upgrade until CachyOS rebuilds. Do not mix versions by force.
- **GRUB**: if `grub-install` rewrites `BOOTX64.EFI`, sign it again with `sbctl sign -s`; otherwise Secure Boot may prevent normal boot.
- **Cmdline**: if you change the normal command line (for example, you update NVIDIA or add a parameter), regenerate the EAC entry from `/proc/cmdline` and reboot. The EAC entry does not update itself.

### 9.3. Rolling back

1. Disable Secure Boot in the BIOS.
2. Optional: delete the "CachyOS EAC" UEFI entry with `sudo efibootmgr -b <num> -B` (the number goes in `-b`, not as an argument to `-B`).
3. Uninstall the CachyOS packages if you want:
   ```bash
   sudo pacman -Rns linux-cachyos-eac linux-cachyos-eac-nvidia-open \
     systemd-boot-cachyos-signed cachyos-eac-signing-key
   ```
4. Remove `[cachyos]` from `/etc/pacman.conf` and the key if you do not want them.
5. If you deleted the OEM keys, restore the factory keys in the BIOS or re-enroll the ones you need. **Do not delete keys without having a boot plan.**

---

## 10. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `Secure Boot is disabled` in `eac-status` | Secure Boot off in BIOS | Enable it; if it does not boot, sign GRUB/kernel with `sbctl` and check the entry |
| **Secure Boot Violation** when enabling Secure Boot | Duplicate/incorrect keys, or `--firmware-builtin` on a motherboard that does not support it | Go back to Setup Mode, clear keys, and re-enroll with `sudo sbctl enroll-keys --microsoft --custom`; verify that `CachyOS EAC CA` is in `db` |
| Black screen or no console when booting EAC | NVIDIA modules not loaded or missing video parameters | Check `linux-cachyos-eac-nvidia-open`; add `nvidia-drm.modeset=1 nvidia_drm.fbdev=1` to the EAC line; check `journalctl -b -1` from normal boot |
| Fortnite crashes at startup with overlays | EAC blocks software that injects into the process (overlays, monitors, automation) | Close MangoHud/overlays/RGB or monitoring software; update; do not run the game with debuggers |
| `Firmware is in Setup Mode` | Enrollment was not completed | Enroll keys and leave Setup Mode; `sbctl status` must say `Setup Mode: Disabled` |
| `CachyOS EAC CA is not enrolled` | `cachyos-eac-signing-key` is missing or was not enrolled | Install the package and repeat `sbctl enroll-keys --... --custom`; check `sbctl list-enrolled-keys` |
| EAC rejects the system even though `eac-status` passes | Self-signed MOKs are enrolled (DKMS, VirtualBox, ZFS, etc.) | `mokutil --list-enrolled`; remove the non-well-known MOKs or move them to `db`; reboot and verify |
| `has 2 signatures` / `Boot was also verified by Database Key` | `sbctl` signed the EAC kernel or the CachyOS systemd-boot | `sbctl remove-file` those paths; reinstall `linux-cachyos-eac` and `systemd-boot-cachyos-signed`; do not sign them again |
| `The EAC options are missing... wrong boot entry` | You booted the EAC kernel from GRUB/Limine or an entry without options | Boot the "CachyOS EAC" UEFI entry with `efibootmgr --bootnext`; do not use the GRUB menu |
| `kexec is not disabled` | `sysctl.kernel.kexec_load_disabled=1` is missing or you booted another entry | Add it to the EAC line; the kernel applies it before init; check `cat /proc/sys/kernel/kexec_load_disabled` = 1 |
| `Module signatures are not enforced` | `module.sig_enforce=1` is missing | Add it to the EAC line; do not put it on the normal kernel or you will break DKMS |
| `BPF LSM is not active` | `lsm=` does not include `bpf` | Use exactly `lsm=landlock,lockdown,yama,integrity,bpf` on the EAC entry |
| `IOMMU is disabled` / `IOMMU is in passthrough mode` | BIOS IOMMU off or `iommu=pt` | Enable AMD-Vi/IOMMU; remove `iommu=pt`; add `iommu.passthrough=0`; on AMD `amd_iommu=on` |
| `IOMMU is bypassed by 0000:...` (several AMD devices) | Chipset `identity` groups; kernel bug/limitation | Update to kernel 7.4+ if available; check BIOS/ACS; report to CachyOS. It is a real blocker if it is not the AMD GPU |
| `[WARN] IOMMU is bypassed by the AMD GPU` | Default kernel behavior with an AMD GPU | Warning, not fail; does not apply with NVIDIA. EAC may or may not accept it |
| `This EAC kernel loads ACPI tables from the initramfs` | Old EAC kernel with `CONFIG_ACPI_TABLE_UPGRADE=y` | `sudo pacman -Syu` / update `linux-cachyos-eac` |
| The NVIDIA module does not load under EAC | DKMS (`nvidia-open-dkms`) is not signed for the EAC kernel | Install `linux-cachyos-eac-nvidia-open`; do not install `linux-cachyos-eac-headers`; do not use DKMS on the EAC entry |
| The launcher does not open on Wayland | "Error 71" bug in old versions | Update the launcher to ≥0.124; try X11; check `ELECTRON_OZONE_PLATFORM_HINT`/flags only if you know what you are doing |
| The EAC dialog does not install the service | Missing polkit/permissions, or the launcher runs in a sandbox | Run the launcher from a terminal, check `journalctl`; install `polkit`; on Flatpak use the EAC helper |
| Fortnite says **"This game requires Secure Boot to be enabled"** | Secure Boot off, or a chain signed by an unaccepted CA (e.g. standard Omarchy) | Enable Secure Boot and boot the EAC entry with the CachyOS kernel/bootloader; `sudo eac-status`. On standard Omarchy there is no accepted CA: use the CachyOS route |
| Fortnite says "system not supported" | Wrong boot chain or a failing requirement | `sudo eac-status`; fix the `[FAIL]`; check `uname -r` and `/proc/cmdline` |
| `systemd-boot not installed in ESP` | Normal if you use GRUB; you did not run `bootctl install` | Not needed; the EAC entry uses the binary copied to `EFI/cachyos-eac/`. Do not run `bootctl install` if you want to keep GRUB |
| The "CachyOS EAC" entry disappeared | Firmware update/reset | Recreate it with `efibootmgr --create-only`; the systemd-boot hook only updates the file, not the UEFI entry |
| Fortnite uses too much space / the download fails | 34.4 GB download + 37.1 GB write; little space | Free ~50 GB; the launcher shows free space and write speed |

---

## 11. Risks, limits, and frequently asked questions

### Can I get banned for playing on Linux?

Epic says in its FAQ that, if you do not meet the requirements, **you will only see an error message**, not a ban. The beta may change. The normal rule still applies: do not use cheats, do not modify the game, do not share accounts. This document does not cover bypasses.

### Can I use my own Secure Boot keys?

You can use them for *other* boot entries, but **the chain where Fortnite runs must verify against a well-known CA**. Epic's FAQ: your own keys can be enrolled in `db` for other options, but **all MOKs must be well-known**; self-generated keys do not pass EAC's filter. Signing the Arch kernel with `sbctl` does not make it acceptable.

### Can I keep the OEM keys and add only the CachyOS CA?

Normally not. To add a CA to `db` you need control of the KEK/PK or to be in Setup Mode; you do not have the OEM private keys. In practice you must replace the keys with yours + Microsoft + CachyOS. If you do not want to touch the firmware keys, **there is no EAC v2 route on that machine**: use another machine, CachyOS/Windows, or wait for the distro to support the factory scheme.

### Why not just use the Arch kernel and Secure Boot?

Because the Arch kernel is not signed by Canonical/Fedora/Universal Blue/CachyOS/etc., and Arch has no CA in Epic's list. EAC does not validate "that Secure Boot exists"; it validates **who signed** and **how** the boot was measured.

### Does it work on Steam Deck?

Not in the beta. Epic says Steam Deck/Steam Machine do not support the Secure Boot features that EAC v2 needs; they are waiting for Valve. Do not try to force keys on the Deck: you can leave it unable to boot.

### Can I play tournaments?

No. Epic says tournaments have special integrity requirements that are not yet supported on Linux.

### Does it work with NVIDIA?

Yes, with the `linux-cachyos-eac-nvidia-open` package for Turing or later (RTX 20/30/40/50). On the test system, RTX 3070 → `nvidia-open`. DKMS modules **do not** load on the EAC entry.

### What about AMD GPUs?

The CachyOS guide marks a `[WARN]` if the kernel leaves the AMD GPU in the identity domain; it is not a `[FAIL]`, but EAC "may not accept warnings". With NVIDIA it does not apply.

### How long does it take / how much space does it use?

The observed Fortnite download was 34.4 GB (37.1 GB written) and the compatibility runtime ~493 MB. The key/BIOS setup is what takes the most time; the game itself is a large download.

### Is it stable?

It is **beta**. The launcher has frequent updates (0.124, 0.125, 0.126 within days), EAC v2 is in pilot, and CachyOS publishes new kernels. Keep a working normal entry and do not depend on this configuration for critical work.

### Can I use Hyprland/Wayland?

The launcher is native and had an "Error 71" crash on Wayland fixed in 0.124. Fortnite runs inside Proton; if there are window/input problems, try X11. There is no official Hyprland support.

### Limits of this research

- **Pure Arch is not publicly confirmed**: Epic did not test it and there is no reproducible public report of "Arch + CachyOS EAC kernel + Fortnite" as of 2 Dec 2026. Route B is a technical inference based on the fact that EAC validates the boot chain, not the distro name.
- **Omarchy**: Epic names it as tested, but its manual still asks to disable Secure Boot/TPM, its Secure Boot work was not enabled by default on 25 Nov 2026, and [a report from 2 Dec 2026](https://github.com/omacom/omarchy/discussions/20229) on a standard Omarchy fails with "This game requires Secure Boot to be enabled". There is no complete public recipe.
- **Key list**: the public list in the 14 Oct 2026 post does not enumerate CachyOS, although Epic tested CachyOS and CachyOS signs its kernel with its CA. It is **not publicly confirmed** that the CachyOS CA is in Epic's list; acceptance is inferred from the fact that Epic tested CachyOS. `eac-status` only validates the local chain. If EAC rejects the CA, Route B does not work.
- **EAC service**: it is reported as `easyanticheat_eos`; the exact unit name may vary. Use `systemctl list-units | grep -i easy`, `journalctl`, and the documented log paths: `~/.cache/com.epicgames.easyanticheat/anticheatlauncher.log` and `~/.cache/com.epicgames.easyanticheat/<ProductId>/<DeploymentId>/loader.log`.
- **Beta**: anything can change. Verify versions and run `eac-status` again after every update.

---

## 12. Sources

### Epic / Easy Anti-Cheat

- [EAC Linux v2 Brings Fortnite to Linux in Beta — Epic Online Services, 2 Dec 2026](https://onlineservices.epicgames.com/news/eac-linux-v2-brings-fortnite-to-linux-in-beta)
- [Awesome Gaming on Linux Without Cheating — Epic Online Services, 14 Oct 2026](https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2)
- [EAC Linux v2 Setup Steps — Easy Anti-Cheat](https://www.easy.ac/support/articles#linux-setup)
- [Can I play Fortnite on Linux? — Epic Games Help](https://www.epicgames.com/help/c-34254770/c-33726977/linux-a22610900)
- [Epic Games Launcher — FAQ and downloads](https://launcher.epicgames.com/)
- [Epic Games Launcher — Release notes](https://launcher.epicgames.com/release-notes)
- [Using the Anti-Cheat Interfaces — EOS docs (Linux log paths)](https://dev.epicgames.com/docs/game-services/anti-cheat/using-anti-cheat)

### CachyOS (EAC kernel/bootloader)

- [Easy Anti-Cheat (Linux v2) — CachyOS Wiki](https://wiki.cachyos.org/configuration/easy_anti_cheat/)
- [CachyOS November 2026 Release](https://cachyos.org/blog/2611-november-release/)
- [CachyOS Secure Boot guide](https://wiki.cachyos.org/configuration/secure_boot_setup/)
- [CachyOS package database (versions)](https://mirror.cachyos.org/repo/x86_64/cachyos/cachyos.db)
- [CachyOS forum: IOMMU bypassed by AMD chipset devices](https://discuss.cachyos.org/t/eac-fail-iommu-bypassed-by-11-amd-chipset-devices-ryzen-5-5500/39458)
- [CachyOS forum: AMD GPU IOMMU warning](https://discuss.cachyos.org/t/help-easy-anti-cheat-linux-v2-amd-gpu-show-as-warn/39070)
- [CachyOS forum: ESP / systemd-boot setup confusion](https://discuss.cachyos.org/t/eac-configuration-failed-esp-directory-not-configured-but-secure-boot-enabled/39574)

### Launcher / press / user reports

- [Dennis Hilk — Fortnite on Arch: attempt with launcher 0.125.0, kexec error](https://www.dennishilk.com/blog/epic-games-launcher-linux-fortnite)
- [GamingOnLinux — Fortnite arrives on Linux in Beta](https://www.gamingonlinux.com/2026/12/fortnite-arrives-on-linux-in-beta-but-not-for-steamos-yet/)
- [OMG! Ubuntu — Fortnite is finally playable on Linux (beta)](https://www.omgubuntu.co.uk/2026/12/fortnite-for-linux-is-now-in-beta)
- [AUR — epic-games-launcher-bin PKGBUILD](https://aur.archlinux.org/cgit/aur.git/plain/PKGBUILD?h=epic-games-launcher-bin)
- [Terapep — CachyOS EAC kernel setup (pre-beta; useful for contradictions)](https://www.terapep.com/blog/cachyos-eac-kernel-fortnite-linux-setup-guide-2026)

### Omarchy

- [Omarchy Manual — Getting Started (still asks to disable Secure Boot)](https://omarchy.org/manual/getting-started/)
- [Omarchy Upstream — systemd-boot/Secure Boot work, 25 Nov 2026](https://omarchyupstream.com/2026-11-25)
- [Omarchy Central — Secure Boot coming to Omarchy](https://omarchycentral.com/news/secure-boot-is-coming-to-omarchy-with-factory-preinstalls-in-mind/)
- [Omarchy GitHub Discussion #20229 — report of Fortnite failing on Omarchy (2 Dec 2026)](https://github.com/omacom/omarchy/discussions/20229)

### Kernel / systemd

- [Linux kernel parameters — `sysctl.*=`](https://docs.kernel.org/admin-guide/kernel-parameters.html)
- [systemd-sysctl.service](https://www.freedesktop.org/software/systemd/man/latest/systemd-sysctl.html)

### Arch Linux

- [Arch Wiki — System maintenance: avoid partial upgrades](https://wiki.archlinux.org/title/System_maintenance#Avoid_certain_pacman_commands)

---

## Appendix A: quick diagnosis

Copy and paste on the normal entry; it modifies nothing:

```bash
echo "== kernel =="; uname -r
echo "== cmdline =="; cat /proc/cmdline
echo "== boot =="; bootctl status 2>&1 | sed -n '1,20p'
echo "== firmware =="; for f in /sys/firmware/efi/efivars/SecureBoot-* /sys/firmware/efi/efivars/SetupMode-*; do [ -e "$f" ] && { echo "$f"; od -An -t u1 "$f"; }; done
echo "== tpm =="; cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null
echo "== lockdown =="; cat /sys/kernel/security/lockdown 2>/dev/null
echo "== lsm =="; cat /sys/kernel/security/lsm 2>/dev/null
echo "== kexec =="; cat /proc/sys/kernel/kexec_load_disabled 2>/dev/null
echo "== iommu groups =="; for f in /sys/kernel/iommu_groups/*/type; do cat "$f"; done 2>/dev/null | sort | uniq -c
echo "== esp =="; bootctl --print-esp-path 2>/dev/null; df -h /boot 2>/dev/null
echo "== gpu =="; lspci -nn | grep -Ei 'vga|3d|display'
echo "== packages =="; pacman -Q linux linux-cachyos-eac nvidia-open-dkms nvidia-utils systemd sbctl sbsigntools 2>&1
```

"All OK" checklist on the EAC entry:

```text
[ ] uname -r ends in -cachyos-eac
[ ] Secure Boot: enabled (user)
[ ] Setup Mode: disabled
[ ] TPM 2.0 and SHA-256 PCRs active
[ ] CachyOS EAC CA in db
[ ] kernel and systemd-boot signed by CachyOS (one signature)
[ ] lockdown=integrity
[ ] lsm=landlock,lockdown,yama,integrity,bpf
[ ] iommu.passthrough=0 and DMA groups (not identity except AMD GPU warning)
[ ] module.sig_enforce=1
[ ] /proc/sys/kernel/kexec_load_disabled = 1
[ ] eac-status: All checks passed
```

---

## Appendix B: printable checklist

**Before touching anything**

- [ ] Data backup and Arch live USB.
- [ ] BitLocker recovery key / LUKS passphrase (if applicable).
- [ ] Confirm UEFI, TPM 2.0, hardware IOMMU.
- [ ] Note `root=`, `rootfstype=`, NVIDIA flags, and LUKS flags from `/proc/cmdline`.
- [ ] Confirm that the ESP is at `/boot` and has space: the EAC kernel's default/fallback kernel + initramfs can total **~400-450 MB** (the test system has ~615 MB free, so it just fits; if your ESP is smaller, disable the fallback initramfs or free space).

**Firmware**

- [ ] TPM/fTPM active.
- [ ] IOMMU/AMD-Vi active.
- [ ] CSM off, UEFI on.
- [ ] Secure Boot off for configuration.
- [ ] Setup Mode / keys cleared for enrollment.
- [ ] Secure Boot on at the end.

**Packages**

- [ ] CachyOS repo added after the official ones.
- [ ] `cachyos-eac-signing-key`.
- [ ] `linux-cachyos-eac`.
- [ ] `linux-cachyos-eac-nvidia-open` (RTX 3070).
- [ ] `systemd-boot-cachyos-signed`.
- [ ] `sbctl`, `sbsigntools`, `tpm2-tools`, `efibootmgr`.
- [ ] `linux-cachyos-eac-headers` **NOT** installed.

**Secure Boot**

- [ ] `sbctl create-keys`.
- [ ] `mokutil --list-enrolled` without own keys/self-signed MOKs (or moved to `db`).
- [ ] `sbctl enroll-keys --microsoft --firmware-builtin --custom` (or variant).
- [ ] `CachyOS EAC CA` in `sbctl list-enrolled-keys`.
- [ ] GRUB and normal kernel signed with your key.
- [ ] EAC kernel and systemd-boot signed only by CachyOS.
- [ ] `sbctl` has no CachyOS files in its database.

**EAC boot**

- [ ] `EFI/cachyos-eac/systemd-bootx64.efi` copied.
- [ ] "CachyOS EAC" UEFI entry created.
- [ ] `loader/entries/cachyos-eac.conf` with the correct kernel/initramfs.
- [ ] `options` with `root=`, `lockdown=integrity`, `lsm=...bpf`, `iommu.passthrough=0`, `module.sig_enforce=1`, `sysctl.kernel.kexec_load_disabled=1`, and `amd_iommu=on`.
- [ ] `iommu=pt` removed.
- [ ] `loader.conf` default EAC, timeout 0.
- [ ] `BootNext` to "CachyOS EAC"; do not boot EAC from GRUB.

**Game**

- [ ] Launcher installed (AUR or AppImage).
- [ ] Fortnite downloaded (~34.4 GB / 37.1 GB).
- [ ] GE-Proton runtime downloaded (~493 MB).
- [ ] EAC service installed from the dialog.
- [ ] `sudo eac-status` = All checks passed.
- [ ] Fortnite launches; if not, check `[FAIL]`.

---

### Final note

This document is a **snapshot of 2 December 2026**. The beta, the launcher, and the CachyOS packages change quickly. Before running anything:

1. Re-read the [official CachyOS guide](https://wiki.cachyos.org/configuration/easy_anti_cheat/).
2. Check versions with `pacman -Q`.
3. Do not sign CachyOS files with your key.
4. Do not boot the EAC entry from GRUB.
5. If something does not add up, `sudo eac-status` is the local source of truth.

**Recommended route for the test system:** if the goal is to play with minimum friction and without the risk of breaking Arch, install **CachyOS** on a partition/disk and use its official flow. The Arch + CachyOS kernel route in this document is **technically plausible but unconfirmed**: it depends on EAC accepting the CachyOS CA, something Epic has not published. It is experimental and unsupported by Epic, CachyOS, or Arch.
