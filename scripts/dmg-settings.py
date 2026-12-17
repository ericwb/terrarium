# dmgbuild settings for Terrarium's installer disk image: the usual Mac layout,
# Terrarium.app on the left, an Applications shortcut on the right, and an arrow
# background (scripts/make-dmg-background.swift). Run via scripts/make-dmg.sh.
import os.path

app = defines["app"]            # path to the built Terrarium.app
root = defines["root"]          # repo root

format = "UDZO"
filesystem = "HFS+"
files = [(app, "Terrarium.app")]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(root, "Resources", "Terrarium.icns")   # the mounted volume's icon
hide_extensions = ["Terrarium.app"]

background = os.path.join(root, "assets", "dmg", "background.tiff")
window_rect = ((200, 120), (640, 400))
default_view = "icon-view"
show_toolbar = False
show_status_bar = False
show_pathbar = False
show_sidebar = False
show_tab_view = False
show_icon_preview = False
include_icon_view_settings = True
arrange_by = None
icon_size = 128
text_size = 13
label_pos = "bottom"
icon_locations = {"Terrarium.app": (170, 190), "Applications": (470, 190)}
