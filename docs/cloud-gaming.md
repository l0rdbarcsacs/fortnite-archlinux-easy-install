---
title: "Fortnite on Arch Linux without changing the kernel (cloud gaming)"
status: "investigation / alternatives"
last_verified: "2026-12-02"
scope: "Arch Linux x86_64 with the stock linux 7.3.x kernel"
---

# Fortnite on Arch Linux without changing the kernel (cloud gaming)

> **Short answer:** with the **stock Arch kernel** you cannot play Fortnite natively. Easy Anti-Cheat Linux v2 requires a kernel signed by a CA that Epic accepts, and the Arch kernel **has no UEFI signature**. Signing it with your own keys, enabling Secure Boot, or using a MOK **does not change** that check: EAC does not trust your key. There is no flag, module, environment variable, or Proton setting that makes it work.
>
> **The only thing you can do on Arch without touching the kernel is play through cloud gaming**: Xbox Cloud Gaming, GeForce NOW, or Amazon Luna. The game runs on a remote Windows machine; your Arch box only runs the browser or the app. You do not need Secure Boot, TPM 2.0, IOMMU, or a local EAC.
>
> If you ever accept **a second kernel**, that route is documented separately in the [project README](../README.md) and the [runbook](runbook.md). This guide does not use it.

---

## 1. The conclusion, plainly

People mix up three different things:

1. **Secure Boot enabled**: the firmware verifies the bootloader. Not enough.
2. **Signed kernel**: the kernel binary carries a verifiable X.509 signature. EAC v2 requires this.
3. **Kernel signed by a CA that Epic accepts**: any signature will not do. Epic keeps a list of "well-known" CAs. Your key is not on it.

The stock Arch kernel (`linux`) **has no UEFI signature table**. Check it on any Arch system:

```bash
sudo pacman -S --needed sbsigntools
sbverify --list /boot/vmlinuz-linux
# If /boot has no kernel (for example, in the middle of an update):
# sbverify --list "/usr/lib/modules/$(uname -r)/vmlinuz"
```

```text
No signature table present
```

That is not a configuration bug: Arch does not ship kernels signed by a UEFI CA. The official installation image does not support Secure Boot either; the Arch Wiki explains that you must use your own keys or a bootloader signed by a third party. Arch **is not a kernel signing authority** in the sense EAC demands.

| What you want | Possible with the stock Arch kernel? | Route |
|---|---|---|
| Native local Fortnite | **No** | Does not exist |
| Fortnite on Arch without touching the kernel | **Yes, through the cloud** | Xbox Cloud / GeForce NOW / Luna |
| Native local Fortnite | **Yes, but with another kernel** | Second-kernel route (see README) |
| Native local Fortnite | **Yes, but with another OS** | Windows / console / another machine |

> **This is not about "configuring Secure Boot better".** It is a cryptographic chain: EAC verifies the kernel signature and decides whether the CA that produced it is on its list. If it is not, the game does not start. No local setting changes Epic's list.

## 2. Why the Arch kernel does not pass EAC

### 2.1. What EAC Linux v2 requires

Epic states it explicitly in its October 14, 2026 announcement and in the setup guide: Secure Boot enabled; kernel signed with a **well-known** key; modules signed by an organization with a well-known CA; TPM 2.0 and measured boot; IOMMU enabled without passthrough; `lockdown=integrity`; kexec disabled; BPF LSM active.

The point that blocks Arch is the first one: **it is not enough for the kernel to boot; it has to be signed by a CA Epic accepts**.

### 2.2. Arch does not sign its kernel with a UEFI CA

- The Arch `linux` package does not include a UEFI signature. You verify it with `sbverify`: "No signature table present".
- Arch Wiki: the official installation image **does not support Secure Boot**; to use it you must load your own keys or use a bootloader signed by a third party. That gives you local Secure Boot, not a CA Epic recognizes.
- Arch is not on Epic's list of tested distributions: Bazzite, CachyOS, Fedora, Omarchy, and Ubuntu.

### 2.3. Signing the kernel yourself does not help

Epic's FAQ is clear:

> "The well-known key requirement only applies to the keys used to verify the boot chain and kernel modules for the boot session where a protected game runs."
>
> "Because all enrolled MOKs are typically trusted for kernel module signature verification regardless of whether they were used in the boot chain or not, EAC Linux v2 requires that they are all well-known."

In practice:

- `sbctl` can sign your kernel with **your** key and enable Secure Boot. EAC does not trust your key.
- `mokutil` can enroll your key as a **MOK**. EAC requires that **all** MOKs be well-known; a self-signed MOK can make it reject the system.
- A Microsoft-signed `shim` verifies the bootloader; **it does not sign your kernel**. The kernel still has no accepted CA.
- Enrolling your key in `db` works for **other boot entries**, not for the session EAC protects.

The archinstall feature request itself sums it up:

> "Self-signing with sbctl can enable Secure Boot locally, but it does not make those keys trusted by Epic. The Arch signing and Epic trust decisions are prerequisites outside the installer."

That issue ([archlinux/archinstall#4881](https://github.com/archlinux/archinstall/issues/4881)) is **open** as of December 2, 2026. There is no date and no implementation.

### 2.4. What would have to happen for native support

One of these two things, and neither is available today:

1. **Arch starts publishing kernels signed with a UEFI CA** that Epic accepts, and that CA is added to Epic's list; or
2. **Epic accepts a trust chain Arch can produce** (for example, a shim/kernel with a CA Epic recognizes), and Arch implements it in its packages.

Until then there is no native route with the stock `linux` kernel. Installing another distribution's kernel **is changing the kernel**, even if the rest of the system stays Arch.

### 2.5. There is no legitimate bypass

There is no EAC flag, environment variable, Proton parameter, or "developer mode" that disables this check. Anything sold as a bypass is a cheat: it violates the terms, can get the account banned, and is not a solution. This document does not cover those paths.

## 3. What changes nothing

This list saves you time. Everything below may be useful for other things, but **it will not make native Fortnite start on the Arch kernel**:

| Action | What it achieves | Why it is not enough |
|---|---|---|
| Enable Secure Boot | The firmware verifies the bootloader | The kernel still lacks an accepted CA signature |
| Sign the kernel with `sbctl` | Local Secure Boot with your key | EAC does not trust your key |
| Enroll a MOK | Sign DKMS modules | EAC requires every MOK to be well-known |
| Use a Microsoft `shim` | Boot a signed bootloader | The kernel is not signed by an accepted CA |
| Enable TPM 2.0 / IOMMU / lockdown / kexec off / BPF LSM | Satisfy other EAC requirements | The kernel signature requirement still fails |
| Install a third-party EAC-signed kernel | A kernel signed by another CA | **It is another kernel**; it is not the "without changing the kernel" route |
| Use `linux-zen`, `linux-hardened`, `linux-lts` | Other Arch kernels | None is signed by a CA Epic accepts |
| Change Proton flags / EAC variables | Game compatibility | They do not change kernel signature verification |
| Use a VM with GPU passthrough | Virtual Windows | EAC v2 is not designed for VMs; complex and unsupported |
| Wait for an Arch update | Nothing guaranteed | No support and no ETA |

## 4. Alternatives without touching the kernel

The idea is simple: **the game runs on a remote Windows machine**. Your Arch box only runs a browser (or the GeForce NOW app). That is why there is no local EAC, no TPM, no Secure Boot, and no need to touch the kernel.

The three services verified against Epic's official Fortnite pages are **Xbox Cloud Gaming** (cheapest: free through the browser, with a free ad-supported tier and optional paid hours), **GeForce NOW** (best official Linux support: a native app in beta plus a browser client, on a Free tier with ads/queues or paid plans), and **Amazon Luna** (included with Prime, which can stream Fortnite at no extra cost).

A **Windows dual boot** also plays Fortnite natively, but you switch OS; that is not an Arch route either.

### 4.1. What you need for cloud gaming

A stable connection (**15 Mbps** for 720p/60, **25 Mbps** for 1080p/60 on GeForce NOW; Xbox/Luna are similar), low latency (**<80 ms** to the data center, better under 40 ms), a service account linked to Epic, and an up-to-date browser (Chrome or Edge) or the GeForce NOW app; a controller is optional, and keyboard/mouse works where the service supports it. Ethernet or 5 GHz helps.

### 4.2. What you gain and what you lose

**You gain:** playing on Arch without touching the kernel, without Secure Boot, without TPM, without local EAC, without downloading 35 GB, without a GPU.

**You lose:** latency/compression, session limits, queues, ads on the free tier, dependence on internet and region, and some local features (mods, overlays, capture). Your account and progress stay the same if you link Epic.

## 5. Tutorial: Xbox Cloud Gaming

**The cheapest option.** Fortnite is free through the browser, without Game Pass, with a Microsoft account. The official Fortnite page confirms it. Xbox also has a free tier with ads and session limits; the exact duration varies (there are reports of ~30 minutes) and can change by region.

### 5.1. Requirements

A free Microsoft account with an Xbox profile, a linked Epic account, up-to-date Chrome or Edge, and stable internet. Keyboard/mouse is supported by Fortnite, but you must be in **fullscreen**; a controller is optional.

> **Linux warning:** the official Xbox keyboard/mouse page mentions PCs with **Windows, macOS, or Linux**, but the official supported-browser table **does not include Linux**. In practice Chrome/Edge on Linux usually works; it is not guaranteed. If it does not work, try another browser or use GeForce NOW.

### 5.2. Steps

1. Open [xbox.com/play](https://www.xbox.com/play) in Chrome or Edge.
2. Sign in with your Microsoft account.
3. Search for **Fortnite** and press **Play**.
4. Link your Epic account if prompted (this keeps your progress/purchases).
5. Wait through the queue/ad if applicable.
6. Enter the game and set the stream to **fullscreen**.
7. For keyboard/mouse: click the game screen and start using the keyboard; the UI switches to KBM. `F9` releases the pointer; hold `Esc` to leave fullscreen.
8. For a controller: connect a compatible Bluetooth/USB controller and use it; you can alternate with keyboard/mouse.

### 5.3. Typical problems

| Problem | Fix |
|---|---|
| Fortnite does not appear | Unsupported region or not signed in; check `xbox.com/play` and the account |
| Keyboard/mouse does not respond | Fullscreen + click the game screen; use Chrome/Edge; `F9` releases the pointer |
| Long queue | Try another time; the free tier has a queue |
| Session ends | Free-tier limit; rejoin or buy hours |
| Latency/artifacts | Ethernet/5 GHz, stop downloads, lower quality |

## 6. Tutorial: GeForce NOW

**The best official option on Linux.** NVIDIA's Fortnite page says you can play with a **Free** membership; NVIDIA supports Linux (native app in beta and browser). Keyboard/mouse works on most non-mobile devices.

### 6.1. Requirements

An NVIDIA account linked to Epic, the native GeForce NOW app for Linux (beta) or the browser at `play.geforcenow.com`, and internet of **15 Mbps** for HD/60 or **25 Mbps** for FHD/60 with **<80 ms** to the data center (better under 40 ms). The native Linux app lacks HDR, G-Sync/VRR, AV1, surround, recording, and similar features.

### 6.2. Steps

1. Create an NVIDIA account and choose the **Free** membership (no card required).
2. Open [play.geforcenow.com](https://play.geforcenow.com/) in Chrome/Edge or install the native Linux app (beta).
3. Search for **Fortnite** and press **Play**.
4. Link your Epic account when prompted.
5. Accept the queue and ads of the Free plan (up to 2 minutes before the session).
6. Configure keyboard/mouse or controller; in the app, adjust quality under **Settings > Streaming Quality**.
7. If you see tearing on Linux, try windowed/fullscreen mode or disable desktop compositing; check NVIDIA's notes for your GPU.

### 6.3. Typical problems

| Problem | Fix |
|---|---|
| Long queue | The Free plan has a queue; try off-peak hours or a paid plan |
| Ads | The Free plan shows up to 2 minutes before each session; a paid plan removes them |
| High latency | Ethernet/5 GHz; pick the nearest data center; stop downloads |
| The Linux app will not open | Use the browser; check NVIDIA's troubleshooting guide |
| Keyboard/mouse does not respond | Fullscreen; click the window; check the game is not in controller mode |
| Low resolution | Adjust Streaming Quality; the Free plan uses basic rigs |

## 7. Tutorial: Amazon Luna

**Good if you already have Prime.** The official Fortnite page on Luna says Prime can stream Fortnite at no extra cost; there are also paid tiers. Keyboard/mouse works on Windows/Mac/Chromebook; **Linux is not on the official list**.

1. Open [luna.amazon.com](https://luna.amazon.com/) in Chrome or Edge.
2. Sign in with your Amazon account (Prime or a Luna subscription).
3. Search for **Fortnite** and press **Play**.
4. Link your Epic account.
5. Use a controller or keyboard/mouse (if your device is supported).
6. Adjust quality to your connection.

> On Linux, Luna may work in Chrome, but it is not officially listed. If keyboard/mouse does not work, use a controller or try GeForce NOW/Xbox Cloud.

## 8. Comparison of options

| Criterion | Xbox Cloud | GeForce NOW | Amazon Luna |
|---|---|---|---|
| Touches the kernel / local EAC, TPM, Secure Boot? | No / no | No / no | No / no |
| Fortnite | Yes, free | Yes, Free/plans | Yes, Prime/plans |
| Official Linux support | Not in the browser table | **Yes** (beta app/browser) | Not listed |
| Keyboard/mouse | Yes, fullscreen | Yes, most devices | Limited |
| Cost | Free with ads | Free with ads/queues | Prime |
| Latency | Depends on internet | Depends on internet | Depends on internet |
| Limits | Sessions/queue/ads | Sessions/queue/ads | Depends on plan |
| Risk | Low | Low | Low |

A native local setup, by contrast, requires a kernel signed by an accepted CA; on Arch that means a second kernel, which is outside the scope of this guide and covered in the [README](../README.md).

## 9. Tested configuration

The cloud path was verified from an Arch Linux x86_64 system with UEFI, GRUB 2.12, the ESP at `/boot`, kernel `7.3.6-arch1-2`, an AMD Ryzen 7 7700, an NVIDIA RTX 3070, and TPM 2.0. The same steps apply to any Arch install with a current Chrome or Edge; the hardware only affects browser video decoding. Enabling Secure Boot, TPM, IOMMU, lockdown, and kexec did not change the kernel signature: the native route would require changing the kernel, and the no-change route is the cloud.

> **Note on partial upgrades:** during the original audit the system was mid-`pacman -Syu` and `/boot` was temporarily without `vmlinuz`/initramfs while `mkinitcpio` regenerated. If a machine is left in that state, make sure the update finished and run `sudo mkinitcpio -P` and `sudo grub-mkconfig -o /boot/grub/grub.cfg` before rebooting. This is Arch maintenance, not an EAC issue.

## Appendix A: technical verification

### A.1. Prove that the Arch kernel is not signed

```bash
sudo pacman -S --needed sbsigntools
sbverify --list /boot/vmlinuz-linux
```

Expected on stock Arch:

```text
No signature table present
```

If `/boot/vmlinuz-linux` does not exist (for example, mid-update), use the installed kernel:

```bash
sbverify --list "/usr/lib/modules/$(uname -r)/vmlinuz"
```

If there is no signature, there is no CA to discuss. No official Arch package adds a UEFI signature to the `linux` kernel.

### A.2. Check Secure Boot and MOK state

```bash
bootctl status
mokutil --list-enrolled
uname -r   # should end in -arch1-* on the stock kernel
```

- `Secure Boot: disabled` or `enabled` does not change the kernel signature.
- `mokutil --list-enrolled` shows your own MOKs; EAC requires all of them to be well-known.
- If `uname -r` ends in anything else, you are running a different kernel and this guide's premise no longer applies.

## 11. Frequently asked questions

### Can I play Fortnite natively with the stock Arch kernel?

No. EAC Linux v2 requires a kernel signed by a CA Epic accepts; the Arch kernel is not signed. No local setting changes that.

### What if I enable Secure Boot and sign the kernel with `sbctl`?

Secure Boot turns on and the kernel is signed with **your** key, but EAC does not trust your key. Epic's FAQ requires well-known keys; your own/self-signed MOKs do not pass.

### What about a Microsoft `shim`?

The shim is signed by Microsoft and boots the bootloader, but **it does not sign your kernel**, so the kernel still has no CA accepted by EAC.

### Can I keep Arch and install a different kernel?

Yes, but that **is another kernel**. It is the only known native route, and it is documented in the [README](../README.md) and the [runbook](runbook.md). It does not satisfy "without changing the kernel", so this guide does not cover it.

### Will Arch support it soon?

No ETA. The feature request [archinstall#4881](https://github.com/archlinux/archinstall/issues/4881) is open; it says Arch needs signed artifacts and that Epic must accept its chain. Neither exists yet.

### Is cloud gaming "real Fortnite"?

Yes. The official Fortnite pages list Xbox Cloud Gaming, GeForce NOW, and Amazon Luna. You play the console/Windows version on a remote server; your account and progress are the same if you link Epic. You lose local latency, mods/overlays, and some features.

### Is cloud gaming free?

- **Xbox Cloud**: Fortnite is free without Game Pass; a free tier with ads and session limits; optional paid hours.
- **GeForce NOW**: Free membership with ads/queues; paid plans.
- **Amazon Luna**: included with Prime; additional plans.

### Can I use keyboard and mouse?

- **Xbox Cloud**: yes, in fullscreen; Chrome/Edge; `F9` releases the pointer.
- **GeForce NOW**: yes, on most non-mobile devices.
- **Luna**: yes on Windows/Mac/Chromebook; Linux not guaranteed.

### Can I get banned for using the cloud?

These are official services; the game runs on a remote Windows machine with its own anti-cheat. You are not modifying the game or bypassing EAC. Follow the service terms and do not use cheats.

### What about a VM with GPU passthrough, or the Steam Deck?

A VM with GPU passthrough is not a supported route for Fortnite/EAC v2; it adds complexity and possible blocks. Epic also says the Steam Deck/Steam Machine do not meet the Secure Boot requirements of EAC v2. Cloud gaming is simpler, does not touch your kernel, and may work in the browser, but it is not the same experience.

## 12. Sources

### Epic / EAC

- [EAC Linux v2 Brings Fortnite to Linux in Beta — Epic, Dec 2, 2026](https://onlineservices.epicgames.com/news/eac-linux-v2-brings-fortnite-to-linux-in-beta)
- [Awesome Gaming on Linux Without Cheating — Epic, Oct 14, 2026](https://onlineservices.epicgames.com/news/introducing-easy-anti-cheat-linux-v2)
- [EAC Linux v2 Setup Steps — easy.ac](https://www.easy.ac/support/articles#linux-setup)
- [Can I play Fortnite on Linux? — Epic Help](https://www.epicgames.com/help/c-34254770/c-33726977/linux-a22610900)

### Arch Linux

- [Arch Wiki — Secure Boot](https://wiki.archlinux.org/title/Unified_Extensible_Firmware_Interface/Secure_Boot)
- [archinstall feature request #4881 — opt-in Secure Boot/measured boot for EAC v2 (open)](https://github.com/archlinux/archinstall/issues/4881)
- [Arch Wiki — System maintenance: avoid partial upgrades](https://wiki.archlinux.org/title/System_maintenance#Avoid_certain_pacman_commands)

### Cloud gaming

- [Fortnite on Xbox Cloud Gaming — official page](https://www.fortnite.com/mobile/xbox-cloud-gaming)
- [Xbox Support — play free-to-play games on cloud](https://support.xbox.com/en-US/help/games-apps/cloud-gaming/free-to-play-games)
- [Xbox Support — keyboard and mouse on cloud](https://support.xbox.com/en-US/help/games-apps/cloud-gaming/play-xbox-cloud-games-on-pc-with-mouse-and-keyboard)
- [Xbox Support — supported browsers](https://support.xbox.com/en-US/help/games-apps/cloud-gaming/supported_browsers)
- [Fortnite on GeForce NOW — official page](https://www.fortnite.com/mobile/geforce-now)
- [GeForce NOW — FAQ (Free tier, ads, queues)](https://www.nvidia.com/en-us/geforce-now/faq/)
- [GeForce NOW — system requirements](https://www.nvidia.com/en-us/geforce-now/system-reqs)
- [GeForce NOW — Linux setup (beta app)](https://nvidia.custhelp.com/app/answers/detail/a_id/5786)
- [Fortnite on Amazon Luna — official page](https://www.fortnite.com/mobile/amazon-luna)

### Native second-kernel route (elsewhere in this repository)

- [CachyOS Wiki — Easy Anti-Cheat Linux v2](https://wiki.cachyos.org/configuration/easy_anti_cheat/)
- [CachyOS November 2026 Release](https://cachyos.org/blog/2611-november-release/)
- [Detailed archived guide: `docs/cachyos-kernel-route.md`](cachyos-kernel-route.md)
- [Runbook for the tested system: `docs/runbook.md`](runbook.md)
- [Reversible script: `scripts/fortnite-eac.sh`](../scripts/fortnite-eac.sh)

### Press / user reports

- [Dennis Hilk — Fortnite on Arch attempt with launcher 0.125.0 (kexec error)](https://www.dennishilk.com/blog/epic-games-launcher-linux-fortnite)
- [GamingOnLinux — Fortnite arrives on Linux in Beta](https://www.gamingonlinux.com/2026/12/fortnite-arrives-on-linux-in-beta-but-not-for-steamos-yet/)
- [GGRecon — Xbox free cloud gaming with ads and limits (Nov 12, 2026)](https://www.ggrecon.com/articles/xbox-free-cloud-gaming-ads)

---

### Final note

There is no native way with the stock Arch kernel as of December 2, 2026. The real decision is:

- **Do not touch the kernel** → cloud gaming (Xbox Cloud, GeForce NOW, Luna).
- **Accept a second kernel** → experimental route, not confirmed (see README).
- **Accept another OS/machine** → Windows, console, or another PC.
- **Wait** → archinstall#4881 open, no ETA.

Any guide that promises "native Fortnite on Arch with the stock kernel" without changing the kernel is omitting the signature EAC requires. Always verify with `sbverify` and distrust bypasses.
