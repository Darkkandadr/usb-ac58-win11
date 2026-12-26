# ASUS USB-AC58 on Windows 11 with Realtek's 2026 driver

The newest Windows driver ASUS offers for the USB-AC58 that I could find is from 2021. The adapter uses a Realtek RTL8812BU chip, and Realtek still ships newer Windows 11 drivers for that chip. They just do not list this adapter.

These scripts take Realtek's driver from the Microsoft Update Catalog and build a package on your own PC that does list it. The driver binaries stay exactly as Realtek and Microsoft signed them. Secure Boot and Memory Integrity stay on, and test mode is not needed.

| | ASUS driver | This package |
|---|---|---|
| Version | 1030.44.531.2021 | 1030.52.1216.2025 |
| INF date | 13 Sep 2021 | 9 Jan 2026 |
| USB 3 | Yes | Yes |

**This repository contains no driver files.** You download the driver from Microsoft yourself.

## Status

Tested on one PC: Windows 11 Pro build 26300, adapter `USB\VID_0B05&PID_19AA`, in a USB 3 port.

| Check | Result |
|---|---|
| Driver loads with Secure Boot and Memory Integrity on | Passed |
| Windows prefers it over the ASUS driver | Passed |
| Moves to USB 3 and keeps the driver | Passed |
| Survives an adapter restart and a replug | Passed |
| Survives a Windows restart | Not tested yet |
| `ac58.ps1 Uninstall` | Not tested yet |
| Fewer Wi-Fi drops than the ASUS driver | Unknown, needs days of use |

The installation was done with an earlier version of these scripts. For the published version, `build.ps1`, `ac58.ps1 Status` and a lookup-only run of the binding step were tested, but not a full `Install`.

## Before you start

- **You will trust a new root certificate.** Windows accepts the package because `Install` adds a certificate to the machine's `Root` and `TrustedPublisher` stores. `build.ps1` creates it on your PC, limits it to code signing, and deletes its private key right after signing, so it cannot sign anything else.
- **Never install a package or certificate that someone else built this way.** Build your own.
- **Keep another way to get online**, such as Ethernet or phone tethering, and keep the ASUS driver at hand.
- Use this only for `USB\VID_0B05&PID_19AA`. Another adapter can have the same chip with different radio hardware.

You need Windows 11 24H2 or later (x64) and the [Windows SDK](https://developer.microsoft.com/windows/downloads/windows-sdk/) for `makecat.exe` and `signtool.exe`.

## Install

1. Download Realtek driver **1030.52.1216.2025** from the [Microsoft Update Catalog](https://www.catalog.update.microsoft.com/ScopedViewInline.aspx?updateid=a28694d6-ed53-40b9-8fd4-853fb2e1bcc1). You get a `.cab` file.

2. In PowerShell, in this folder, allow scripts for this window and build the package. This changes nothing on the system.

   ```powershell
   Set-ExecutionPolicy -Scope Process Bypass
   .\build.ps1 -Source C:\path\to\driver.cab
   ```

3. In an **elevated** PowerShell in the same folder, install it. Wi-Fi drops for a moment.

   ```powershell
   Set-ExecutionPolicy -Scope Process Bypass
   .\ac58.ps1 Install
   ```

4. Check the result.

   ```powershell
   .\ac58.ps1 Status
   ```

Keep the `package` folder. `Uninstall` uses it to find the right driver and certificate.

After each replug, Wi-Fi may connect, drop once and return within about 10 seconds. The adapter starts in USB 2 mode and the driver then moves it to USB 3.

## Uninstall

In an elevated PowerShell:

```powershell
.\ac58.ps1 Uninstall
```

This removes the package first and the certificate second. Windows then uses the next matching driver it has, normally the ASUS one. If it has none, reinstall the ASUS driver.

## How it works

### Why not just pick the driver by hand?

That was the first attempt. Realtek's INF does not list the adapter, so the driver was force-installed under a sibling ID, `USB\VID_0BDA&PID_B812`. The old ASUS INF maps the USB-AC58 to the same install section as that ID, which is why it was a reasonable choice.

It worked, and it survived a replug at USB 2 speed. It did not survive the change to USB 3. The adapter leaves the bus for a moment when it changes speed, Windows then selected a driver again, and it chose the only one that listed the adapter: the 2021 ASUS driver. This happened both times it was tried.

### What the package changes

`build.ps1` makes these changes to Realtek's INF, and touches nothing else:

- The model list contains only `USB\VID_0B05&PID_19AA`, so the package cannot bind to other hardware.
- The adapter gets a copy of Realtek's `RTL8812bu.ndi` section without `ForceU2.reg`. That entry sets `ForcedUsbMode=1`, which keeps the chip at USB 2. The copy sets `0` (automatic).
- The provider and device names say that this is a local package.

### Why Windows loads it without test mode

Two separate checks apply:

- **Installing the package:** the catalog covers the INF and all files. Editing the INF breaks Microsoft's catalog, so a new one is made and signed with the local certificate.
- **Loading the kernel driver:** `rtwlanu.sys` carries its own embedded Microsoft hardware compatibility signature. The file is not modified, so that signature stays valid.

This would not work for a driver you changed or compiled yourself. That needs Microsoft's signature or test mode.

### Why Windows prefers it

Both drivers match the same hardware ID with the same rank (`00FE0001`), so the newer date wins. `Install` checks this before it binds anything, and removes the package again if Windows prefers another driver.

### A trap when measuring USB speed

`IOCTL_USB_GET_NODE_CONNECTION_INFORMATION_EX` reported "high speed" (USB 2) while the adapter was running at USB 3. The `_EX_V2` query has a flag for SuperSpeed and gave the right answer. `Status` uses that one.

## Is USB 3 worth it?

Only for speed. USB 2 tops out at very roughly 300 Mbps in practice, so on a slower internet connection you may not notice a difference.

## If you see "connected, no internet"

A driver is not the only possible cause. Tools that filter or redirect traffic, such as VPNs, DPI bypass tools and local DNS proxies, can look the same. Before you restart the PC, compare `ping 1.1.1.1` with opening a website. If ping works and websites do not, look at those tools first.

## License

The scripts and text here are under the [MIT License](LICENSE). It does not cover the Realtek driver, which stays under its owner's terms and is not distributed here.

This is an unofficial project, not affiliated with or endorsed by ASUS, Realtek or Microsoft. Product names are used only to identify the hardware and software. Use it at your own risk.
