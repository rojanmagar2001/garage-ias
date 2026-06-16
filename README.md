# Garage S3 + Garage UI + Caddy — Docker Swarm Stack

Single-node production setup for [Garage](https://garagehq.deuxfleurs.fr) S3
object storage with [Noooste Garage UI](https://github.com/Noooste/garage-ui)
behind Caddy automatic HTTPS.

## File Layout

```
.
├── docker-compose.yml   # Swarm stack definition
├── garage.toml          # Garage server configuration
├── garage-ui.yaml       # Garage UI configuration
├── Caddyfile            # HTTPS reverse proxy routes
├── setup.sh             # First-time bootstrap script
└── README.md
```

## VPS Assumptions

- Ubuntu VPS with Docker installed
- 4 CPU cores, 8GB RAM, 400GB+ storage
- DNS A/AAAA records pointing to the VPS:
  - `s3.hidcl.org.np`
  - `web.hidcl.org.np`
  - `garage-admin.hidcl.org.np`
- Public firewall allows only SSH plus HTTP/HTTPS:

```bash
sudo ufw allow OpenSSH
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw enable
```

## First-Time Deploy

```bash
# 1. Make sure this node is a Swarm manager
docker swarm init   # skip if already done

# 2. Run the setup script (generates secrets, deploys, assigns layout)
./setup.sh
```

The script will print your **admin token** on the first run — save it. It also
patches `garage.toml` for the Garage daemon and restricts that file to mode
`600`, so treat `garage.toml` as sensitive after setup.

It will also prompt you to set a **username and password for the Garage UI
login** (stored as Docker secrets, not in any tracked file). Re-running the
script asks whether to keep the existing credentials or replace them with a
new username/password — replacing only works if the stack isn't currently
running (`docker stack rm garage` first), since Swarm secrets can't be
removed while in use.

By default, the node capacity is assigned as `380G`, leaving headroom on a
400GB+ disk for the OS, Docker layers, logs, and Caddy data. Override it before
first deploy if needed:

```bash
GARAGE_CAPACITY=400G ./setup.sh
```

## Day-to-Day Operations

A `Makefile` wraps the commands below — run `make help` to see all targets.
Critical ones (e.g. `make rm`, which tears down the whole stack) ask for
confirmation before running.

```bash
# Check stack status
docker stack ps garage

# Tail logs
docker service logs -f garage_garage
docker service logs -f garage_garage-ui
docker service logs -f garage_caddy

# Run garage CLI (e.g. create a bucket)
docker exec $(docker ps -qf name=garage_garage) \
  /garage -c /etc/garage.toml bucket create my-bucket

# Create an access key
docker exec $(docker ps -qf name=garage_garage) \
  /garage -c /etc/garage.toml key create my-key

# Allow key access to bucket
docker exec $(docker ps -qf name=garage_garage) \
  /garage -c /etc/garage.toml bucket allow my-bucket \
    --key my-key --read --write

# Upgrade Garage (change image tag in docker-compose.yml first)
docker stack deploy -c docker-compose.yml garage
```

## Public Endpoints

| URL | Service |
|-----|---------|
| `https://s3.hidcl.org.np` | S3 API |
| `https://web.hidcl.org.np` | S3 static website endpoint |
| `https://garage-admin.hidcl.org.np` | Garage UI |

Only Caddy publishes host ports:

| Port | Service | Notes |
|------|---------|-------|
| 80 | Caddy | ACME HTTP challenge and HTTP to HTTPS redirects |
| 443 | Caddy | HTTPS for S3, S3 Web, and Garage UI |

Garage ports `3900`, `3902`, and `3903` are internal Docker overlay ports only.
The Admin API is not published on the VPS host.

## Large Uploads

Garage is configured with a 6GB memory limit and most of the 4 CPU cores. Garage
UI is configured with a 5GB request body limit so browser uploads above 2GB are
not rejected by the dashboard. For CLI and application uploads, prefer S3
multipart upload-capable clients.

## Expanding to Multiple Nodes Later

1. Add new nodes to the Swarm: `docker swarm join ...`
2. Bump `replication_factor` in `garage.toml`
3. Expose/allow Garage RPC port `3901` between nodes
4. Change `rpc_public_addr` from `127.0.0.1:3901` to the node's reachable IP
5. Assign layout capacity to each new node ID
6. Redeploy the stack

## Notes

- `setup.sh` owns first-run layout assignment. There is no separate init
  service, avoiding duplicate layout races.
- Docker Swarm secrets are used by services, but `garage.toml` is also patched
  with matching secrets because Garage and its CLI read that config directly.
- Caddy obtains and renews TLS certificates automatically. DNS must point to
  the VPS before first deploy.
- `s3.hidcl.org.np` is configured for path-style S3 access. Virtual-hosted
  bucket domains such as `bucket.s3.hidcl.org.np` require wildcard DNS and a
  Caddy DNS challenge setup for wildcard certificates.
