<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Terrarium icon: a glass cloche over a sprout">
</p>

<h1 align="center">Terrarium</h1>

<p align="center">Virtual machines and containers as ordinary Mac documents.</p>

There is no manager window. A machine is a file (a package) you keep anywhere
in Finder. Double-click it and it boots. While it runs, its Dock icon is a live
thumbnail of its screen, and its Finder icon keeps the last frame after it stops.
Select one and press Space for a Quick Look card: its last screen, what it runs,
CPUs, memory, disk use, network and shared folders.
Duplicate a machine in Finder to clone it: the copy gets its own identity and
network address the first time it opens, so both can run at once. A ready-made
Linux copy also gets its own hostname (from its file name) and new SSH host
keys on its first boot. A copy of a suspended machine starts fresh.

Every machine is a `Name.terra` package; what runs depends on its kind:

| Kind | What runs | Engine |
|---|---|---|
| Virtual machine | Linux (ARM64, EFI) or macOS | Apple Virtualization.framework |
| Container | Linux container, in a terminal window | Apple `container` runtime |

## Build

Needs macOS 14+ and Xcode. Containers also need
[apple/container](https://github.com/apple/container).

    scripts/build.sh                 # builds, signs and registers build/Terrarium.app
    scripts/build.sh install         # same, installed to ~/Applications
    ARCH=x86_64 scripts/build.sh     # Intel build → build/x86_64/Terrarium.app
    scripts/verify-app.sh build/x86_64/Terrarium.app x86_64   # check arch, signature, entitlement
    swift test                       # unit tests (Tests/TerrariumTests)

### Apple silicon and Intel

| | Apple silicon | Intel |
|---|---|---|
| Linux VMs | ARM64 guests | x86_64 guests |
| macOS VMs | ✓ | — |
| Suspend on quit, resume on open | ✓ | — (quitting shuts the VM down) |
| Rosetta for Intel Linux programs | ✓ | — |
| Nested virtualization (KVM in a Linux guest) | M3 or later, macOS 15+ | — |
| Containers | ✓ | — |

On Intel Macs the wizard only offers Linux, and its architecture warning flags
ARM64 ISOs instead of x86_64 ones.

### CI and releases

- **CI** (`.github/workflows/ci.yml`) builds and verifies both architectures on
  every push to `main` and every pull request. Each run keeps
  `Terrarium-apple-silicon.dmg` and `Terrarium-intel.dmg` for 14 days.
- **Release** (`.github/workflows/release.yml`): push a tag to publish
  drag-to-install disk images (with SHA-256 checksums) as a GitHub Release:

      git tag v0.2.0 && git push origin v0.2.0

  This makes `Terrarium-0.2.0-apple-silicon.dmg` and `Terrarium-0.2.0-intel.dmg`.
  If you create the release on github.com first, the workflow attaches the
  images to it and adds download notes.
- `scripts/make-dmg.sh <app> <dmg>` builds the same disk image locally.

  Builds are ad-hoc signed and not notarized; after dragging Terrarium to
  Applications, run `xattr -dr com.apple.quarantine /Applications/Terrarium.app` once.

## Using it

- **Ready-made Linux (fastest):** open Terrarium.app (or press ⌘N), choose
  Linux, click a distribution's card, then Continue (or double-click the card),
  and enter a user name and password. Available: Ubuntu 26.04 LTS or 24.04 LTS (set *Version*), Debian 13, Fedora Cloud
  (newest release), AlmaLinux 10, Rocky Linux 10, CentOS Stream 10, openSUSE
  Tumbleweed, Alpine 3.25, and on Intel Macs Arch Linux (Arch publishes no
  Arm image). Terrarium
  downloads the official cloud image once, checks it against the checksum
  its publisher lists (cached in `~/Library/Caches/Terrarium/Images`), prepares the disk and boots straight to
  a login prompt, usually in under a minute. cloud-init creates your account
  (with `sudo`), adds your `~/.ssh/*.pub` keys, uses your Mac's time zone,
  grows the root partition to the disk size you chose, and mounts shared
  folders at `/mnt/terrarium` on first use. Then **Machine ▸ Open in Terminal** (⌥⌘T)
  opens a Mac terminal window logged in to it over SSH, or use `ssh <user>@<ip>`
  (Machine ▸ Copy IP Address). Both need a key in `~/.ssh` when the machine is
  created (`ssh-keygen` makes one).
- **Ready-made Linux with a desktop:** for Ubuntu, Debian, Fedora,
  AlmaLinux, Rocky Linux, CentOS and openSUSE, pick *KDE Plasma* or *GNOME* under
  **Desktop** (*Shell only* is the default). The first start installs it from
  the distribution's own packages (KDE Plasma on AlmaLinux, Rocky Linux and
  CentOS comes from EPEL, which it turns on), with Firefox and clipboard sharing, shows its progress, and restarts to a graphical
  login. That's up to 1 GB more to download and can take 10 minutes or more.
  Linux guests have no 3D acceleration, so the CPU draws the desktop; 6 CPUs
  and 8 GB of memory are suggested if your Mac has twice that. If setup is interrupted, it continues at the next start.
  Setup log: `/var/log/terrarium-desktop.log`.
- **GitHub Actions runner:** Linux ▸ *GitHub Runner*. Enter a repository (`owner/repo`) or organization
  and labels (default `terrarium`). Terrarium gets a registration token
  with your GitHub CLI sign-in (`gh auth login`; you need admin rights on
  the repo or org), or you can paste one from the repo's Settings ▸ Actions ▸
  Runners ▸ New runner. On first boot the machine installs git,
  Docker and build tools, downloads GitHub's latest runner (checked against the SHA-256
  in its release notes), registers it under the machine's name, and runs it
  as a service; it shows up in Settings ▸ Actions ▸ Runners a few minutes
  later. Use it with `runs-on: [self-hosted, terrarium]`. The token works
  once and expires within an hour, so start the machine soon after creating
  it. A Finder copy drops the original's registration rather than impersonate
  it; to retire a runner, remove it in GitHub's settings and delete the
  machine. Setup logs: `/var/log/terrarium-runner.log`.
- **New VM from an installer:** open a Linux `.iso` for your Mac's architecture
  (ARM64 on Apple silicon, x86_64 on Intel), or a macOS `.ipsw` (Apple silicon) with Terrarium. Choose File ▸ Open With ▸ Terrarium, or make Terrarium the
  default with Get Info ▸ Open with ▸ Change All, and then a plain
  double-click works. A short wizard asks for name, CPUs, memory and disk,
  saves a `.terra`, and boots the installer. When the installer restarts,
  Terrarium ejects it and boots the installed system from the disk.
- **Other new machines:** open Terrarium.app (or press ⌘N) for macOS VMs,
  containers, or to pick an installer by hand (Linux ▸ *Install from disc*).
- **Containers** run any image from Docker Hub or another registry (type it,
  or click a card: Ubuntu, Debian, Alpine, Fedora, Python, Node.js, Go,
  Rust, Ruby, nginx, Caddy). The machine is named after the image, e.g.
  `postgres:16` → `postgres 16`.
- **Start:** double-click the file. Each running machine is its own app
  instance, with its own Dock icon and ⌘-Tab entry (named after the machine) and menu bar.
- **Close the window:** the machine keeps running in the Dock. Click the Dock
  icon to bring it back.
- **Quit (⌘Q):** VMs are *suspended*. Memory is saved into the bundle and the
  next double-click resumes where you left off. Containers are stopped.
- **Settings:** Machine ▸ Settings… (⌘,) while it runs; or, while it's off,
  right-click it in Finder ▸ Quick Actions/Services ▸ *Terrarium Machine
  Settings*, ⌥-double-click it, or use File ▸ Machine Settings…. Change CPUs,
  memory, disk size (grow only), network, shared folders, CD/DVD drive and
  Rosetta, nested virtualization; for containers, image, command, ports, environment and volumes.
  Network and CD/DVD changes apply live; others offer *Restart to Apply*.
- **Network:** *Shared with Mac (NAT)* (default; the Mac can reach the VM at
  its 192.168.64.x address, shown in Settings and Machine ▸ Copy IP Address)
  or *Disconnected*. *Bridged* needs Apple's restricted
  `com.apple.vm.networking` entitlement and appears only in builds signed with it.
- **Snapshots:** Machine ▸ Snapshots ▸ *Take Snapshot…* saves a running VM as it
  is: disk, settings and memory. *Go Back to This Snapshot…* returns to it, with
  the same programs open, and offers to save the present first. A snapshot shares its disk
  with the machine and grows as the machine changes; its memory takes up to the
  machine's memory size at once. Snapshots are kept in the machine's file, so
  they are no backup. Where memory can't be saved (Intel Macs), the machine is
  shut down for the snapshot and started again. A Finder copy keeps its snapshots,
  but without their memory. Not for containers.
- **Machine menu / Dock menu:** Settings, Pause, Snapshots, Shut Down, Force Stop,
  Paste as Keystrokes (⌥⌘V), Show Dropped Files, Eject Disc (⌘E) / Insert Disc… (Linux, live),
  Open in Terminal (⌥⌘T, ready-made Linux), Copy IP Address, Recreate Container.
- **Dropping files:** drag files or folders from Finder onto a VM's window to
  copy them into its `dropped` shared folder: `/mnt/terrarium/dropped` on
  ready-made Linux, `/Volumes/My Shared Files/dropped` on macOS guests (other
  Linux guests: mount the `terrarium` virtiofs share). The folder lives inside
  the machine's package.
- **Clipboard:** Linux desktops share the clipboard both ways once the guest
  runs `spice-vdagent` (Ubuntu Desktop and Fedora Workstation include it).
  Text consoles, installers and macOS guests can't share it: **Paste as
  Keystrokes** types the Mac's clipboard text into the machine instead, as a
  US keyboard would (characters it lacks are left out).
- **Updates:** Terrarium checks for a new release at launch (at most once a
  day) and offers a download; it never installs anything itself. Turn it off,
  or check now, in the Terrarium menu. Builds made without `VERSION` (local
  development builds) don't check automatically. While the repository is
  private the check can't see releases and stays silent.
- **Guest shuts down:** the app instance quits, like closing an app.

## Command line

Terrarium ▸ **Install Command Line Tool…** links `/usr/local/bin/terrarium` to
the app (it asks for an administrator password if that folder needs one).
Or link it yourself:
`ln -s /Applications/Terrarium.app/Contents/MacOS/Terrarium /usr/local/bin/terrarium`.

```
terrarium list [--json]             machines in ~/Machines (and elsewhere, via Spotlight)
terrarium start <machine> [--wait]  start it; --wait prints its IP once it's on the network
terrarium stop <machine> [--force]  shut down (power button); --force stops it at once
terrarium suspend <machine>         save its memory and quit, like quitting the app
terrarium ip <machine>              its address on the shared network
terrarium ssh <machine> [command]   log in with your SSH key, or run a command

terrarium new --list                the ready-made Linux systems
terrarium new debian --name Web --cpus 4 --memory 8 --wait
terrarium new ubuntu --desktop gnome --start
terrarium new --container nginx:latest --ports 8080:80 --start

terrarium snapshot take <machine> [name]
terrarium snapshot list <machine>
terrarium snapshot restore <machine> <snapshot> [--discard-current]
terrarium snapshot delete <machine> <snapshot>
```

`new` puts the machine in `~/Machines`, with the New Machine window's defaults
for anything you leave out. It asks for the password; scripts can pipe it in with
`--password-stdin`. `ssh` finds the account of ready-made Linux by itself; for others,
name it: `terrarium ssh --user sam <machine>`. `snapshot` works on running,
suspended and shut-down VMs, and `restore` saves the present first unless told not to.

`<machine>` is a name from `terrarium list` (any case) or a path to a `.terra`
file. Each machine still opens in its own window and Dock icon; `stop` and
`suspend` act on that window's machine and wait for it to finish. Exit codes:
0 done, 1 error, 2 timed out (for example a guest ignoring the power button),
64 usage. `ssh` exits with
the command's own code. For example, `terrarium start Debian --wait && terrarium ssh Debian`.

## Bundle layout

    config.json      cpus, memory, display, shared folders, image, ports…
    disk.img         sparse raw disk (VMs)
    efi.vars         EFI variables (Linux)
    seed.iso         cloud-init settings disc (ready-made Linux; holds a password hash)
    aux.img, hardware.model, machine.id   macOS VM identity
    state.vzsave     saved memory while suspended
    preview.png      last screen frame
    snapshots/       one folder each: copies of the above, and the memory

`config.json` can also be edited by hand while the machine is shut down.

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
