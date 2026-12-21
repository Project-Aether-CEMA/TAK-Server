# TAK Server Docker deployment

A small toolkit for deploying TAK Server Docker and managing client certificates and deployment packages.

## Features

- Interactive TAK Server setup with AMD64 and ARM64 architecture detection.
- Supports standard, hardened, and flat Docker release layouts detected by the installer.
- Generates server, CA, admin, and client certificates.
- Creates ATAK/iTAK client deployment packages and supports user certificate revocation.
- Includes cleanup and PostgreSQL configuration files.

## Confirmed to work with

| Device | Operating system | Docker | TAK Server release |
| --- | --- | --- | --- |
| Raspberry Pi 5 | Debian Bookworm (64-bit) | Yes | `takserver-docker-hardened-5.8` |

Other devices and releases have not yet been confirmed by this project.

## Prerequisites

- A supported 64-bit Linux host (Debian/Ubuntu/Raspberry Pi OS, Rocky Linux, or RHEL).
- Docker Engine and Docker Compose plugin (or legacy `docker-compose`).
- At least 4 GB RAM (8 GB recommended; ARM64 builds can need additional memory).
- At least 2 GB free disk space, plus space for the downloaded release and Docker build.
- Internet access to download the official release and build/pull its Docker images.
- `sudo` privileges.

The installer checks for and can install several host utilities (including `zip`, `unzip`, `openssl`, `curl`, and `iproute2`) when supported by the host package manager.

## Download the TAK Docker images

The official Docker release is distributed as a ZIP by the TAK Product Center; it is not a public Docker Hub image.

1. Create or sign in to your account at [tak.gov](https://tak.gov/).
2. Open **Products → TAK Server** and download the latest **TAKSERVER-DOCKER** release ZIP. Use the release that your account is authorized to access.
3. Copy the ZIP to the repository's `deployment/` folder on the Linux host. Keep the ZIP filename unchanged.
4. Run the installer from that folder as described below. It extracts the release and builds the Docker images locally.

## Install TAK Server

Clone the repository and enter the deployment folder:

```bash
git clone https://github.com/Project-Aether-CEMA/TAK-Server.git
cd TAK-Server/deployment
chmod +x deploy-tak.sh cleanup.sh tak-user-manager.sh
sudo ./deploy-tak.sh takserver-docker-X.X-RELEASE-XX.zip
```

Replace the example ZIP name with the exact file you downloaded. The installer prompts for server/certificate settings, extracts the release, builds the images, generates certificates, and starts the services. It prints the extracted release directory and important passwords at the end. Save those passwords securely; they are not displayed again.

### Server configuration prompts

Press **Enter** to accept a displayed default. Review these values carefully:

| Setting | What to enter / default | Guidance |
| --- | --- | --- |
| Server name | Hostname | Used in the server certificate and keystore filename. |
| Country | `GB` | Two-letter country code. |
| State, city, organisation, unit | `England`, `London`, `TAK`, `TAK` | Certificate identity fields; replace placeholders as appropriate. |
| Root and intermediate CA names | Generated if blank | Custom names are uppercased and spaces become hyphens. |
| Certificate password | `atakatak` | Change this default, especially outside a test environment. It protects client certificates and is needed for import. |
| Server IP/address | Detected host address | Confirm this is the address reachable by clients; do not leave `0.0.0.0` as a client address. |
| Certificate auto-enrollment | Yes | Choose according to your deployment policy. |
| Federation | No | Enable only if you intend to configure server-to-server federation. |

The database password is generated automatically and shown in the completion summary. Store both generated and chosen passwords securely.

## Check that the server has started

The installer waits for startup and reports whether the container became healthy. From the extracted release directory shown by the installer, check:

```bash
cd /path/to/takserver-docker-X.X-RELEASE-XX
docker compose ps
docker logs --tail 200 takserver
sudo ss -tlnp | grep -E ':(8089|8443|8446|9000|9001)\b'
docker exec takserver tail -n 50 /opt/tak/logs/takserver-api.log
```

Look for the TAK Server startup message (for example, `Started TAK Server` / `Server started`) and a listening TLS service on port `8089`. The Web UI is normally at `https://<server-address>:8443/Marti`. If startup fails, inspect `docker logs takserver` and the API log for configuration or certificate errors.

## Get the admin certificate for the Web UI

The installer creates `admin.p12` inside the running container. From the deployment folder, copy it to a protected location on the host:

```bash
cd /path/to/TAK-Server/deployment
docker cp takserver:/opt/tak/certs/files/admin.p12 ./admin.p12
chmod 600 admin.p12
```

Import `admin.p12` into the browser or operating-system certificate store used to access the Web UI. When prompted, enter the certificate password chosen during installation. Then browse to `https://<server-address>:8443/Marti` and accept/configure trust for the server certificate as appropriate. Treat `admin.p12` as a private credential: do not share it or commit it to Git.

## Manage users and ATAK/iTAK packages

Run `tak-user-manager.sh` from `deployment/` after the server is running. It reads the deployment configuration and talks to the `takserver` container. Each user should have a unique, simple name containing only letters, numbers, hyphens, or underscores.

### Create a user and generate a package

```bash
cd /path/to/TAK-Server/deployment
sudo ./tak-user-manager.sh create operator1
```

This creates a client certificate, registers the certificate with TAK Server as a standard user, and writes a deployment package under the extracted release's `user-packages/` directory. The filename is typically `<username>-<server-name>.dp.zip` (for example, `operator1-mytak.dp.zip`). The command prints the full path and certificate password. The ZIP contains the user's `.p12` certificate, the CA truststore, and a connection profile pointing to the configured server address on TLS port `8089`.

To create an administrator certificate for a user instead:

```bash
sudo ./tak-user-manager.sh create teamlead --admin
```

Keep the client certificate password available for the user during import. The generated certificate and package are credentials; distribute them only to the intended user over a secure channel.

### Import on ATAK or iTAK

Transfer the generated `.dp.zip` to the device using a secure method. On Android, place it somewhere the app can access (for example, the device's Downloads folder or an accessible SD-card location), then use the app's **Settings → Import → Local SD** flow to select the package. On iTAK/iOS, save the package in Files/Downloads and import it through the app's server/network import flow; the exact menu wording can vary by iTAK version. Enter the certificate password if prompted, then confirm the server connection profile uses the expected reachable address.

### List users and packages

```bash
sudo ./tak-user-manager.sh list
```

This lists client certificate files and the deployment ZIPs found in `user-packages/`. It is a filesystem-based view of certificates/packages, not a full database audit.

### Repackage an existing user

If the user's certificate already exists and you only need a fresh deployment ZIP (for example, after changing the server address), use:

```bash
sudo ./tak-user-manager.sh package operator1
```

This uses the existing certificate and current deployment settings. It does not create a new account/certificate. If a certificate already exists when running `create`, the script asks whether to regenerate it; answer no to keep it and package it again.

### Revoke a user's certificate

```bash
sudo ./tak-user-manager.sh delete operator1
```

Confirm the prompt to revoke the certificate on the server. Revocation does not remove or invalidate copies of ZIP files already delivered; securely delete or replace any previously distributed package as part of your credential-revocation process.

## Repository layout

```text
TAK-Server/
├── README.md
└── deployment/
    ├── deploy-tak.sh
    ├── tak-user-manager.sh
    ├── cleanup.sh
    ├── docker-compose.yml
    ├── postgresql.conf
    ├── CoreConfig.xml.template
    └── What_script_does.md
```


For the complete command reference and troubleshooting guide, see [User MAanager](./deployment/User%20MAanager).
