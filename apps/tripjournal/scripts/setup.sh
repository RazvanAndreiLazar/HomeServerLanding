#!/bin/bash
# Prepares and starts TripJournal. Run on the server; safe to run again.
#
#   ./scripts/setup.sh [DB_DATA_LOCATION] [TRIPJOURNAL_TAG]
#
#   1. creates .env from .env.example on the first run (database folder and image version from the
#      arguments or asked for; database password and encryption key generated)
#   2. checks that nothing else uses the project name or the port, and that Immich's network exists
#   3. creates the database folder and pulls the images
#   4. starts TripJournal, waits until it is ready and prints the tailscale serve command
# The Tailscale Service and the accounts are separate steps (see ../README.md). The gateway needs
# no change: TripJournal has its own login.
set -euo pipefail

app="$(cd "$(dirname "$0")/.." && pwd)"
cd "$app"
port=8780
immich_network=immich_default

# Replaces KEY=... in .env with KEY='value' (single quotes: literal for both bash and docker compose).
set_env() {
    local key=$1 value=$2 line tmp
    tmp=$(mktemp)
    while IFS= read -r line || [ -n "$line" ]; do
        if [[ $line == "$key="* ]]; then
            printf "%s='%s'\n" "$key" "$value"
        else
            printf '%s\n' "$line"
        fi
    done < .env > "$tmp"
    cat "$tmp" > .env
    rm -f "$tmp"
}

# Asks for a value with a default, unless one was given as an argument.
ask() {
    local prompt=$1 default=$2 given=${3:-} answer
    if [ -n "$given" ]; then printf '%s' "$given"; return; fi
    read -rp "$prompt [$default]: " answer
    printf '%s' "${answer:-$default}"
}

check_dir() {
    local name=$1 dir=$2
    if [[ $dir != /* ]]; then echo "$name must be an absolute path: $dir" >&2; exit 1; fi
    if [[ $dir == *"'"* ]]; then echo "$name must not contain a single quote" >&2; exit 1; fi
    case "$(realpath -m "$dir")" in
        "$(realpath -m "$app/../..")"*) echo "$name must be outside the repository: $dir" >&2; exit 1 ;;
    esac
}

# --- 1. .env ---------------------------------------------------------------
if [ ! -f .env ]; then
    db=$(ask "Database folder (DB_DATA_LOCATION; local disk, SSD preferred)" "/srv/app_dbs/tripjournal/postgres" "${1:-}")
    check_dir "Database folder" "$db"
    tag=$(ask "Image version (TRIPJOURNAL_TAG)" "$(sed -n 's/^TRIPJOURNAL_TAG=//p' .env.example)" "${2:-}")
    if [[ ! $tag =~ ^sha-[0-9a-f]{7}$ ]]; then
        echo "TRIPJOURNAL_TAG must be sha- and 7 characters of a commit: $tag" >&2; exit 1
    fi
    # A new .env means a new password and key, which don't fit a database that already exists.
    # The development database's folder would be caught here too.
    if [ -n "$(sudo find "$db" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
        echo "FAIL    $db is not empty, but there is no .env with its password and key." >&2
        echo "        Restore .env from the backup, or choose an empty folder." >&2
        exit 1
    fi

    echo
    echo "TRIPJOURNAL_TAG    $tag"
    echo "DB_DATA_LOCATION   $db"
    echo "POSTGRES_PASSWORD  generated, stored in .env"
    echo "ENCRYPTION_KEY     generated, stored in .env"
    read -rp "Write .env and continue? [y/N] " ok
    [[ $ok == [yY]* ]] || { echo "Nothing changed."; exit 1; }

    cp .env.example .env
    chmod 600 .env
    set_env TRIPJOURNAL_TAG "$tag"
    set_env DB_DATA_LOCATION "$db"
    set_env POSTGRES_PASSWORD "$(openssl rand -hex 24)"
    set_env ENCRYPTION_KEY "$(openssl rand -base64 32)"
    echo "ok      .env created"
elif [ $# -gt 0 ]; then
    echo "note    .env already exists, arguments ignored (edit .env to change the values)"
fi

set -a; . ./.env; set +a

# --- 2. nothing in the way? ----------------------------------------------------
# A clone of the TripJournal repository without COMPOSE_PROJECT_NAME=tripjournal-dev uses this
# project name too; starting here would replace its containers.
other=$(sudo docker ps -a --filter label=com.docker.compose.project=tripjournal \
    --format '{{.Label "com.docker.compose.project.working_dir"}}' | grep -vxF "$app" | sort -u || true)
if [ -n "$other" ]; then
    echo "FAIL    containers of a project called \"tripjournal\" were started from another folder:" >&2
    printf '%s\n' "$other" | sed 's/^/        /' >&2
    echo "        For development, set COMPOSE_PROJECT_NAME=tripjournal-dev in that folder's .env" >&2
    echo "        and recreate its containers (README, \"Next to development\")." >&2
    exit 1
fi

if [ -z "$(sudo docker compose ps -q --status running app 2>/dev/null)" ]; then
    in_use=$(sudo ss -Hlntp "( sport = :$port )")
    if [ -n "$in_use" ]; then
        echo "FAIL    port $port is already in use on the server:" >&2
        printf '%s\n' "$in_use" | sed 's/^/        /' >&2
        exit 1
    fi
    echo "ok      port $port is free"
fi

if sudo docker network inspect "$immich_network" >/dev/null 2>&1; then
    echo "ok      Docker network $immich_network"
else
    echo "FAIL    Docker network $immich_network not found. Start Immich first (apps/immich)." >&2
    exit 1
fi

# --- 3. folder, images ---------------------------------------------------------
# Only created when missing; Postgres sets up its own folder's permissions.
if sudo test -d "$DB_DATA_LOCATION"; then
    echo "keep    $DB_DATA_LOCATION"
else
    sudo mkdir -p "$DB_DATA_LOCATION"
    echo "ok      $DB_DATA_LOCATION created"
fi

sudo docker compose config > /dev/null
if ! sudo docker compose pull; then
    echo "FAIL    can't pull the images." >&2
    echo "        \"denied\" or \"unauthorized\": they are private; run 'sudo docker login ghcr.io' once with a" >&2
    echo "        GitHub token that has the read:packages scope." >&2
    echo "        \"manifest unknown\": there is no image with the tag $TRIPJOURNAL_TAG." >&2
    exit 1
fi

# --- 4. start --------------------------------------------------------------
sudo docker compose up -d
echo -n "wait    TripJournal "
ready=no
for _ in $(seq 60); do                       # answers 503 until the migrations have finished
    if curl -fsS --max-time 2 "http://127.0.0.1:$port/health/ready" >/dev/null 2>&1; then ready=yes; break; fi
    echo -n "."; sleep 2
done
echo
if [ $ready = no ]; then
    echo "FAIL    not ready after 2 minutes. Check: sudo docker compose logs app" >&2
    exit 1
fi

echo "ok      TripJournal is ready. Follow the log with: sudo docker compose logs -f app"
echo "Publish it in the tailnet (once):"
echo "  sudo tailscale serve --service=svc:tripjournal --https=443 http://127.0.0.1:$port"
echo "Then sign up yourself first: the first account becomes TripJournal's admin (README, step 4)."
