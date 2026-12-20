#!/bin/bash
# Install OpenWA (WhatsApp HTTP API gateway, github.com/rmyndharis/OpenWA)
# and run it in Docker with the published GHCR image.
#
# Env (all optional):
#   OPENWA_DIR   checkout / compose dir        (default /opt/openwa)
#   OPENWA_PORT  host port for API + dashboard (default 2785)
#   SERVER_IP    this server's LAN IP, where ERPNext listens (default: first of hostname -I).
#                Allowed as a webhook target so OpenWA can push chat events to ERPNext;
#                OpenWA's SSRF guard blocks private addresses otherwise.
#   SSRF_EXTRA_HOSTS  more webhook / media hosts to allow, comma- or space-separated
#                hostnames or IP addresses (no scheme, port or wildcard). Saved in
#                $OPENWA_DIR/.sspl-ssrf-extra-hosts; unset keeps the saved list, empty clears it.
#
# Options:
#   --ssrf-only  only change the SSRF_ALLOWED_HOSTS line of docker-compose.override.yml
#                (backed up first, every other line kept), recreate the container (no git
#                pull, no image pull), wait for /api/health and check the value the container
#                really has. OpenWA reads the list only at start and `docker restart` keeps the
#                old env, so the container is recreated; linked WhatsApp sessions drop briefly.
#                OpenWA must already be installed from $OPENWA_DIR.
#
# The first boot generates the admin API key and stores it at
# /app/data/.api-key inside the openwa-api container. This script never
# prints it — the Admin Panel's "Show API key" button reads it on demand, so
# it does not land in the job log on disk.

set -e

err()  { echo "❌ $*" >&2; exit 1; }
step() { echo ""; echo "════════════════════════════════════════"; echo " $*"; echo "════════════════════════════════════════"; }

OPENWA_DIR="${OPENWA_DIR:-/opt/openwa}"
OPENWA_PORT="${OPENWA_PORT:-2785}"
SERVER_IP="${SERVER_IP:-$(hostname -I | awk '{print $1}')}"
OPENWA_REPO="https://github.com/rmyndharis/OpenWA.git"
OPENWA_IMAGE="ghcr.io/rmyndharis/openwa:latest"
CONTAINER="openwa-api"
EXTRA_FILE="$OPENWA_DIR/.sspl-ssrf-extra-hosts"

SSRF_ONLY=0
case "${1:-}" in
    "") ;;
    --ssrf-only) SSRF_ONLY=1 ;;
    *) err "unknown option: $1" ;;
esac

# Hostnames or IP literals only: OpenWA ignores an entry with a scheme, port, path or
# wildcard. Prints the cleaned, de-duplicated, comma-joined list.
clean_hosts() {
    local h out="" list
    read -ra list <<< "${1//,/ }"   # read -a: no glob expansion of a stray *
    for h in "${list[@]}"; do
        h="${h#[}"; h="${h%]}"; h="${h,,}"
        case "$h" in
            *[!A-Za-z0-9._:-]*|-*|.*) err "SSRF host '$h': a hostname or IP address only (no http://, port, path or *)" ;;
        esac
        case ",$out," in *",$h,"*) ;; *) out="${out:+$out,}$h" ;; esac
    done
    echo "$out"
}

if [ "$SSRF_ONLY" -eq 1 ]; then
    step "Updating OpenWA's allowed webhook hosts"
else
    step "Installing OpenWA (WhatsApp API) in Docker"
fi

# ──────────────────────────────────────────────────────────── preflight checks
[ "$(id -u)" -eq 0 ] || err "This installer must be run as root (or with sudo)."
command -v docker >/dev/null || err "docker is not installed — install the ERPNext stack first."
docker compose version >/dev/null 2>&1 || err "docker compose plugin is missing."
command -v git >/dev/null || err "git is not installed."
case "$OPENWA_PORT" in ''|*[!0-9]*) err "OPENWA_PORT must be a number" ;; esac

# The compose file pins container_name openwa-api, so a second copy cannot
# run beside an existing one. If one is already running from another
# directory, leave it alone rather than recreating it on a different image.
if docker inspect "$CONTAINER" >/dev/null 2>&1; then
    existing_dir=$(docker inspect "$CONTAINER" \
        --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' 2>/dev/null || true)
    if [ -n "$existing_dir" ] && [ "$existing_dir" != "$OPENWA_DIR" ]; then
        [ "$SSRF_ONLY" -eq 1 ] && err "OpenWA runs from $existing_dir, not $OPENWA_DIR — its hosts are not managed here."
        echo "OpenWA is already installed on this server from $existing_dir."
        echo "Leaving it as it is. Use the panel's 'Show API key' button to read its key."
        exit 0
    fi
fi

# Check the extra hosts before touching anything. (err in a $(...) only ends the
# subshell, so test its status.)
if [ -n "${SSRF_EXTRA_HOSTS+x}" ]; then
    EXTRA_HOSTS=$(clean_hosts "$SSRF_EXTRA_HOSTS") || exit 1
    SAVE_EXTRA=1
else
    EXTRA_HOSTS=""
    if [ -f "$EXTRA_FILE" ]; then
        EXTRA_HOSTS=$(clean_hosts "$(cat "$EXTRA_FILE")") || exit 1
    fi
    SAVE_EXTRA=0
fi

# ──────────────────────────────────────────────────────────── source checkout
if [ "$SSRF_ONLY" -eq 1 ]; then
    [ -f "$OPENWA_DIR/docker-compose.override.yml" ] \
        || err "OpenWA is not installed in $OPENWA_DIR — install it first."
else
    # The compose file forwards an explicit env list, so it must match the image:
    # keep the checkout current on every (re)install.
    step "Fetching OpenWA into $OPENWA_DIR"
    if [ -d "$OPENWA_DIR/.git" ]; then
        git -C "$OPENWA_DIR" pull --ff-only
    else
        [ -e "$OPENWA_DIR" ] && [ -n "$(ls -A "$OPENWA_DIR" 2>/dev/null)" ] \
            && err "$OPENWA_DIR exists and is not an OpenWA checkout — move it away first."
        git clone --depth 1 "$OPENWA_REPO" "$OPENWA_DIR"
    fi
fi

# Saved only once the override holds the new list, so the panel's saved list never
# runs ahead of what OpenWA was given.
save_extra() {
    [ "$SAVE_EXTRA" -eq 1 ] || return 0
    if [ -n "$EXTRA_HOSTS" ]; then
        echo "$EXTRA_HOSTS" > "$EXTRA_FILE"
    else
        rm -f "$EXTRA_FILE"
    fi
}
ALLOWED=$(clean_hosts "$SERVER_IP,$EXTRA_HOSTS") || exit 1
echo "Allowed webhook hosts: $ALLOWED"

# ──────────────────────────────────────────────────────────── compose override
OVERRIDE="$OPENWA_DIR/docker-compose.override.yml"

if [ "$SSRF_ONLY" -eq 1 ]; then
    # Change only the SSRF_ALLOWED_HOSTS entry of openwa-api's environment (insert it
    # if missing); every other line and comment stays. Backup first, then an atomic
    # rename of a temp file in the same folder.
    step "Updating SSRF_ALLOWED_HOSTS in $OVERRIDE"
    backup="$OVERRIDE.bak.$(date +%Y%m%d_%H%M%S)"
    cp -p "$OVERRIDE" "$backup"
    echo "Backup: $backup"
    # Keep the five newest backups.
    ls -1t "$OVERRIDE".bak.* 2>/dev/null | tail -n +6 | while read -r old; do rm -f -- "$old"; done
    python3 - "$OVERRIDE" "$ALLOWED" <<'PYEOF'
import os, re, sys, tempfile
path, value = sys.argv[1], sys.argv[2]
lines = open(path).read().splitlines(keepends=True)
if lines and not lines[-1].endswith("\n"):
    lines[-1] += "\n"
ind = lambda l: len(l) - len(l.lstrip(" "))
skip = lambda l: not l.strip() or l.lstrip().startswith("#")
svc = next((i for i, l in enumerate(lines) if re.match(r"\s*openwa-api:\s*(#.*)?$", l)), None)
if svc is None:
    sys.exit("no openwa-api service in " + path)
end = next((j for j in range(svc + 1, len(lines))
            if not skip(lines[j]) and ind(lines[j]) <= ind(lines[svc])), len(lines))
done = False
for j in range(svc + 1, end):
    m = re.match(r"(\s*-\s*)SSRF_ALLOWED_HOSTS=", lines[j])
    if m:
        lines[j] = f"{m.group(1)}SSRF_ALLOWED_HOSTS={value}\n"
        done = True
        break
    m = re.match(r"(\s*)SSRF_ALLOWED_HOSTS\s*:", lines[j])
    if m:
        lines[j] = f'{m.group(1)}SSRF_ALLOWED_HOSTS: "{value}"\n'
        done = True
        break
if not done:
    env = next((j for j in range(svc + 1, end)
                if re.match(r"\s*environment:\s*(#.*)?$", lines[j])), None)
    if env is None:
        pad = " " * (ind(lines[svc]) + 2)
        lines[svc + 1:svc + 1] = [f"{pad}environment:\n", f"{pad}  - SSRF_ALLOWED_HOSTS={value}\n"]
    else:
        nxt = next((j for j in range(env + 1, end) if not skip(lines[j])), None)
        if nxt is not None and ind(lines[nxt]) > ind(lines[env]) and not lines[nxt].lstrip().startswith("-"):
            sys.exit("openwa-api environment is a map without SSRF_ALLOWED_HOSTS; add it by hand")
        pad = " " * (ind(lines[env]) + 2)
        lines.insert(env + 1, f"{pad}- SSRF_ALLOWED_HOSTS={value}\n")
st = os.stat(path)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix=".override.")
with os.fdopen(fd, "w") as f:
    f.writelines(lines)
os.chmod(tmp, st.st_mode & 0o7777)
os.chown(tmp, st.st_uid, st.st_gid) if os.geteuid() == 0 else None
os.replace(tmp, path)
PYEOF
    save_extra
    echo "Saved: SSRF_ALLOWED_HOSTS=$ALLOWED"

    # The env changed, so compose recreates the container. The API key and the
    # WhatsApp sessions live in volumes and survive; linked sessions reconnect.
    step "Recreating the OpenWA container"
    cd "$OPENWA_DIR"
    docker compose up -d --no-build openwa-api
    echo "Waiting for http://127.0.0.1:$OPENWA_PORT/api/health ..."
    healthy=0
    for _ in $(seq 1 45); do
        if curl -fsS -o /dev/null --max-time 3 "http://127.0.0.1:$OPENWA_PORT/api/health" 2>/dev/null; then
            healthy=1; break
        fi
        sleep 2
    done
    [ "$healthy" -eq 1 ] || err "OpenWA did not answer /api/health within 90 s — check: docker logs $CONTAINER"
    echo "Restarted: /api/health answers."
    effective=$(docker exec "$CONTAINER" printenv SSRF_ALLOWED_HOSTS 2>/dev/null || true)
    echo "Effective value in the container: ${effective:-<empty>}"
    [ "$effective" = "$ALLOWED" ] \
        || err "the container has '$effective', expected '$ALLOWED' — check $OVERRIDE"
    step "OpenWA allowed hosts updated: saved, restarted, effective value matches"
    exit 0
fi

# Run the published image instead of building from source, expose it on the
# LAN, and allow the dashboard over plain HTTP.
step "Writing docker-compose.override.yml"
cat > "$OVERRIDE" <<EOF
# Written by sspl_installation/Production Installation/install_openwa.sh
services:
  openwa-api:
    image: $OPENWA_IMAGE
    ports: !override
      - '0.0.0.0:${OPENWA_PORT}:2785'
    environment:
      - CSP_UPGRADE_INSECURE_REQUESTS=false
      # ERPNext on this same server receives the chat webhooks (SSPL WhatsApp Settings →
      # "ERPNext URL for OpenWA" = http://${SERVER_IP}:<ERPNext port>); the rest are
      # extra hosts set in the Admin Panel (saved in .sspl-ssrf-extra-hosts)
      - SSRF_ALLOWED_HOSTS=${ALLOWED}
EOF
save_extra

# ──────────────────────────────────────────────────────────── start
step "Pulling image and starting containers"
cd "$OPENWA_DIR"
docker compose pull openwa-api
# --no-build: a failed pull must fail here, not quietly build from source.
docker compose up -d --no-build

# ──────────────────────────────────────────────────────────── wait for key
step "Waiting for OpenWA to generate its API key"
for i in $(seq 1 90); do
    if docker exec "$CONTAINER" test -s /app/data/.api-key 2>/dev/null; then
        echo "API key generated."
        break
    fi
    [ "$i" -eq 90 ] && err "no API key after 3 minutes — check: docker logs $CONTAINER"
    sleep 2
done

step "OpenWA installed successfully!"
echo "Dashboard + API: http://<your-server-ip>:${OPENWA_PORT}"
echo "Swagger:         http://<your-server-ip>:${OPENWA_PORT}/api/docs"
echo "API key:         press 'Show API key' on the Installation page of the Admin Panel"
