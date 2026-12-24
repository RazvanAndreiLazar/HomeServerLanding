# TripJournal

Trips on a map: stops, routes and photos, which stay in Immich (TripJournal only stores references to
them). It runs from this folder's `docker-compose.yml` and has its own address,
`https://tripjournal.<tailnet>.ts.net/`, as a Tailscale Service.

TripJournal is our own app ([source](https://github.com/RazvanAndreiLazar/TripJournal)), deployed here
as a pre-release from its published images. It has **its own login and no single sign-on** (no OpenID
Connect support yet), so nothing in `gateway/` belongs to it: no Authelia client, no host name in
`gateway/.env`.

```
https://tripjournal.<tailnet>.ts.net/   tailscale serve --service=svc:tripjournal → 127.0.0.1:8780 → app:8080
                                          app → db:5432 (compose network)
                                          app → immich-server:2283 (Immich's network, immich_default)
```

| Piece | Where |
|---|---|
| Containers, settings | `apps/tripjournal/docker-compose.yml`, `.env` (from `.env.example`, not committed) |
| Database (PostgreSQL 18 with PostGIS) | `DB_DATA_LOCATION`, e.g. `/srv/app_dbs/tripjournal/postgres` |
| Landing page tile | `web/apps.json` (entry `tripjournal`) |

The app container keeps no data. It applies its database migrations and loads its country data when it
starts.

## Who gets in

- **The address** can be opened by every device in the tailnet, and the tile is shown to everyone,
  guests included. Being logged in on the landing page makes no difference.
- **An account** is created in TripJournal itself, with an API key from the person's own Immich
  account. So only people with an Immich account can sign up, and only while
  `ALLOW_REGISTRATION=true`.
- **The admin** is the first account created. Sign up yourself before telling anyone about the app.

Keep it inside the tailnet: this pre-release hasn't been through its security hardening yet
(TripJournal ticket TJ-081).

## 1. Tailscale Service

Admin console → Services → Advertise → Define a Service: name `tripjournal`, endpoint `tcp:443`,
tag `tag:server-svc` (needs [setup step 1](../../docs/setup.md#1-prepare-tailscale-for-named-services)).

## 2. Start TripJournal

Immich must be running (3.x). The images are private, so log in to GitHub's registry once, with a
token that has the `read:packages` scope. Use `sudo`, like for the other commands: root has its own login.

```bash
sudo docker login ghcr.io
cd apps/tripjournal
./scripts/setup.sh /srv/app_dbs/tripjournal/postgres
sudo docker compose logs -f app
```

The argument is the database folder, an absolute path outside the repository; leave it out to be
asked. A second argument chooses the image version (default: the one in `.env.example`). The script

1. writes `.env` (after showing a summary), with a generated database password and `ENCRYPTION_KEY`,
2. checks that port 8780 is free, that Immich's network exists and that no other compose project is
   called `tripjournal` (see [Next to development](#next-to-development)),
3. creates the database folder and pulls the images,
4. starts TripJournal and waits until it is ready.

Running it again reuses `.env`.

## 3. Publish it

```bash
sudo tailscale serve --service=svc:tripjournal --https=443 http://127.0.0.1:8780
sudo tailscale serve status
```

If the service shows "Pending approval" in the admin console, approve it once.

## 4. Create the accounts

You first (the first account becomes the admin), then each family member:

1. In Immich: Account Settings → API Keys → New API Key, with the permissions `user.read`,
   `asset.read` and `asset.view`. Copy the key.
2. Open `https://tripjournal.<tailnet>.ts.net/`, sign up and paste the key.

When everyone has an account, close sign-up: set `ALLOW_REGISTRATION=false` in `.env`, then
`sudo docker compose up -d` (a `restart` doesn't read `.env` again). Open it again the same way for a
new family member.

## Logout

Only TripJournal's own logout ends its session (30 days, renewed with use). The landing page's
"Log Out" can't: TripJournal refuses logout requests coming from another address, so its entry in
`web/apps.json` has no `logoutUrl`.

## Backup

The [nightly backup](../../backup/README.md) covers it without changes: it dumps the database container
(`tripjournal-db-1`) and copies this folder's `.env`. The `ENCRYPTION_KEY` in there matters: without it
everyone has to enter their Immich key again.

By hand, e.g. before an upgrade (in `apps/tripjournal`; keep the file out of the repository):

```bash
sudo docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > ~/tripjournal.dump
```

To restore that file, which **replaces everything in the current database**:

```bash
sudo docker compose stop app
sudo docker compose exec -T db sh -c 'dropdb -U "$POSTGRES_USER" --maintenance-db=postgres "$POSTGRES_DB" && createdb -U "$POSTGRES_USER" --maintenance-db=postgres "$POSTGRES_DB"'
sudo docker compose exec -T db sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --exit-on-error' < ~/tripjournal.dump
sudo docker compose up -d
```

## Upgrade and roll back

Every merge to TripJournal's `main` publishes both images as `sha-<first 7 characters of the commit>`,
once its CI run has passed. To print the newest one, in the TripJournal repository:

```bash
git fetch origin && echo "sha-$(git rev-parse --short=7 origin/main)"
```

1. Back up the database by hand (above).
2. Set `TRIPJOURNAL_TAG` in `.env`.
3. `sudo docker compose pull && sudo docker compose up -d`
4. `curl -i http://127.0.0.1:8780/health/ready` answers `503` until the migrations have finished,
   then `200`.

Migrations can't be undone. To roll back, set the old `TRIPJOURNAL_TAG`, then restore the dump from
before the upgrade.

## Next to development

TripJournal is also developed on this machine. Compose tells the two apart only by project name:

| | Development (TripJournal repository) | Here |
|---|---|---|
| Compose project | `tripjournal-dev`, from `COMPOSE_PROJECT_NAME` in its `.env` | `tripjournal`, from `name:` in `docker-compose.yml` |
| Database container | `tripjournal-dev-db-1` | `tripjournal-db-1` |
| Database folder | `/srv/app_dbs/tripjournal-dev/postgres` | `/srv/app_dbs/tripjournal/postgres` |

- **Every clone needs `COMPOSE_PROJECT_NAME=tripjournal-dev` in its `.env`**, which git doesn't copy.
  Without it, `docker compose` in the clone acts on the containers here.
- **Never share a database folder** between the two: two PostgreSQL servers on one folder can corrupt it.
- In the TripJournal repository, start only the database (`docker compose -f docker-compose.yml -f
  docker-compose.dev.yml up -d db`). A plain `docker compose up` also starts an app on port 8780, the
  port used here.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `network immich_default … could not be found` | Immich was never started, or its network has another name (`sudo docker network ls`) |
| `denied` or `unauthorized` on `pull` | No `sudo docker login ghcr.io`, or the token lacks `read:packages` |
| `manifest unknown` on `pull` | Wrong tag, or CI hasn't published that commit |
| The app keeps restarting | A setting is missing or invalid, or a migration failed: `sudo docker compose logs app` |
| The log says Immich is not reachable yet | Immich is down, or `IMMICH_URL` is wrong (`localhost` doesn't work) |
| Password errors from the database | `POSTGRES_PASSWORD` was changed after the database was created. Put the old value back |
| The app is empty after a change | `DB_DATA_LOCATION` points to a new folder; PostgreSQL creates an empty database there without a warning |

## Notes

- The app is attached to Immich's network, so `docker compose down` in `apps/immich` stops Immich but
  can't remove the network while TripJournal runs. That is harmless; stop TripJournal first only if
  the network has to be recreated.
- It must stay at the root of its own address; it doesn't work under a path of the main one.
- The base maps come from `tiles.versatiles.org`, loaded by the browser. That server sees which map
  areas are viewed. Change `MAP_STYLE_URL` and `MAP_DARK_STYLE_URL` in `.env` to use another one.
