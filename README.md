# IP Menubar

Native macOS menu bar app that shows your public IP and country next to the VPN indicator.

Menu bar text looks like `🇳🇱 NL  185.199.108.153 = GH  18ms`. After a speed test it can also include `↓82M ↑12M`.

GitHub’s path is inferred locally: the hostname is resolved via Cloudflare DoH (`1.1.1.1`), then `route get` on that IP. This app never opens a TCP/TLS/API connection to GitHub and never uses your GitHub account. The public IP is then looked up on that same interface via geo APIs (ifconfig and backups), not via GitHub.

Ping and speed use **Speedtest.net / Ookla** servers chosen from your current public IP (the VPN egress city, e.g. London or Paris). Idle ping is HTTP latency to that server. Download/upload is a multi-connection test to the same server — on demand from the menu so it does not saturate the link every refresh. Set `speedTestSeconds` to auto-run (minimum 60).

## Install

Requires macOS 14+, Xcode / Swift, and network access to build.

```bash
./scripts/install.sh
```

This builds a release binary, installs `~/Applications/IP Menubar.app`, writes a default config if missing, and loads a LaunchAgent so it starts at login.

## Uninstall

```bash
./scripts/uninstall.sh
./scripts/uninstall.sh --purge   # also deletes config and logs
```

## Config

`~/.config/ip-menubar/config.json`

```json
{
  "enabled": true,
  "refreshSeconds": 60,
  "showFlag": true,
  "showCountryCode": true,
  "showIP": true,
  "showGitHub": true,
  "showPing": true,
  "showSpeed": true,
  "speedTestSeconds": 0
}
```

- `enabled: false` hides the menu bar item. The process stays running and watches this file, so flipping it back to `true` brings the item back without reinstalling.
- `refreshSeconds` is how often a lookup runs (minimum 2, maximum 3600). VPN connect/disconnect still refreshes immediately.
- Public IP is refreshed on a timer and when the network path changes (VPN connect/disconnect).
- `showGitHub` (default true) also probes the interface used to reach GitHub and shows that IP on the same menu bar. `= GH` means git/HTTPS to GitHub uses the same public IP; `≠ GH` means split tunnel / different path.
- `showPing` (default true) appends latency to the nearest Ookla/Speedtest server.
- `showSpeed` (default true) appends last download/upload after you run a speed test.
- `speedTestSeconds` (`0` = manual only). Full tests eat bandwidth; use the menu item, or set 300 for every 5 minutes.
- Lookup tries several free services in order (`ifconfig.co`, `ipwho.is`, `ipinfo.io`, `geojs`, `country.is`, Cloudflare trace, `myip.com`, `freeipapi`, `seeip`, `ipapi.co`). The first success wins. If all fail, the menu bar shows `failed` instead of the last IP.

Click the item for Web vs GitHub IPs, ping, last speed, Run Speed Test, Copy Web IP, Copy GitHub IP, Refresh, Open Config, Enabled, and Quit. Quit exits cleanly and does not come back until the next login (or until you run install / open the app again). Day-to-day hiding is `enabled`, not uninstall.
