# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

This is **not an application codebase** — it's a Docker Swarm stack definition for a
single-node production deployment of [Garage](https://garagehq.deuxfleurs.fr) (S3-compatible
object storage), fronted by [Noooste Garage UI](https://github.com/Noooste/garage-ui) and
Caddy for automatic HTTPS. There is no build, lint, or test tooling; changes are made
directly to config/compose files and deployed via Docker Swarm.

## File layout

- `docker-compose.yml` — Swarm stack definition (3 services: `garage`, `garage-ui`, `caddy`)
- `garage.toml` — Garage server config, mounted read-only into the `garage` and `garage-ui`
  containers. Contains `rpc_secret` and `admin_token` after `setup.sh` patches it — **treat
  as sensitive, mode 600 on disk**.
- `garage-ui.yaml` — Garage UI config (CORS, session, body-size limits), mounted read-only
- `Caddyfile` — HTTPS reverse proxy routes for the three public hostnames
- `setup.sh` — idempotent first-time bootstrap: generates Docker secrets, patches
  `garage.toml` placeholders, deploys the stack, waits for Garage RPC, assigns/applies the
  initial single-node layout

## Architecture

- **Single Docker Swarm manager node.** Only `caddy` publishes host ports (80/443, `mode: host`).
  Garage's S3 API (3900), S3 Web (3902), and Admin API (3903) are reachable only on the
  `garage-internal`/`garage-public` overlay networks — never exposed directly to the VPS host.
- **Secrets flow through two paths that must stay in sync**: Docker Swarm secrets
  (`garage_rpc_secret`, `garage_admin_token`, created as `external: true` and consumed via
  `*_FILE` env vars) **and** the same values patched directly into `garage.toml`, because the
  Garage CLI (`/garage -c /etc/garage.toml ...`) reads the config file directly rather than
  Swarm secrets. `setup.sh` is the only thing that should perform this patch — there is no
  separate init service, specifically to avoid duplicate Swarm layout-assignment races.
- **Three public hostnames**, each routed by the Caddyfile to a different internal service/port:
  - `s3.hidcl.org.np` → `garage:3900` (S3 API, path-style only — virtual-hosted bucket
    subdomains would need wildcard DNS + a Caddy DNS challenge, not currently configured)
  - `web.hidcl.org.np` → `garage:3902` (S3 static website endpoint)
  - `garage-admin.hidcl.org.np` → `garage-ui:8080` (admin dashboard)
- **Resource limits are deliberately tuned for a 4 CPU / 8GB RAM VPS**: Garage gets most of
  the CPU/memory (6G limit) since it does the actual object storage work; Garage UI and Caddy
  get small slices. Garage UI's `max_body_size` (5GB) is set so browser uploads up to ~2GB
  aren't rejected by the dashboard before reaching Garage.
- **Single-node today, multi-node later.** `replication_factor = 1` and
  `rpc_public_addr = "127.0.0.1:3901"` only work because there's one node. Expanding requires
  bumping `replication_factor`, exposing RPC port 3901 between nodes, changing
  `rpc_public_addr` to a reachable IP, and assigning layout capacity per new node ID (see
  README "Expanding to Multiple Nodes Later").

## Common commands

```bash
# First-time deploy (after docker swarm init and DNS pointed at the VPS)
./setup.sh
GARAGE_CAPACITY=400G ./setup.sh   # override default 380G node capacity

# Day-to-day stack management
docker stack deploy -c docker-compose.yml garage   # deploy/redeploy (e.g. after image tag bump)
docker stack rm garage                              # remove the stack
docker stack ps garage                               # check task status

# Logs
docker service logs -f garage_garage
docker service logs -f garage_garage-ui
docker service logs -f garage_caddy

# Garage CLI (always via the running container, config path -c is required)
docker exec $(docker ps -qf name=garage_garage) /garage -c /etc/garage.toml status
docker exec $(docker ps -qf name=garage_garage) /garage -c /etc/garage.toml bucket create my-bucket
docker exec $(docker ps -qf name=garage_garage) /garage -c /etc/garage.toml key create my-key
docker exec $(docker ps -qf name=garage_garage) /garage -c /etc/garage.toml bucket allow my-bucket --key my-key --read --write
```

## Working in this repo

- `garage.toml` and `garage-ui.yaml` are mounted `:ro` into containers — config changes
  require a `docker stack deploy` redeploy to take effect, not just editing the file.
- Data lives on the host at `/var/lib/garage/meta` (small, critical, prefer SSD) and
  `/var/lib/garage/data` (bulk object data) — never delete these casually.
- Don't hardcode real secret values into tracked files; `garage.toml`'s `REPLACE_WITH_*`
  placeholders are only filled in locally by `setup.sh` and the file is then chmod 600.
