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