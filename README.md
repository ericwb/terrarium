# Terrarium

Virtual machines and containers as ordinary Mac documents.

There is no manager window. A machine is a file (a package) you keep anywhere
in Finder. Double-click it and it boots. While it runs, its Dock icon is a live
thumbnail of its screen, and its Finder icon keeps the last frame after it stops.

| File | What runs | Engine |
|---|---|---|
| `Name.terrarium` | Linux (ARM64, EFI) or macOS VM | Apple Virtualization.framework |
| `Name.terrariumctr` | Linux container, in a terminal window | Apple `container` runtime |

## Build

Needs an Apple Silicon Mac, macOS 14+ and Xcode. Containers also need
[apple/container](https://github.com/apple/container).

    scripts/build.sh           # builds, signs and registers build/Terrarium.app
    scripts/build.sh install   # same, installed to ~/Applications

## Using it

- **New VM from an installer:** open an ARM64 Linux `.iso` (or a macOS
  `.ipsw`) with Terrarium. Choose File ▸ Open With ▸ Terrarium, or make Terrarium the
  default with Get Info ▸ Open with ▸ Change All, and then a plain
  double-click works. A short wizard asks for name, CPUs, memory and disk,
  saves a `.terrarium`, and boots the installer. When the installer restarts,
  Terrarium ejects it and boots the installed system from the disk.
- **Other new machines:** open Terrarium.app (or press ⌘N) for containers, or to
  pick an installer by hand.
- **Start:** double-click the file. Each running machine is its own app
  instance, with its own Dock icon, ⌘-Tab entry and menu bar.
- **Close the window:** the machine keeps running in the Dock. Click the Dock
  icon to bring it back.
- **Quit (⌘Q):** VMs are *suspended*. Memory is saved into the bundle and the
  next double-click resumes where you left off. Containers are stopped.
- **Machine menu / Dock menu:** Pause, Shut Down, Force Stop, Share Folder,
  Eject Installer (Linux), Recreate Container.
- **Guest shuts down:** the app instance quits, like closing an app.

Machines made by Burrow (Terrarium's earlier name), `.burrowvm` and
`.burrowctr`, still open in Terrarium. Rename the extension to `.terrarium` /
`.terrariumctr` in Finder whenever you like; the contents are the same.

## Bundle layout

    config.json      cpus, memory, display, shared folders, image, ports…
    disk.img         sparse raw disk (VMs)
    efi.vars         EFI variables (Linux)
    aux.img, hardware.model, machine.id   macOS VM identity
    state.vzsave     saved memory while suspended
    preview.png      last screen frame

Edit `config.json` while the machine is off to change resources. For
containers, use Machine ▸ Recreate Container after editing.

## Notes

- The live Dock preview captures Terrarium's own window from WindowServer, so it
  needs no Screen Recording permission. It follows the screen while the window
  is open (even if other windows cover it); with the window closed it keeps
  the last frame.
- Guest resolution is picked on first boot to read at normal size on your
  screen (Linux: one guest pixel per point; macOS: a Retina display matching
  the host) and saved in `config.json`. Change `displayWidth`/`displayHeight`
  there while the machine is shut down (not suspended).
- Linux shared folders mount with `mount -t virtiofs terrarium /mnt/host`.
  Clipboard sharing works when `spice-vdagent` runs in the guest.
- Networking is NAT. Bridged networking needs an Apple-granted entitlement.
