# App icon

`source.png` is the original logo, from 23 October 2026: a rendered macOS-style tile with a shadow on a light ground. `cloudshelf-icon-1024.png` is the master every icon is made from. It is the tile cropped 6 px inside its edge, with the rounded corners filled by smearing the art's own edges outward (sky at the top, wood at the bottom), so masks on Android, iOS and the web show no grey corners.

Run `python3 tools/generate-app-icons.py` from the repository root after changing the master. It writes the Android launcher, adaptive, logo and web icons and the Mac AppIcon set. The monochrome Android icon (`app_icon_monochrome.xml`, a cloud over a shelf of five spines) is drawn by hand and needs updating separately.
