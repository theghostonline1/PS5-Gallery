# PS5 Gallery

[![Buy Me a Coffee](https://img.shields.io/badge/Buy_Me_a_Coffee-Support_this_project-8466FF?style=for-the-badge&logo=buymeacoffee&logoColor=white)](https://buymeacoffee.com/theghostonline) [![Ko-fi](https://img.shields.io/badge/Ko--fi-8466FF?style=for-the-badge&logo=kofi&logoColor=white)](https://ko-fi.com/theghostonline) [![Discord](https://img.shields.io/badge/Discord-theghostonline-8466FF?style=for-the-badge&logo=discord&logoColor=white)](https://discord.gg/PU9Er858Qp)

Look at your PS5's screenshots and clips on a Mac, a Windows PC or Linux, then
save them or send them to someone. No USB stick, no phone app, no PSN.

![PS5 Gallery on a Mac](docs/mac.jpg)

![PS5 Gallery on Windows](docs/windows.jpg)

## What works

- Every screenshot and clip on the console, sorted by day, with search and a
  filter for each game
- Clips play straight away, while they're still coming over, and you can skip
  through them
- Pick one or many, then share, save, copy or drag them out
- HDR screenshots and clips stay HDR, and come out in normal colours when you
  ask for that. The PS5 saves them as JPEG XR and VP9, which most apps can't open
- A small format that gets a clip under 10 MB, for Discord
- New captures can save themselves while the app is open, into a folder for each
  game if you like
- It only reads. The app can't delete or change anything on your PS5

**Sharing on a Mac.** Everything macOS has: AirDrop, Messages, Mail, Notes,
Photos, Freeform, Journal, Reminders, Shortcuts, and any app that adds itself to
the share menu. There's Open With too.

**Sharing on Windows.** The Windows share panel, with Nearby Sharing and your
apps, or send to a phone with a QR code.

**Sharing on Linux.** Send to a phone with a QR code, KDE Connect, email and
Bluetooth, whichever of them your system has.

## Requirements

- A jailbroken PS5 on your network with an FTP server running, like
  [ftpsrv](https://github.com/ps5-payload-dev/ftpsrv) or the one in etaHEN. The
  firmware doesn't matter: if FTP runs on it, this works. I use it on 14.23.
- A Mac with macOS 15 or later (Apple silicon or Intel), Windows 10 or 11
  (64-bit), or 64-bit Linux with glibc 2.35 or newer, so Ubuntu 22.04 and later

## Install

Get the file for your computer from the
[latest release](https://github.com/theghostonline1/PS5-Gallery/releases/latest).

**Mac.** Unzip `PS5-Gallery-macOS.zip` and drag PS5 Gallery to Applications. It
isn't signed by Apple, so the first time macOS refuses to open it. Go to
System Settings, Privacy & Security, scroll down and press **Open Anyway**. Or
run this once:

    xattr -dr com.apple.quarantine "/Applications/PS5 Gallery.app"

When it asks to find devices on your network, say yes. That's how it reaches the
PS5.

**Windows.** Run `PS5-Gallery-Windows-Setup.exe`, or unzip
`PS5-Gallery-Windows.zip` anywhere and start `PS5 Gallery.exe`. If SmartScreen
stops it, press More info, then Run anyway.

**Linux.** On Ubuntu, Debian and Mint, install `PS5-Gallery-Linux.deb`. Everywhere
else, make `PS5-Gallery-Linux.AppImage` executable and run it.

## Using it

Start the FTP server on your PS5, then open the app. It finds the console by
itself. If it doesn't, type in the address your FTP server shows.

Double-click a capture to see it large, or press Space or Enter. The arrow keys
go to the next one and Esc goes back. Click the round tick in the corner of a
capture to pick more than one.

The format menu sets how files are made when you share, save or copy them:

| | Screenshots | Clips |
| --- | --- | --- |
| **HDR** | JPEG that glows on HDR screens and looks right on others | HEVC, HDR10 |
| **Standard** | JPEG | H.264, plays anywhere |
| **Small** | JPEG | H.264, under 10 MB |
| **Original** | As on the PS5, usually JPEG XR | As on the PS5, usually WebM |

Standard uses the same colours the PS5 does when it makes its own SDR copies.

New captures save themselves once you switch that on in Settings. It looks for
them every two minutes, and only takes ones made after you switched it on.

## Building

The Mac app, on a Mac with Xcode's command line tools and nasm:

    tools/build-ffmpeg.sh ffmpeg-8.1.1.tar.xz
    ./build-app.sh

The Windows and Linux app, on the system it's for, with Node 24:

    tools/build-ffmpeg-desktop.sh linux desktop/build/linux        # or: windows desktop/build/win32, both on Ubuntu
    cd desktop
    npm ci
    npm run native                                                 # Windows only: the share panel
    npm run pack

`.github/workflows/build.yml` does all of it. It also makes up a PS5 with
`tools/make_standin.mjs` and `tools/fake_ps5.py`, runs the tests against it, and
clicks through the finished apps.

## Support

If PS5 Gallery saves you a trip with a USB stick, you can buy me a coffee.

<a href="https://buymeacoffee.com/theghostonline"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-violet.png" alt="Buy Me a Coffee" height="50"></a> <a href="https://ko-fi.com/theghostonline"><img src="https://raw.githubusercontent.com/theghostonline1/.github/main/assets/kofi-button.png" alt="Support on Ko-fi" height="50"></a>

Can't donate? A star or a bug report with your firmware and your computer's system helps too.
Every release gets posted on Discord, and it's the quickest place to get help: [join here](https://discord.gg/PU9Er858Qp).

## Credits

- Microsoft's jxrlib reads the PS5's HDR screenshots
- FFmpeg, x264 and x265 convert the clips
- Electron runs the Windows and Linux app
- John Törnblom's ftpsrv is the server I use on the console

Third-party components and their licences are in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

GPL-3.0-or-later, see [LICENSE](LICENSE).

## Disclaimer

Homebrew. Not affiliated with or endorsed by Sony.
