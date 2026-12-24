# Distribution and container image logos

Single-color SVG logos from [Simple Icons](https://simpleicons.org) 16.41.0
(CC0 1.0 for the SVG data). The logos themselves are trademarks of their
projects; Terrarium shows them only to identify what a machine runs.
See each project's guidelines before using them elsewhere:

| Logo | Guidelines |
|---|---|
| Ubuntu | https://design.ubuntu.com/brand |
| Debian | https://www.debian.org/logos/ |
| Fedora | https://fedoraproject.org/wiki/Legal:Trademark_guidelines |
| AlmaLinux | https://almalinux.org/p/the-almalinux-os-trademark-usage-policy/ |
| Arch Linux | https://wiki.archlinux.org/index.php/DeveloperWiki:TrademarkPolicy |
| GitHub Actions | https://github.com/logos |
| Kali Linux | https://www.kali.org/docs/policy/trademark/ |
| openSUSE | https://en.opensuse.org/Portal:Artwork |
| GNOME | https://gitlab.gnome.org/Teams/Design/brand |
| KDE Plasma | https://kde.org/stuff/clipart/ |
| Python | https://www.python.org/community/logos/ |
| Node.js | https://nodejs.org/en/about/branding |
| Go | https://blog.golang.org/go-brand |
| Rust | https://www.rust-lang.org/policies/media-guide |
| Ruby | https://www.ruby-lang.org/en/about/logo/ |
| nginx | https://www.nginx.com/press/ |
| Caddy | https://caddyserver.com |
| Rocky Linux, CentOS, Alpine Linux, Linux Mint | the projects' websites |

`scripts/make-logos.swift` renders them into `Resources/Logos/*.png`.

## Desktop previews

`Resources/Desktops/*.jpg` are screenshots of ready-made Terrarium machines
(Ubuntu 26.04, Debian 13, Fedora, AlmaLinux 10, Rocky Linux 10, CentOS
Stream 10, openSUSE Tumbleweed), scaled to 660 pixels wide. The wallpapers, icons and logos in them
belong to those projects, GNOME and KDE, and keep their own licenses. To replace one, keep its file name:
`<distribution>-<gnome or kde>.jpg`.
