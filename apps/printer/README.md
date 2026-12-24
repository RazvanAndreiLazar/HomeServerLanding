# Printer

Scan and print from the browser with the home printer. It has its own address,
`https://printer.<tailnet>.ts.net/`, as a Tailscale Service.

It is our own app, OCDocumentScanner. It runs from **its own repository**, next to this one,
not from this folder: only the tile, the Tailscale Service and these notes belong here.

```
https://printer.<tailnet>.ts.net/   tailscale serve --service=svc:printer → 127.0.0.1:8000 (the app)
https://<SCANNER_DOMAIN>/           home network only: the app's own Caddy on LAN_IP:443 → 127.0.0.1:8000
```

| Piece | Where |
|---|---|
| Containers, settings | OCDocumentScanner repository: `docker-compose.yaml`, `.env` (compose project `ocdocumentscanner`) |
| Saved printers, settings, scans | `DATA_LOCATION` in that `.env` |
| Landing page tile | `web/apps.json` (entry `printer`) |

## Who gets in

**There is no login.** Every device that reaches the address can scan, print, download the latest scan
and delete saved printers. Being logged in on the landing page makes no difference, and the tile is
shown to everyone, guests included.

To limit it to some devices, replace the "allow all" policy in the Tailscale admin console with grants
per service (`svc:printer`, see [setup step 1](../../docs/setup.md#1-prepare-tailscale-for-named-services)).
Never expose it to the internet.

## 1. Tailscale Service

Admin console → Services → Advertise → Define a Service: name `printer`, endpoint `tcp:443`,
tag `tag:server-svc` (needs [setup step 1](../../docs/setup.md#1-prepare-tailscale-for-named-services)).

## 2. Publish it

The app must be running (its repository's README has the setup). Then:

```bash
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8000/     # 200: the app answers
sudo tailscale serve --service=svc:printer --https=443 http://127.0.0.1:8000
sudo tailscale serve status
```

If the service shows "Pending approval" in the admin console, approve it once.

If `WEB_ALLOWED_HOSTS` is set in the app's `.env` (by default it isn't), add
`printer.<tailnet>.ts.net` to it. Otherwise the app refuses the new address.

## Backup

The [nightly backup](../../backup/README.md) covers it as long as `DATA_LOCATION` is under `/srv/data`
and the repository, with its `.env`, under `/home`.

## Notes

- **The DuckDNS name doesn't work through AdGuard.** AdGuard answers `0.0.0.0` for it, most likely
  because of *HaGeZi's DynDNS Blocklist* (`apps/adguard/scripts/configure.sh`). `http://printer.lazar`
  redirects to that name, so it fails too. The Tailscale address isn't affected. To use the DuckDNS name
  as well, add a DNS rewrite for it to `LAN_IP`, next to the one for `printer.lazar`.
- `http://<LAN_IP>:8080/` opens the app on the home network without DNS or Tailscale.
- The Tailscale address skips the app's own Caddy, and with it the headers that stop other sites from
  showing the app in a hidden frame, and the early stop for uploads over 51 MB. The app itself still
  refuses requests from other sites and files over 50 MiB.
- It must stay at the root of its own address; it doesn't work under a path of the main one.
- The status dot shows that the app answers, not that the printer is on.
