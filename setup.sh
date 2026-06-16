#!/usr/bin/env bash
# =============================================================================
# Garage Stack — First-Time Setup Script
# =============================================================================
# Run this ONCE before your first `docker stack deploy`.
# Safe to re-run: it checks before creating.
# =============================================================================
set -euo pipefail

STACK_NAME="garage"
COMPOSE_FILE="docker-compose.yml"
GARAGE_CONFIG="garage.toml"
DEFAULT_CAPACITY="380G"

# ---- Colours ----------------------------------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()    { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

# ---- Preflight checks -------------------------------------------------------
command -v docker  >/dev/null 2>&1 || error "docker not found"
command -v openssl >/dev/null 2>&1 || error "openssl not found"
[ -f "$COMPOSE_FILE" ] || error "Missing $COMPOSE_FILE"
[ -f "$GARAGE_CONFIG" ] || error "Missing $GARAGE_CONFIG"
[ -f "Caddyfile" ] || error "Missing Caddyfile"
[ -f "garage-ui.yaml" ] || error "Missing garage-ui.yaml"

docker info --format '{{.Swarm.LocalNodeState}}' 2>/dev/null | grep -q active \
  || error "This node is not part of a Docker Swarm. Run: docker swarm init"

# ---- Generate & store secrets -----------------------------------------------
create_secret() {
  local name="$1" value="$2"
  if docker secret inspect "$name" >/dev/null 2>&1; then
    warn "Secret '$name' already exists — skipping."
    return 1
  else
    printf '%s' "$value" | docker secret create "$name" -
    info "Secret '$name' created."
    return 0
  fi
}

if grep -q 'REPLACE_WITH' "$GARAGE_CONFIG"; then
  if docker secret inspect garage_rpc_secret >/dev/null 2>&1 || \
     docker secret inspect garage_admin_token >/dev/null 2>&1; then
    error "$GARAGE_CONFIG still has placeholders, but Docker secrets already exist. Remove/recreate the secrets or restore the matching config values before re-running."
  fi

  info "Generating first-run secrets..."
  RPC_SECRET=$(openssl rand -hex 32)
  ADMIN_TOKEN=$(openssl rand -base64 32 | tr -d '\n')

  create_secret garage_rpc_secret  "$RPC_SECRET"
  create_secret garage_admin_token "$ADMIN_TOKEN"

  info "Patching $GARAGE_CONFIG with generated secrets..."
  sed -i "s|REPLACE_WITH_openssl_rand_-hex_32|${RPC_SECRET}|g" "$GARAGE_CONFIG"
  sed -i "s|REPLACE_WITH_openssl_rand_-base64_32|${ADMIN_TOKEN}|g" "$GARAGE_CONFIG"
  chmod 600 "$GARAGE_CONFIG"
  info "$GARAGE_CONFIG patched and restricted to the current user."
else
  warn "$GARAGE_CONFIG already has secrets — skipping generation and patch."
  ADMIN_TOKEN="<existing token in $GARAGE_CONFIG>"
fi

# ---- Garage UI admin login credentials --------------------------------------
SETUP_UI_CREDS=true
if docker secret inspect garage_ui_admin_username >/dev/null 2>&1 && \
   docker secret inspect garage_ui_admin_password >/dev/null 2>&1; then
  read -rp "Garage UI admin login already exists. Replace it with a new username/password? [y/N]: " UI_CREDS_REPLACE
  if [[ "$UI_CREDS_REPLACE" =~ ^[Yy]$ ]]; then
    if docker secret rm garage_ui_admin_username garage_ui_admin_password >/dev/null 2>&1; then
      info "Removed existing Garage UI credentials."
    else
      error "Could not remove existing Garage UI credentials — they're likely in use by the running stack. Run 'docker stack rm ${STACK_NAME}', wait for it to stop, then re-run this script."
    fi
  else
    warn "Keeping existing Garage UI admin login."
    SETUP_UI_CREDS=false
  fi
fi

if [ "$SETUP_UI_CREDS" = true ]; then
  info "Setting up Garage UI admin login..."
  read -rp "  Admin username [admin]: " UI_ADMIN_USERNAME
  UI_ADMIN_USERNAME="${UI_ADMIN_USERNAME:-admin}"

  while true; do
    read -rsp "  Admin password: " UI_ADMIN_PASSWORD; echo
    read -rsp "  Confirm password: " UI_ADMIN_PASSWORD_CONFIRM; echo
    [ -n "$UI_ADMIN_PASSWORD" ] || { warn "Password cannot be empty."; continue; }
    [ "$UI_ADMIN_PASSWORD" = "$UI_ADMIN_PASSWORD_CONFIRM" ] && break
    warn "Passwords didn't match — try again."
  done

  create_secret garage_ui_admin_username "$UI_ADMIN_USERNAME"
  create_secret garage_ui_admin_password "$UI_ADMIN_PASSWORD"
fi

# ---- Create data directories on host ---------------------------------------
info "Creating data directories..."
mkdir -p /var/lib/garage/meta /var/lib/garage/data
info "Directories ready: /var/lib/garage/{meta,data}"

# ---- Deploy -----------------------------------------------------------------
info "Deploying stack '${STACK_NAME}'..."
docker stack deploy -c "$COMPOSE_FILE" "$STACK_NAME" --with-registry-auth

# ---- Wait for Garage container to be running --------------------------------
info "Waiting for garage container to start..."
GARAGE_CID=""
for i in $(seq 1 30); do
  GARAGE_CID=$(docker ps --filter "name=${STACK_NAME}_garage" --filter "status=running" -q | head -1)
  if [ -n "$GARAGE_CID" ]; then
    info "Container ready: ${GARAGE_CID}"
    break
  fi
  echo "    attempt $i/30 — waiting for container..."
  sleep 3
done
[ -n "$GARAGE_CID" ] || error "Garage container did not start within 90s. Check: docker stack ps ${STACK_NAME}"

# ---- Wait for Garage RPC to be ready ----------------------------------------
info "Waiting for Garage RPC to become ready..."
for i in $(seq 1 30); do
  if docker exec "$GARAGE_CID" /garage -c /etc/garage.toml node id -q >/dev/null 2>&1; then
    info "Garage RPC is ready."
    break
  fi
  echo "    attempt $i/30 — waiting for RPC..."
  sleep 3
done
docker exec "$GARAGE_CID" /garage -c /etc/garage.toml node id -q >/dev/null 2>&1 \
  || error "Garage RPC did not become ready within 90s."

# ---- Node layout setup ------------------------------------------------------
info "Checking node layout..."
if docker exec "$GARAGE_CID" /garage -c /etc/garage.toml status 2>&1 | grep -q 'NO ROLE ASSIGNED'; then
  info "Assigning layout to local node..."

  NODE_ID=$(docker exec "$GARAGE_CID" /garage -c /etc/garage.toml node id -q | cut -c1-16)
  info "Node ID: ${NODE_ID}"

  # Capacity: adjust -c to stay below available disk space.
  CAPACITY="${GARAGE_CAPACITY:-$DEFAULT_CAPACITY}"
  docker exec "$GARAGE_CID" /garage -c /etc/garage.toml \
    layout assign "$NODE_ID" --zone local --capacity "$CAPACITY"

  docker exec "$GARAGE_CID" /garage -c /etc/garage.toml \
    layout show

  docker exec "$GARAGE_CID" /garage -c /etc/garage.toml \
    layout apply --version 1

  info "Layout applied (capacity: ${CAPACITY})."
else
  warn "Node layout already assigned — skipping."
  docker exec "$GARAGE_CID" /garage -c /etc/garage.toml layout show
fi

# ---- Verify cluster status --------------------------------------------------
info "Cluster status:"
docker exec "$GARAGE_CID" /garage -c /etc/garage.toml status

info ""
info "======================================================"
info " Stack deployed and layout configured!"
info ""
info " Useful commands:"
info "   docker stack ps ${STACK_NAME}"
info "   docker service logs -f ${STACK_NAME}_garage"
info "   docker service logs -f ${STACK_NAME}_garage-ui"
info "   docker service logs -f ${STACK_NAME}_caddy"
info ""
info " Garage UI: https://garage-admin.hidcl.org.np"
info " S3 API:    https://s3.hidcl.org.np"
info " S3 Web:    https://web.hidcl.org.np"
info " Admin API: internal only on the Docker overlay network"
info ""
info " Admin token: ${ADMIN_TOKEN}"
info " Garage UI login: the username/password you just set (or previously set)"
info ""
info " Override capacity before running: GARAGE_CAPACITY=400G ./setup.sh"
info "======================================================"
