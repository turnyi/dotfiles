# Wi-Fi Manager (macOS)

One Tinycast command to find, join and leave Wi-Fi networks and measure their
speed. The Linux version is `../wifi`.

`npm install && npm run build:tinycast`, then in Tinycast Settings → Extensions →
Install New → Add from folder → `dist-tinycast/`. Building needs Xcode's command
line tools.

The first scan asks for location access for "Wi-Fi Manager", because macOS hides
network names without it. macOS may ask again after a rebuild.
