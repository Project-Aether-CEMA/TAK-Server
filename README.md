# TAK Server Docker - Unified Deployment

One-command TAK Server deployment that works on both **AMD64** (x86_64) and **ARM64** (aarch64/Raspberry Pi) systems.

## Features

- **Architecture auto-detection** - single script handles AMD64 and ARM64 with no manual configuration
- **Interactive setup wizard** - prompts for server name, certificate metadata, CA names, passwords
- **Logical PostgreSQL** - `wal_level = logical` enabled for replication and external service integration
- **User management** - create users, generate certificates, and package everything into a deployment ZIP with one command
- **ATAK/iTAK/WinTAK ready** - deployment ZIPs include connection profiles that import directly into TAK clients

## Prerequisites

- A Linux host: Debian, Ubuntu (including Raspberry Pi OS 64-bit), Rocky Linux, or RHEL
- Docker Engine with the `compose` plugin installed
- 4 GB RAM minimum (8 GB recommended, especially on ARM64)
- 2 GB free disk space minimum (more for ARM64 builds)
- An internet connection (for Docker image pulls during build)

The script runs a full preflight check before doing anything and will auto-install missing tools. If you want to install them in advance:

```bash
# Debian / Ubuntu / Raspberry Pi OS
sudo apt install unzip zip openssl curl sed grep iproute2 coreutils

# Rocky Linux / RHEL
sudo dnf install unzip zip openssl curl sed grep iproute coreutils
```

## Download the TAK Server Docker Release

Before running the deployment script you need the official TAK Server Docker release from the TAK Product Center.

1. Create a free account at [tak.gov](https://tak.gov) if you do not have one.
2. Log in and navigate to **Products > [TAK Server](https://tak.gov/products/tak-server)**.
3. Download the latest **TAKSERVER-DOCKER** release ZIP, for example `takserver-docker-5.5-RELEASE-58.zip`. The exact version number will change as new releases are published — always use the latest available.
4. Place the downloaded ZIP file in the root of this repository directory.

> **Note:** Both **standard** and **hardened** TAK Server Docker releases are supported. The deployment script automatically detects the Dockerfile layout inside the ZIP and selects the correct files for your architecture — no manual configuration needed.

## Installation

Clone this repository and place the TAK Server Docker ZIP inside it:

```bash
git clone https://github.com/Project-Aether-CEMA/TAK-Server.git
cd TAK-Server

# Make docker files executable 
sudo chmod +x <takserver-docker-X.X-RELEASE-XX.zip> deploy-tak.sh cleanup.sh

# Copy your downloaded release ZIP into this directory, then run:
sudo ./deploy-tak.sh <takserver-docker-X.X-RELEASE-XX.zip>
```

Replace `<takserver-docker-X.X-RELEASE-XX.zip>` with the actual filename of the release you downloaded.

### What the script does

The deployment runs through these stages in order:

1. **Preflight checks**
   - Verifies the script is running as root (`sudo`)
   - Detects CPU architecture (`amd64` or `arm64` via `uname -m`)
   - Detects the system package manager (`apt`, `dnf`, or `yum`)
   - Confirms Docker Engine and Compose are installed and the Docker service is running
   - Checks all required host tools (`unzip`, `zip`, `openssl`, `curl`, `sed`, `grep`, `ss`) and auto-installs any that are missing — prints a dependency status table showing what is present and what needs installing
   - Checks available disk space (warns below 2 GB)
   - Checks available RAM (warns below 3 GB, with an extra note for ARM64 builds)
   - Checks that the required TCP ports (5432, 8089, 8443, 8444, 8446, 9000, 9001) are not already in use

2. **Interactive configuration**
   - **Server name** — used in certificates and the hostname field (defaults to the system hostname)
   - **Certificate metadata** — Country, State, City, Organisation, Organisational Unit (these populate `cert-metadata.sh`)
   - **Root CA name** — name for the root Certificate Authority (leave blank for auto-generated)
   - **Intermediate CA name** — name for the issuing CA (leave blank for auto-generated)
   - **Certificate password** — password used for all `.p12` and `.jks` keystores (defaults to `atakatak`)
   - **Server IP** — the IP address clients will connect to (auto-detected from the default network interface)
   - **Certificate auto-enrollment** — whether to enable credential-based certificate enrollment on port 8446
   - **Federation** — whether to enable server-to-server federation on ports 9000/9001
   - A full **configuration summary** is displayed for review before anything is changed

3. **Extraction and build**
   - Extracts the TAK Server Docker release ZIP
   - Detects the Dockerfile layout automatically (architecture-split, hardened, or flat — see [Supported Release Layouts](#supported-release-layouts))
   - Generates a `docker-compose.yml` matched to the detected layout
   - Copies `postgresql.conf` and the populated `CoreConfig.xml` into the release directory
   - Writes a `.env` file with the detected architecture and generated database password
   - Updates `cert-metadata.sh` with the values entered during the wizard
   - Builds the Docker images using the correct Dockerfile for your release and architecture
   - Starts the containers (`tak-db` for PostgreSQL, `tak-server` for the TAK application)

4. **Certificate generation**
   - Creates the Root CA
   - Creates the Intermediate/Issuing CA
   - Creates the server certificate
   - Creates an `admin` client certificate and grants it administrator privileges
   - Restarts the TAK Server to load the new certificates and configuration

5. **Post-install**
   - Copies `tak-user-manager.sh` into the release directory for ongoing user management
   - Writes a `.tak-deploy.conf` file (permissions `600`) that the user manager reads
   - Displays a summary with the web UI URL, certificate locations, and all generated passwords

### Important notes

- The script must be run with `sudo`. It needs root to manage Docker containers and write to system directories.
- **Save the passwords** shown at the end of deployment. The PostgreSQL password and certificate password are only displayed once.
- The deployment log is written to `/tmp/tak-deploy-<timestamp>.log` for troubleshooting.
- If the script is interrupted, you can clean up with `docker compose down` from the extracted release directory and re-run.
- On **Raspberry Pi** or other ARM64 boards, the Docker image build may take 10-15 minutes due to compilation steps. Be patient.
- The script does not modify your system firewall. If you are running `ufw` or `firewalld`, you will need to open the required ports yourself (see [Ports](#ports) below).

## User Management

After deployment, use the user manager to create users and their deployment packages:

```bash
# Create a standard user (generates cert + deployment ZIP)
sudo ./tak-user-manager.sh create operator1

# Create an admin user
sudo ./tak-user-manager.sh create teamlead --admin

# List all users and packages
sudo ./tak-user-manager.sh list

# Repackage an existing user's certs into a fresh ZIP
sudo ./tak-user-manager.sh package operator1

# Revoke a user's certificate
sudo ./tak-user-manager.sh delete operator1
```

Each `create` command produces a `.dp.zip` file in the `user-packages/` directory containing:

| File | Purpose |
|------|---------|
| `<username>.p12` | Client certificate and private key |
| `truststore-<CA>.p12` | CA trust chain for server verification |
| `config.pref` | ATAK/iTAK/WinTAK connection profile (server address, port, cert paths) |
| `MANIFEST.xml` | Data package manifest for automatic import |

**To deploy to a TAK client:** transfer the `.dp.zip` to the device and import it via Settings > Import > Local SD. The connection profile and certificates are applied automatically.

## File Structure

```
TAK-Server/
├── deploy-tak.sh              # Main deployment script
├── cleanup.sh                 # Remove containers, volumes, and extracted dirs
├── tak-user-manager.sh        # User/certificate management
├── docker-compose.yml         # Reference compose (script generates one per layout)
├── postgresql.conf            # PostgreSQL config (wal_level=logical)
├── CoreConfig.xml.template    # Server config template
└── README.md
```

After deployment, the extracted release directory (e.g. `takserver-docker-5.5-RELEASE-58/`) will contain the running configuration, certificates, logs, and user packages.

## Supported Release Layouts

TAK Server Docker releases have shipped with different Dockerfile directory structures across versions. The deployment script detects and handles all three:

| Layout | Example release | Dockerfile paths |
|--------|----------------|------------------|
| **Architecture-split** | `takserver-docker-5.5-RELEASE-58` | `docker/amd64/Dockerfile.takserver`, `docker/arm64/Dockerfile.takserver` |
| **Hardened** | `takserver-docker-hardened-5.8-RELEASE-92` | `docker/Dockerfile.hardened-takserver`, `docker/Dockerfile.hardened-takserver-db` |
| **Flat** | Older/custom builds | `docker/Dockerfile.takserver`, `docker/Dockerfile.takserver-db` |

You do not need to know which layout your release uses — the script figures it out and generates the correct `docker-compose.yml` automatically.

## Cleanup

If a deployment fails or you want to start fresh, use the cleanup script:

```bash
# Standard cleanup — stops containers, removes volumes, deletes extracted directories
# Keeps Docker images cached so rebuilds are faster
sudo ./cleanup.sh

# Full cleanup — also removes Docker images and build cache
sudo ./cleanup.sh --all
```

The cleanup script will:
1. Stop and remove TAK Server containers (`takserver`, `takserver-db`)
2. Remove associated Docker networks and volumes
3. Delete all extracted release directories (`takserver-docker-*`)
4. Remove generated config files
5. With `--all`: remove TAK Docker images and prune the build cache

It will ask for confirmation before deleting anything, and separately prompts before removing `user-packages/` (which contains user certificate ZIPs you may want to keep).

## Docker Commands

All Docker commands should be run from inside the extracted release directory (the path is shown at the end of deployment).

```bash
cd /path/to/takserver-docker-X.X-RELEASE

# Stop the server
docker compose down

# Start the server
docker compose up -d

# View live logs
docker logs -f takserver

# Shell into the TAK Server container
docker exec -it takserver bash

# Shell into the database container
docker exec -it takserver-db bash
```

## PostgreSQL Logical Replication

The database is configured with `wal_level = logical`, enabling:

- Logical replication to external databases
- Change data capture (CDC) for external services
- Real-time event streaming from the `cot` database

This is set intentionally so that additional services (such as automated user provisioning or analytics) can subscribe to database changes without modifying the TAK Server itself.

Connect to the database directly:

```bash
docker exec -it takserver-db psql -U martiuser -d cot
```

## Ports

| Port | Protocol | Service |
|------|----------|---------|
| 5432 | TCP | PostgreSQL (internal, not exposed to host by default) |
| 8089 | TCP/TLS | Client connections (ATAK/iTAK/WinTAK) |
| 8443 | HTTPS | Web UI and API |
| 8444 | HTTPS | Federation HTTPS |
| 8446 | HTTPS | Certificate enrollment |
| 9000 | TCP | Federation v1 |
| 9001 | TCP | Federation v2 |

If exposing these ports to the internet, use a VPN or ensure your firewall rules are locked down. Not all ports run secure protocols.

## Troubleshooting

| Problem | Solution |
|---------|----------|
| `Permission denied` when running the script | Run with `sudo` |
| `Docker is not installed` | Install Docker Engine: https://docs.docker.com/engine/install/ |
| `Docker Compose is not available` | Install the compose plugin: `sudo apt install docker-compose-plugin` |
| Port already in use | Stop the conflicting service, or run `docker compose down` if a previous deployment is still running |
| Build fails on ARM64 | Ensure you have at least 4 GB free RAM and 2 GB free disk space |
| `Could not depsolve transaction` / openssl-libs filtered | Known UBI 10 issue — the script auto-patches Dockerfiles with `--nobest` to work around it. Update to the latest `deploy-tak.sh` |
| TAK Server not starting after build | Check logs: `docker logs takserver`. The most common cause is a misconfigured `CoreConfig.xml` — re-run the script |
| Certificates not working | Verify `cert-metadata.sh` values are correct. Country must be a valid 2-letter code |
| Cannot reach web UI | Check that port 8443 is open in your firewall and that you have imported `admin.p12` into your browser |
| `Dockerfile not found` during build | Your release uses a different Dockerfile layout than expected. Update to the latest `deploy-tak.sh` which auto-detects all layouts |

## Credits

Built from learnings of:
- [Cloud-RF/tak-server](https://github.com/Cloud-RF/tak-server) - Docker wrapper
- [myTeckNet/installTAK](https://github.com/myTeckNet/installTAK) - Installation wizard
