# How the Agentboard disk image looks when it opens. Read by dmgbuild in scripts/dmg.sh.
files = ["build/Agentboard.app"]
symlinks = {"Applications": "/Applications"}
icon = "build/Agentboard.app/Contents/Resources/Agentboard.icns"
background = "app/dmg.png"  # dmg@2x.png beside it is used on Retina screens
format = "UDZO"
window_rect = ((240, 240), (660, 440))
default_view = "icon-view"
show_status_bar = show_tab_view = show_toolbar = show_pathbar = show_sidebar = False
icon_size = 128
text_size = 13
icon_locations = {"Agentboard.app": (170, 200), "Applications": (490, 200)}
