import AppKit

/// A desktop installed on a ready-made Linux machine's first boot.
enum Desktop: String, CaseIterable, Identifiable {
    case kde, gnome   // in the order the wizard shows them

    var id: String { rawValue }
    var name: String { self == .gnome ? "GNOME" : "KDE Plasma" }
    var detail: String { self == .gnome ? "Clean and focused" : "Familiar and customizable" }
    var logo: String { self == .gnome ? "gnome" : "kdeplasma" }
    var rgb: UInt32 { self == .gnome ? 0x4A86CF : 0x1D99F3 }

    /// The screenshot's file name in Resources/Desktops, without .jpg: "ubuntu-gnome".
    func previewName(on image: CloudImage) -> String {
        "\(image.id.prefix { $0 != "-" })-\(rawValue)"
    }

    /// This desktop as the distribution ships it.
    func preview(on image: CloudImage) -> NSImage? {
        guard let url = Self.previewDirectory?.appendingPathComponent(previewName(on: image) + ".jpg") else { return nil }
        if let cached = Self.previews.object(forKey: url as NSURL) { return cached }
        guard let shot = NSImage(contentsOf: url) else { return nil }
        Self.previews.setObject(shot, forKey: url as NSURL)
        return shot
    }

    nonisolated(unsafe) private static let previews = NSCache<NSURL, NSImage>()

    /// Where the screenshots live; the app bundle unless a test points elsewhere.
    nonisolated(unsafe) static var previewDirectory: URL? = Bundle.main.resourceURL?.appendingPathComponent("Desktops")

    /// Suggested when a desktop is chosen; a text login is happy with less.
    static let memoryGiB = 8

    /// The desktops Terrarium can set up on an image. Only tested pairs are offered.
    static func available(for image: CloudImage) -> [Desktop] {
        guard image.role == .plain else { return [] }
        switch image.family {
        case .debian, .redhat, .suse: return allCases
        case .alpine, .arch: return []
        }
    }

    /// The virtio console port the guest reports setup progress on.
    static let portName = "local.terrarium.setup"
    static let scriptPath = "/usr/local/lib/terrarium/setup-desktop.sh"
    static let logPath = "/var/log/terrarium-desktop.log"
    /// Exists once the desktop is installed, so a Finder copy (which repeats the
    /// first-boot setup) doesn't install it again.
    static let readyPath = "/var/lib/terrarium/desktop-ready"
    static let unitPath = "/etc/systemd/system/terrarium-desktop.service"
    /// Runs the script at every start until the desktop is installed, so a setup
    /// that was cut off (a forced stop, a lost network) picks up again. cloud-init
    /// alone would never repeat it.
    static let unit = """
    [Unit]
    Description=Install the desktop chosen in Terrarium
    ConditionPathExists=!\(readyPath)
    Wants=network-online.target
    After=network-online.target

    [Service]
    ExecStart=/bin/bash \(scriptPath)

    [Install]
    WantedBy=multi-user.target

    """

    /// Enterprise Linux ships only GNOME; KDE Plasma comes from EPEL, Fedora's
    /// add-on repository for it.
    func needsEPEL(on image: CloudImage) -> Bool {
        self == .kde && image.family == .redhat && image.id != "fedora"
    }

    /// openSUSE's cloud image skips recommended packages, which would leave a
    /// desktop without wallpaper or sound. Taking them all adds 1.5 GB (office,
    /// games, firmware), so the ones that matter are named here and below.
    private static let suseBasics = "wallpaper-branding-openSUSE pipewire pipewire-alsa pipewire-pulseaudio "
        + "wireplumber alsa-ucm-conf MozillaFirefox"

    private func packages(_ image: CloudImage) -> String {
        switch (self, image.family) {
        case (.gnome, .redhat) where image.id != "fedora": // CentOS leaves out the only font with the colon GNOME's clock uses.
            return "@gnome-desktop firefox google-noto-sans-mono-vf-fonts"
        case (.gnome, .redhat): return "@base-graphical @gnome-desktop firefox"
        case (.gnome, .suse):
            return """
            patterns-gnome-gnome_basic gdm nautilus gnome-console gnome-text-editor gnome-calculator gnome-software \
            gnome-backgrounds gnome-keyring gvfs gvfs-fuse xdg-user-dirs-gtk xdg-desktop-portal-gnome \
            gtk4-branding-openSUSE google-noto-sans-mono-fonts \(Self.suseBasics)
            """
        case (.kde, .suse):
            return """
            patterns-kde-kde_plasma sddm-qt6 konsole dolphin kate discover6 plasma6-nm plasma6-pa kscreen6 powerdevil6 \
            kwalletmanager xdg-desktop-portal-kde6 breeze6-wallpapers sddm-qt6-branding-openSUSE \
            plasma6-sddm-theme-openSUSE plasma6-branding-openSUSE plasma6-theme-openSUSE google-noto-sans-fonts \(Self.suseBasics)
            """
        case (.kde, .redhat): return "@base-graphical @kde-desktop firefox"
        case (.gnome, _):
            return image.id.hasPrefix("ubuntu") ? "ubuntu-desktop-minimal" : "gnome-core"
        case (.kde, _):
            return image.id.hasPrefix("ubuntu") ? "kde-plasma-desktop sddm sddm-theme-breeze konsole dolphin firefox"
                                                : "kde-plasma-desktop sddm sddm-theme-breeze konsole dolphin firefox-esr"
        }
    }

    /// Installs the desktop and its display manager. While it runs, the current
    /// step is repeated on the port, so the window can show it (and can tell if
    /// it stops). Messages: "step <percent or -> <text>", "ready", "failed".
    func script(for image: CloudImage) -> String {
        let install: String
        if image.family == .redhat {
            // EPEL's packages need some from CRB, which is off by default.
            let epel = !needsEPEL(on: image) ? "" : """
            dnf -y install epel-release dnf-plugins-core
            dnf config-manager --set-enabled crb

            """
            install = """
            \(epel)say - "Downloading \(name)…"
            dnf -y install \(packages(image)) spice-vdagent | tee >(watch_dnf)
            """
        } else if image.family == .suse {
            install = """
            export ZYPP_LOCK_TIMEOUT=600   # wait for other package work to finish
            zypper --non-interactive refresh
            say - "Downloading \(name)…"
            local code=0
            zypper --non-interactive install --auto-agree-with-licenses \
              \(packages(image)) spice-vdagent | tee >(watch_zypper) || code=$?
            # 102 and 103 mean "installed, now restart", which comes next anyway.
            case $code in 0|102|103) ;; *) return "$code" ;; esac
            """
        } else {
            install = """
            export DEBIAN_FRONTEND=noninteractive
            dpkg --configure -a || true   # after an earlier try was cut off
            apt-get update
            say - "Downloading \(name)…"
            # Connections die when the machine is suspended: notice soon, and try again.
            apt-get -y -o APT::Status-Fd=3 -o Acquire::Retries=5 -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20 \
              install \(packages(image)) spice-vdagent 3> >(watch_apt)
            """
        }
        return """
        #!/bin/bash
        # Written by Terrarium: installs \(name) on the first boot.
        set -euo pipefail
        [ ! -e \(Self.readyPath) ] || exit 0   # a copy of a finished machine
        exec >>\(Self.logPath) 2>&1
        PORT=/dev/virtio-ports/\(Self.portName)
        STEP=$(mktemp)
        say() { echo "step $1 $2" >"$STEP.new" && mv "$STEP.new" "$STEP"; }
        tell() { [ -e "$PORT" ] && echo "$1" >"$PORT" || true; }
        say - "Preparing to install \(name)…"
        ( set +e; while sleep 1; do tell "$(cat "$STEP")"; done ) 2>/dev/null &
        BEAT=$!
        finish() {
          code=$?
          trap - EXIT
          set +e   # report the outcome whatever happens here
          kill "$BEAT" 2>/dev/null; wait "$BEAT" 2>/dev/null
          rm -f "$STEP"
          if [ "$code" = 0 ]; then
            tell ready
            cloud-init status --wait >/dev/null 2>&1
            systemctl reboot
          else echo "failed with status $code"; tell failed
          fi
          exit "$code"
        }
        trap finish EXIT
        retry() { local i; for i in 1 2 3; do "$@" && return 0; echo "try $i failed: $*"; sleep 15; done; return 1; }

        # "dlstatus:3:41.2:…" while downloading, "pmstatus:pkg:41.2:…" while installing.
        watch_apt() {
          local line last="" now
          while IFS= read -r line; do
            [[ $line =~ :([0-9]+)\\.[0-9]+: ]] || continue
            case $line in
              dlstatus:*) now="${BASH_REMATCH[1]} Downloading \(name)…" ;;
              pmstatus:*) now="${BASH_REMATCH[1]} Installing \(name)…" ;;
              *) continue ;;
            esac
            [ "$now" = "$last" ] || { say "${now%% *}" "${now#* }"; last=$now; }
          done
        }
        # dnf counts packages: first the downloads, then the installation.
        # Fedora's dnf 5 starts lines with "[ 12/815]"; Enterprise Linux's dnf 4
        # starts downloads with "(12/815):" and ends installations with " 12/815".
        watch_dnf() {
          local line last="" now verb=Downloading
          while IFS= read -r line; do
            case $line in *"Running transaction"*) verb=Installing ;; esac
            [[ $line =~ ^[\\[\\(]\\ *([0-9]+)/([0-9]+)[]\\)] || $line =~ \\ ([0-9]+)/([0-9]+)\\ *$ ]] || continue
            [ "${BASH_REMATCH[2]}" -gt 0 ] || continue
            now="$((BASH_REMATCH[1] * 100 / BASH_REMATCH[2])) $verb \(name)…"
            [ "$now" = "$last" ] || { say "${now%% *}" "${now#* }"; last=$now; }
          done
        }
        # zypper names each package it fetches, then counts installations: "(12/397) Installing: …".
        watch_zypper() {
          local line last="" now total=0 got=0
          while IFS= read -r line; do
            if [[ $line =~ ([0-9]+)\\ new\\ package ]]; then total=${BASH_REMATCH[1]}; continue; fi
            if [[ $line == Preloading:* && $total -gt 0 && $got -lt $total ]]; then
              got=$((got + 1)); now="$((got * 100 / total)) Downloading \(name)…"
            elif [[ $line =~ ^\\(\\ *([0-9]+)/([0-9]+)\\)\\ Installing && ${BASH_REMATCH[2]} -gt 0 ]]; then
              now="$((BASH_REMATCH[1] * 100 / BASH_REMATCH[2])) Installing \(name)…"
            else continue; fi
            [ "$now" = "$last" ] || { say "${now%% *}" "${now#* }"; last=$now; }
          done
        }

        install_desktop() {
        \(install)
        }
        retry install_desktop

        say - "Finishing up…"
        systemctl set-default graphical.target
        for dm in gdm gdm3 sddm plasmalogin; do
          if systemctl cat "$dm.service" >/dev/null 2>&1; then systemctl enable "$dm.service" || true; break; fi
        done
        # AlmaLinux can end up with a mislabeled log folder, which SELinux then
        # denies to the service behind GNOME's power settings.
        if command -v restorecon >/dev/null; then restorecon -R /var/log || true; fi
        # The account already exists: skip GNOME's welcome questions.
        for home in /home/*; do
          user=$(basename "$home")
          install -d -o "$user" -g "$user" "$home/.config"
          echo yes >"$home/.config/gnome-initial-setup-done"
          chown "$user:$user" "$home/.config/gnome-initial-setup-done"
        done
        # KDE's own login screen, whichever theme the packages picked, without the
        # on-screen keyboard. And no KDE setup wizard: the account exists.
        for theme in breeze-openSUSE breeze; do
          [ -d "/usr/share/sddm/themes/$theme" ] || continue
          mkdir -p /etc/sddm.conf.d
          printf '[Theme]\\nCurrent=%s\\n[General]\\nInputMethod=\\n' "$theme" >/etc/sddm.conf.d/10-terrarium.conf
          break
        done
        touch /etc/plasma-setup-done
        # Ubuntu's desktop hands the network to NetworkManager; systemd-networkd's
        # "wait until online" would then hold up every start for two minutes.
        if grep -qs 'renderer: NetworkManager' /etc/netplan/*.yaml /usr/lib/netplan/*.yaml /run/netplan/*.yaml; then
          systemctl mask systemd-networkd-wait-online.service
        fi
        mkdir -p "$(dirname \(Self.readyPath))"
        touch \(Self.readyPath)

        """
    }
}

/// What the guest's setup script reports, one line at a time.
enum SetupMessage: Equatable {
    case step(String, fraction: Double?)
    case ready
    case failed

    init?(line: String) {
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 2).map(String.init)
        switch parts.first {
        case "step" where parts.count == 3:
            // Guest text goes on screen: keep it short.
            self = .step(String(parts[2].prefix(80)),
                         fraction: Double(parts[1]).flatMap { (0...100).contains($0) ? $0 / 100 : nil })
        case "ready": self = .ready
        case "failed": self = .failed
        default: return nil
        }
    }
}
