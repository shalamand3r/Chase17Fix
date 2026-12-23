# Chase17Fix 🏦
### Keep Chase v4.750 (the banking app) working! (iOS 16.0+)

Nothing injects into Chase. On install (`postinst`), Chase17Fix edits Chase's cached version-check config and locks it read-only (`uchg`) so the iOS 17.4+ popup stops showing. Uninstalling (`prerm`) unlocks it.

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Chase17FixIconDark.png">
    <img src="Chase17FixIconLight.png" width="280" alt="Chase17Fix icon" style="border-radius: 18px;">
  </picture>
</p>

---

## Compatibility

Supports **rootless jailbreaks** on **iOS 16.0+** (up to 17.3.1). Tested on **iOS 17.0 with Dopamine**; iOS 16.x and 17.0.1-17.3.1 are untested.

Download from **[Releases](https://github.com/shalamand3r/Chase17Fix/releases)** or **[Add my Sileo Repo](https://shalamand3r.github.io)**

---

## Setup

1. Install the last compatible version of **Chase** from the App Store (**v4.750**, skip if you already have it).
2. *(Fresh install only)* Open Chase once so it downloads its config, then force-close it.
3. Install **Chase17Fix** and reopen Chase.

*If Chase crashes on launch (from other tweaks injecting into it), install **Choicy** (`Settings → Choicy → Applications → Chase`) and enable **Disable Tweak Injection**.*

---

## How it works

On first launch, Chase downloads `mobileConfig_Chase_Prod.json` with `BlockOSVersionsBelow: "17.4"`, triggering the blocking iOS 17.4+ popup on future launches. `Chase17Fix` installs a native rootless CLI (`/var/jb/usr/bin/chase17fix`) with zero tweak injection:

1. Finds `com.chase`'s data container.
2. Updates `Data.updateCheck` in `mobileConfig_Chase_Prod.json` and the matching `NSURLCache` response to allow iOS 16.0+.
3. Sets both files read-only (`chmod 444`) and APFS immutable (`chflags uchg`) so Chase cannot overwrite them.
4. Clears `UF_IMMUTABLE` cleanly on uninstall (`prerm`).

### CLI

```sh
sudo chase17fix lock    # Patch and lock Chase's cached MON config
sudo chase17fix unlock  # Remove UF_IMMUTABLE flag from Chase's cached MON config
```

---

## Build

```sh
python3 build_deb.py
```

Outputs `packages/com.shalamand3r.chase17fix_1.0.1_iphoneos-arm64.deb`.

---

<p align="center">
  <a href="https://github.com/shalamand3r/Chase17Fix/releases"><img src="https://img.shields.io/github/downloads/shalamand3r/Chase17Fix/total?style=plastic&logo=github&label=Downloads&color=3675eb"></a>
  <a href="https://ko-fi.com/shalamand3r"><img src="https://img.shields.io/badge/Support%20me-ff5e5b?style=plastic&logo=kofi&labelColor=555" alt="Support me on Ko-fi"></a>
</p>
