# TAK Server Docker - Unified Deployment

One-command TAK Server deployment that works on both **AMD64** (x86_64) and **ARM64** (aarch64/Raspberry Pi) systems.

## Features

- **Architecture auto-detection** - single script for AMD64 and ARM64
- **Interactive setup wizard** - prompts for server name, certificate metadata, CA names, passwords
- **Logical PostgreSQL** - `wal_level = logical` enabled for replication and external service integration
- **User management** - create users, generate certificates, and package everything into a deployment ZIP with one command
- **ATAK/iTAK/WinTAK ready** - deployment ZIPs include connection profiles that import directly into TAK clients

## Prerequisites

- Linux (Debian/Ubuntu, Rocky, RHEL, or ARM64 variants)
- Docker with `compose` plugin
- A TAK Server Docker release ZIP from [tak.gov](https://tak.gov/products/tak-server)
- 4GB+ RAM (8GB recommended)

## Quick Start

```bash
git clone <this-repo> && cd TAK-Testing

# Place your TAK Server Docker release ZIP in this directory
# e.g. takserver-docker-5.5-RELEASE-58.zip

sudo ./deploy-tak.sh takserver-docker-5.5-RELEASE-58.zip
```

The script will:
1. Detect your CPU architecture (AMD64/ARM64)
2. Check Docker and dependencies
3. Walk you through server configuration
4. Build and start the Docker containers
5. Generate all certificates
6. Display passwords and access details

## User Management

After deployment, use the user manager to create users and their deployment packages:

```bash
# Create a standard user (generates cert + deployment ZIP)
sudo ./tak-user-manager.sh create operator1

# Create an admin user
sudo ./tak-user-manager.sh create teamlead --admin

# List all users and packages
sudo ./tak-user-manager.sh list

# Repackage an existing user's certs
sudo ./tak-user-manager.sh package operator1

# Revoke a user's certificate
sudo ./tak-user-manager.sh delete operator1
```

Each `create` command produces a `.dp.zip` file in the `user-packages/` directory containing:
- Client certificate (`.p12`)
- CA truststore (`.p12`)
- ATAK connection profile (`config.pref`)
- Data package manifest (`MANIFEST.xml`)

Transfer this ZIP to the TAK client device and import it.

## File Structure

```
TAK-Testing/
├── deploy-tak.sh              # Main deployment script
├── tak-user-manager.sh        # User/certificate management
├── docker-compose.yml         # Unified compose (arch via env var)
├── postgresql.conf            # PostgreSQL config (wal_level=logical)
├── CoreConfig.xml.template    # Server config template
├── README.md
├── Cloud-RF/                  # Reference: Cloud-RF approach
└── MyTechNet/                 # Reference: MyTechNet installTAK
```

## Docker Commands

```bash
# Navigate to the extracted release directory shown at end of deploy
cd /path/to/takserver-docker-X.X-RELEASE

# Stop
docker compose down

# Start
docker compose up -d

# Logs
docker logs -f takserver

# Shell into container
docker exec -it takserver bash
```

## PostgreSQL Logical Replication

The database is configured with `wal_level = logical`, enabling:
- Logical replication to external databases
- Change data capture (CDC) for external services
- Real-time event streaming from the `cot` database

Connect to the database:
```bash
docker exec -it takserver-db psql -U martiuser -d cot
```

## Ports

| Port | Protocol | Service |
|------|----------|---------|
| 8089 | TCP/TLS  | Client connections (ATAK/iTAK/WinTAK) |
| 8443 | HTTPS    | Web UI / API |
| 8444 | HTTPS    | Federation HTTPS |
| 8446 | HTTPS    | Certificate enrollment |
| 9000 | TCP      | Federation v1 |
| 9001 | TCP      | Federation v2 |

## Credits

Built from learnings of:
- [Cloud-RF/tak-server](https://github.com/Cloud-RF/tak-server) - Docker wrapper
- [myTeckNet/installTAK](https://github.com/myTeckNet/installTAK) - Installation wizard
