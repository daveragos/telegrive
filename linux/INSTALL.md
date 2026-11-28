# Telegrive for Linux (beta)

Works on 64-bit PCs (x86_64) with a recent Linux: Ubuntu 24.04 or newer,
Linux Mint 22+, Debian 13+, Pop!_OS 24.04, Fedora 39+, openSUSE Tumbleweed,
Arch, Manjaro and the like. Older systems (Ubuntu 22.04, Debian 12) aren't
supported in this beta.

Pick the one file for your system below. Each puts Telegrive in your apps
menu and brings what it needs along.

## Ubuntu, Mint, Debian, Pop!_OS, elementary, Zorin: the .deb

Double-click `telegrive_…_amd64.deb` and choose **Install**, or in a
terminal, in the folder you downloaded it to:

    sudo apt install ./telegrive_*_amd64.deb

To remove it: `sudo apt remove telegrive`.

## Fedora, openSUSE: the .rpm

Double-click `telegrive-….x86_64.rpm` and choose **Install**, or:

    sudo dnf install ./telegrive-*.x86_64.rpm       # Fedora
    sudo zypper install ./telegrive-*.x86_64.rpm    # openSUSE

If the install says `libmpv.so.2` is missing, enable RPM Fusion (Fedora) or
Packman (openSUSE) and try again. To remove it: `sudo dnf remove telegrive` or
`sudo zypper remove telegrive`.

## Arch, Manjaro, EndeavourOS: the .pkg.tar.zst

    sudo pacman -U telegrive-*-x86_64.pkg.tar.zst

To remove it: `sudo pacman -R telegrive`.

## Any other Linux: the AppImage

1. Download `Telegrive-…-x64.AppImage`.
2. Right-click it → **Properties** → **Permissions** → tick **Allow executing
   file as program** (or run `chmod +x Telegrive-*-x64.AppImage`).
3. Double-click it.

To have it in your apps menu, open it with Gear Lever or AppImageLauncher.

## Updating

Install the new version's file the same way; it replaces the old one and
keeps your sign-in and settings.

## Good to know

- Telegrive keeps its key in your system keyring (GNOME Keyring or KWallet).
  It is there on almost every desktop; if Telegrive says no keyring answered,
  log out and back in, or install `gnome-keyring`.
- Closing the window can keep Telegrive running in the tray to finish
  transfers and sync folders. On GNOME without the AppIndicator extension
  (stock Fedora, say) there is no tray, so closing the window quits.

## Reporting problems

Tell me your distribution and version, your desktop (GNOME, KDE, …), what
you did, and what happened. If you can, run Telegrive from a terminal
(`telegrive` once installed, or `./Telegrive-*-x64.AppImage`) and send the
text it prints.
