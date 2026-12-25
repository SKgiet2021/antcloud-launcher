# Read by dmgbuild, see share.sh. "defines" holds the values given with -D.
app = defines["app"]
format = "ULFO"
filesystem = "APFS"
# The app installs itself when it is opened from here, so there is no Applications link.
files = [(app, "Antcloud.app"), defines["readme"]]
icon = defines["icon"]
background = defines["background"]
# The picture is 572 high. The title bar takes 32, and the path and status bars, which
# some people have on, 54 more: what matters in it ends at 500.
window_rect = ((240, 160), (720, 604))
default_view = "icon-view"
show_icon_preview = False
icon_size = 128
text_size = 13
icon_locations = {
    "Antcloud.app": (360, 166),
    "Read me first.txt": (616, 396),
}
