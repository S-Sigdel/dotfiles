# Dotfiles (Arch Linux + Hyprland, macOS + Rift, managed with GNU Stow)

My personal configuration for an Arch Linux / Hyprland desktop and a MacBook.
The repo holds three Stow packages that each mirror `$HOME`:

- **`shared/`**: used on both machines (zsh, ghostty, nvim, fastfetch)
- **`linux/`**: Arch / Hyprland only
- **`mac/`**: macOS only (Rift tiling, Ghostty macOS overrides, Caps Lock → Esc)

---

## 📂 Layout

```
~/stow/config/              # this repo = the stow directory
├── shared/
│   ├── .zshrc              # one zshrc, per-OS bits in a `case "$OSTYPE"` block
│   └── .config/
│       ├── ghostty/        # config (+ `config-file = ?platform` per-OS include), shaders
│       └── nvim/  fastfetch/
├── linux/
│   ├── .config/
│   │   ├── hypr/           # Hyprland (Lua config), hyprlock, hyprpaper, scripts
│   │   │   ├── scripts/    # wallpaper, lock, recorder, battery, visualizer, brave theme, ...
│   │   │   ├── wallspill/  # Quickshell overlay: wallpapers "spill" in, live (video/gif) wallpapers
│   │   │   └── flip3d/     # Quickshell Vista-style Flip 3D window switcher
│   │   ├── waybar/         # status bar + scripts (power menu, ...)
│   │   ├── swaync/         # notification centre
│   │   ├── swayosd/        # volume / brightness OSD
│   │   ├── rofi/           # launcher + clipboard picker themes
│   │   ├── kitty/  cava/   # desktop audio visualizer (hypr/scripts/visualizer.sh)
│   │   ├── dunst/  flameshot/  satty/  gtk-3.0/
│   │   ├── systemd/user/   # waybar, swaync, battery-watch units
│   │   ├── brave-flags.conf
│   │   └── brave-theme/    # GENERATED (git-ignored) — see "Brave glass theme"
│   └── .local/
│       ├── bin/            # small helper scripts
│       └── share/          # .desktop overrides, icons, rofi themes
└── mac/
    ├── .config/
    │   ├── rift/           # config.toml: Rift tiles each macOS Space, Hyprland keybinds on ALT; desktop.pl + *.swift: glides, sending to Spaces, Space number in the menu bar
    │   └── ghostty/platform  # macOS font fallback, hidden titlebar, blur, quit on last window
    └── Library/LaunchAgents/local.capslock-to-escape.plist   # Caps Lock = Esc at every login
```

> The repo must be cloned to **`~/stow/config`**. A few scripts (e.g.
> `hypr/scripts/brave-theme.py`) refer to that path directly.

---

## 🚀 Setup

### Arch Linux

```bash
sudo pacman -S --needed git stow
git clone https://github.com/S-Sigdel/dotfiles.git ~/stow/config
cd ~/stow/config
stow -n -v -t ~ shared linux   # dry run: lists conflicts with files already in $HOME
stow -v -t ~ shared linux      # create the symlinks
```

If the dry run reports conflicts ("existing target is not owned by stow"),
back up / remove those files in `$HOME` first, or use `stow --adopt -t ~ shared linux`
to pull them into the repo and then `git diff` to review what changed.

Coming from the old single-package layout? Unlink it first:
`cd ~/stow && stow -D -t ~ config`, then run the two commands above.

Then enable the user services:

```bash
systemctl --user daemon-reload
systemctl --user enable --now waybar swaync battery-watch
```

### macOS

Homebrew needs admin once to install; nothing after that does. Apps go to
`~/Applications` so later updates need no admin either.

```bash
export HOMEBREW_CASK_OPTS="--appdir=$HOME/Applications"
brew install acsandmann/tap/rift
brew install --cask ghostty font-jetbrains-mono-nerd-font
brew install stow neovim zoxide fastfetch powerlevel10k
git clone --depth 1 https://github.com/ohmyzsh/ohmyzsh.git ~/.oh-my-zsh
git clone https://github.com/S-Sigdel/dotfiles.git ~/stow/config
cd ~/stow/config && stow -v -t ~ shared mac
rift service install && rift service start   # then allow rift in Privacy & Security → Accessibility
bash ~/stow/config/macos-defaults.sh          # ⌥1-0 Spaces shortcuts, trackpad, fixed Space order
```

Then create Desktops 2–10 (Mission Control → **+** at the top) and log out/in once.

**Workspaces are macOS Spaces** (Desktop 1–10), so switching slides natively;
Rift tiles inside each one (BSP, like dwindle) with window animations.

**Keys** (SUPER on Linux = ⌥ Option on the Mac): `⌥1-0` switch Space (macOS
shortcut), `⌥↩` terminal, `⌥Q` close, `⌥W` fullscreen, `⌥V` float, `⌥O`
toggle split, `⌥hjkl` focus, `⌥⇧hjkl` move, `⌥R` resize mode (hjkl, `=`
balance, Esc), `⌥Tab` cycle windows, `⌥E` Finder, `⌥D` apps, `⌥Z` tile this
Space on/off, `⌥⇧Y` lock, `⌥⇧C` reload. `⌥` + left/right drag moves/resizes a
window. `⌥⇧1-0` sends the window to that Space and follows it. `⌥⇧HJKL` moves
it within the Space, and H/L at the left or right edge carry it to the next
Space. `⌥H/L` at the edge hop to the nearest Space with windows.

These run `rift/desktop.pl`, which builds `desktop.swift` (private macOS API)
and keeps it running so keys react quickly. Windows glide if Rift has the Screen
Recording permission; without it they just jump.

**Trackpad:** 3 or 4 fingers left/right switch Spaces (native, follows your
fingers); 3 or 4 fingers up open Mission Control.

### Dependencies (Linux)

Hyprland (Lua config), hyprlock, hyprpaper, [awww](https://github.com/LGFae/awww)
(animated / live wallpapers; hyprpaper is the fallback), quickshell (`qs`), waybar,
swaync, swayosd, rofi, kitty, ghostty, cava, cliphist + wl-clipboard, grim, slurp,
imagemagick (`magick`), ffmpeg, jq, playerctl, python3, brave.

---

## 🔄 Updating

```bash
cd ~/stow/config && git pull
stow -v -R -t ~ shared linux   # on the Mac: shared mac
```

New files inside an already-linked directory (e.g. `~/.config/hypr` is one
symlink to the repo) show up immediately; restow is only needed for new
top-level entries.

---

## 🖼️ Wallpapers

`SUPER+Space` (`hypr/change_wall.sh`) cycles through `~/Pictures/wallpaper/main`
(images, `.gif`, `.mp4`, `.webm`). With awww installed the new wallpaper spills
in from the centre (`hypr/wallspill/`), live wallpapers keep playing and pause
while windows cover the desktop (`scripts/desktop-idle.sh`). Each change also
recolours the cava visualizer (`scripts/cava-colors.py`) and rebuilds the Brave
theme (`scripts/brave-theme.py`).

## 🌫️ Brave glass theme

Chrome/Brave themes can't be transparent, so `hypr/scripts/brave-theme.py` fakes
it: it renders the slice of the wallpaper behind Brave's tab strip and toolbar,
blurred and tinted, into an unpacked theme extension at
`~/stow/config/linux/.config/brave-theme/` (generated, git-ignored).

One-time setup: run it once (or change the wallpaper), then in Brave open
`brave://extensions`, enable **Developer mode**, **Load unpacked** and pick
`~/stow/config/linux/.config/brave-theme`.

**When it updates:** Brave only reads a theme from disk when it loads the
extension, i.e. at **startup** (or when you press ↻ on the theme in
`brave://extensions`). A wallpaper change rebuilds the files right away, but an
already-open Brave keeps the old look until it's restarted. There is no
extension API to reload another unpacked extension, and disabling + re-enabling
a theme makes Brave uninstall it, so this can't be pushed live.

`brave-flags.conf` holds Brave's command-line flags (currently `--disable-pinch`).

---

## 📜 License

MIT License

Copyright (c) 2025 Sakshyam Sigdel

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
