# dmgbuild settings for the frk DMG. release-macos-binary.sh passes binary,
# background and icon with -D. Positions must match background.py.
import os.path

binary = defines["binary"]  # noqa: F821 (dmgbuild provides defines)
name = os.path.basename(binary)

files = [binary]
symlinks = {"bin": "/usr/local/bin"}

format = "UDZO"
icon = defines["icon"]  # noqa: F821  the mounted disk's icon: the frk tag
background = defines["background"]  # noqa: F821
window_rect = ((200, 120), (660, 420))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 112
text_size = 13
icon_locations = {name: (170, 160), "bin": (490, 160)}
