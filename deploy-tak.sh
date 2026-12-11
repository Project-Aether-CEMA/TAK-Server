#!/bin/bash
#===============================================================================
# TAK Server Docker Deployment Script
# Unified installer for AMD64 and ARM64 architectures
#
# Usage: sudo ./deploy-tak.sh <takserver-docker-X.X-RELEASE.zip>
#===============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOGFILE="/tmp/tak-deploy-$(date +%Y%m%d-%H%M%S).log"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

log()  { echo -e "[$(date +%T)] $*" | tee -a "$LOGFILE"; }
info() { echo -e "${CYAN}[INFO]${NC} $*" | tee -a "$LOGFILE"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*" | tee -a "$LOGFILE"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*" | tee -a "$LOGFILE"; }
err()  { echo -e "${RED}[ERROR]${NC} $*" | tee -a "$LOGFILE"; }

abort() {
    err "$1"
    echo -e "${RED}Deployment aborted. See log: ${LOGFILE}${NC}"
    exit 1
}

#===============================================================================
# PREREQUISITE CHECKS
#===============================================================================

# Detect package manager once — used by install_packages and check_dependencies
detect_package_manager() {
    if command -v apt-get &>/dev/null; then
        PKG_MGR="apt"
    elif command -v dnf &>/dev/null; then
        PKG_MGR="dnf"
    elif command -v yum &>/dev/null; then
        PKG_MGR="yum"
    else
        PKG_MGR="none"
    fi
}

install_packages() {
    local pkgs=("$@")
    case "$PKG_MGR" in
        apt)
            apt-get update -qq 2>&1 | tee -a "$LOGFILE"
            apt-get install -y -qq "${pkgs[@]}" 2>&1 | tee -a "$LOGFILE"
            ;;
        dnf)
            dnf install -y -q "${pkgs[@]}" 2>&1 | tee -a "$LOGFILE"
            ;;
        yum)
            yum install -y -q "${pkgs[@]}" 2>&1 | tee -a "$LOGFILE"
            ;;
        *)
            return 1
            ;;
    esac
}

check_root() {
    if [[ $EUID -ne 0 ]]; then
        abort "This script must be run as root (use sudo)."
    fi
}

detect_arch() {
    local machine
    machine=$(uname -m)
    case "$machine" in
        x86_64|amd64)   TAK_ARCH="amd64" ;;
        aarch64|arm64)   TAK_ARCH="arm64" ;;
        *)               abort "Unsupported architecture: $machine" ;;
    esac
    ok "Architecture detected: ${TAK_ARCH}"
}

check_docker() {
    if ! command -v docker &>/dev/null; then
        abort "Docker is not installed. Install Docker first: https://docs.docker.com/engine/install/"
    fi
    if ! docker compose version &>/dev/null 2>&1; then
        if ! docker-compose version &>/dev/null 2>&1; then
            abort "Docker Compose is not available. Install the docker-compose-plugin."
        fi
        COMPOSE_CMD="docker-compose"
    else
        COMPOSE_CMD="docker compose"
    fi
    if ! systemctl is-active --quiet docker 2>/dev/null; then
        warn "Docker service is not running. Starting..."
        systemctl start docker
        sleep 2
        if ! systemctl is-active --quiet docker 2>/dev/null; then
            abort "Failed to start Docker service. Check: systemctl status docker"
        fi
    fi
    ok "Docker is ready (compose: ${COMPOSE_CMD})"
}

check_dependencies() {
    info "Checking host dependencies..."

    # Required commands and the packages that provide them
    # Format: command:apt-package:dnf-package
    local deps=(
        "unzip:unzip:unzip"
        "zip:zip:zip"
        "openssl:openssl:openssl"
        "curl:curl:curl"
        "sed:sed:sed"
        "grep:grep:grep"
        "ss:iproute2:iproute"
        "tee:coreutils:coreutils"
    )

    local missing_cmds=()
    local missing_pkgs=()
    local found_cmds=()

    for entry in "${deps[@]}"; do
        local cmd="${entry%%:*}"
        local rest="${entry#*:}"
        local apt_pkg="${rest%%:*}"
        local dnf_pkg="${rest#*:}"

        if command -v "$cmd" &>/dev/null; then
            found_cmds+=("$cmd")
        else
            missing_cmds+=("$cmd")
            case "$PKG_MGR" in
                apt) missing_pkgs+=("$apt_pkg") ;;
                dnf|yum) missing_pkgs+=("$dnf_pkg") ;;
            esac
        fi
    done

    # Print dependency status table
    echo ""
    echo -e "${BOLD}  Dependency Status${NC}"
    echo -e "  ─────────────────────────────────"
    for cmd in "${found_cmds[@]}"; do
        echo -e "  ${GREEN}✓${NC} $cmd"
    done
    for cmd in "${missing_cmds[@]}"; do
        echo -e "  ${RED}✗${NC} $cmd ${YELLOW}(will install)${NC}"
    done
    echo ""

    # Install missing packages
    if [[ ${#missing_pkgs[@]} -gt 0 ]]; then
        # De-duplicate package list
        local unique_pkgs=($(printf '%s\n' "${missing_pkgs[@]}" | sort -u))
        info "Installing missing packages: ${unique_pkgs[*]}"
        if [[ "$PKG_MGR" == "none" ]]; then
            abort "No supported package manager found. Please install manually: ${missing_cmds[*]}"
        fi
        if ! install_packages "${unique_pkgs[@]}"; then
            abort "Failed to install packages. Please install manually: ${unique_pkgs[*]}"
        fi
        # Verify they installed
        for cmd in "${missing_cmds[@]}"; do
            if ! command -v "$cmd" &>/dev/null; then
                abort "'$cmd' still not found after install. Please install it manually."
            fi
        done
    fi
    ok "All dependencies present"
}

check_disk_space() {
    local deploy_dir="${SCRIPT_DIR}"
    local required_mb=2048
    local available_mb

    available_mb=$(df -BM --output=avail "$deploy_dir" 2>/dev/null | tail -1 | tr -d ' M')
    if [[ -z "$available_mb" ]]; then
        # Fallback for systems where df flags differ
        available_mb=$(df -m "$deploy_dir" 2>/dev/null | awk 'NR==2{print $4}')
    fi

    if [[ -n "$available_mb" ]] && [[ "$available_mb" -lt "$required_mb" ]]; then
        warn "Low disk space: ${available_mb} MB available, ${required_mb} MB recommended"
        warn "The Docker image build may fail. Free up space or use a larger disk."
        read -rp "Continue anyway? (y/n): " confirm
        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            abort "Not enough disk space."
        fi
    else
        ok "Disk space: ${available_mb:-unknown} MB available"
    fi
}

check_memory() {
    local required_mb=3072
    local available_mb

    available_mb=$(free -m 2>/dev/null | awk '/^Mem:/{print $7}')
    local total_mb
    total_mb=$(free -m 2>/dev/null | awk '/^Mem:/{print $2}')

    if [[ -n "$total_mb" ]]; then
        if [[ "$total_mb" -lt "$required_mb" ]]; then
            warn "Low memory: ${total_mb} MB total RAM (${required_mb} MB recommended)"
            if [[ "${TAK_ARCH}" == "arm64" ]]; then
                warn "ARM64 builds are memory-intensive. Consider adding swap if the build fails."
            fi
        else
            ok "Memory: ${total_mb} MB total, ${available_mb:-?} MB available"
        fi
    fi
}

check_ports() {
    local ports=(5432 8089 8443 8444 8446 9000 9001)
    local blocked=()
    for port in "${ports[@]}"; do
        if ss -tlnp 2>/dev/null | grep -q ":${port} " || \
           netstat -tlnp 2>/dev/null | grep -q ":${port} "; then
            blocked+=("$port")
        fi
    done
    if [[ ${#blocked[@]} -gt 0 ]]; then
        warn "The following ports are already in use: ${blocked[*]}"
        read -rp "Continue anyway? (y/n): " confirm
        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            abort "Ports in use. Free them and try again."
        fi
    fi
}

preflight() {
    echo -e "${BOLD}${CYAN}── Preflight Checks ──────────────────────────────────────${NC}"
    echo ""
    check_root
    detect_arch
    detect_package_manager
    check_docker
    check_dependencies
    check_disk_space
    check_memory
    check_ports
    echo ""
    echo -e "${BOLD}${GREEN}── All preflight checks passed ───────────────────────────${NC}"
    echo ""
}

#===============================================================================
# INTERACTIVE CONFIGURATION
#===============================================================================
banner() {
    echo -e "${BOLD}${CYAN}"
    echo "==========================================================="
    echo "        TAK Server Docker Deployment"
    echo "        Unified ARM64 / AMD64 Installer"
    echo "==========================================================="
    echo -e "${NC}"
}

prompt_value() {
    local prompt="$1"
    local default="$2"
    local result
    if [[ -n "$default" ]]; then
        read -rp "$(echo -e "${YELLOW}${prompt}${NC} [${default}]: ")" result
        echo "${result:-$default}"
    else
        read -rp "$(echo -e "${YELLOW}${prompt}${NC}: ")" result
        echo "$result"
    fi
}

prompt_password() {
    local prompt="$1"
    local default="$2"
    local result
    read -rp "$(echo -e "${YELLOW}${prompt}${NC} [${default}]: ")" result
    echo "${result:-$default}"
}

prompt_yesno() {
    local prompt="$1"
    local default="${2:-y}"
    local result
    read -rp "$(echo -e "${YELLOW}${prompt}${NC} (y/n) [${default}]: ")" result
    result="${result:-$default}"
    [[ "$result" =~ ^[Yy]$ ]]
}

configure_server() {
    echo ""
    echo -e "${BOLD}--- Server Configuration ---${NC}"
    TAK_SERVER_NAME=$(prompt_value "TAK Server Name (used in certificates)" "$(hostname)")

    echo ""
    echo -e "${BOLD}--- Certificate Metadata (cert-metadata.sh) ---${NC}"
    echo -e "${CYAN}This information identifies your certificates via Distinguished Name.${NC}"

    CERT_COUNTRY=$(prompt_value "Country (2-letter code)" "GB")
    CERT_STATE=$(prompt_value "State/Province" "England")
    CERT_CITY=$(prompt_value "City" "London")
    CERT_ORG=$(prompt_value "Organisation" "TAK")
    CERT_OU=$(prompt_value "Organisational Unit" "TAK")

    echo ""
    echo -e "${BOLD}--- Certificate Authority ---${NC}"
    ROOT_CA_NAME=$(prompt_value "Root CA Name (blank for auto-generated)" "")
    if [[ -z "$ROOT_CA_NAME" ]]; then
        ROOT_CA_NAME="$(openssl rand -hex 6 | tr '[:lower:]' '[:upper:]')-ROOT-CA"
    else
        ROOT_CA_NAME="${ROOT_CA_NAME// /-}"
        ROOT_CA_NAME=$(echo "$ROOT_CA_NAME" | tr '[:lower:]' '[:upper:]')
    fi
    info "Root CA: ${ROOT_CA_NAME}"

    INT_CA_NAME=$(prompt_value "Intermediate CA Name (blank for auto-generated)" "")
    if [[ -z "$INT_CA_NAME" ]]; then
        INT_CA_NAME="$(openssl rand -hex 6 | tr '[:lower:]' '[:upper:]')-INT-CA"
    else
        INT_CA_NAME="${INT_CA_NAME// /-}"
        INT_CA_NAME=$(echo "$INT_CA_NAME" | tr '[:lower:]' '[:upper:]')
    fi
    info "Intermediate CA: ${INT_CA_NAME}"

    echo ""
    echo -e "${BOLD}--- Security ---${NC}"
    DEFAULT_CERT_PASS="atakatak"
    CERT_PASS=$(prompt_password "Certificate password" "$DEFAULT_CERT_PASS")

    DB_PASSWORD=$(openssl rand -base64 18 | tr -dc 'a-zA-Z0-9' | head -c 20)
    info "PostgreSQL password auto-generated (shown at end)"

    echo ""
    echo -e "${BOLD}--- Networking ---${NC}"
    HOST_IP=$(ip -4 addr show "$(ip route | awk '/default/ {print $5; exit}')" 2>/dev/null | awk '/inet / {print $2}' | cut -d/ -f1 || echo "0.0.0.0")
    HOST_IP=$(prompt_value "Server IP address" "$HOST_IP")

    echo ""
    echo -e "${BOLD}--- Optional Features ---${NC}"
    if prompt_yesno "Enable Certificate Auto-Enrollment?" "y"; then
        CERT_ENROLLMENT="true"
    else
        CERT_ENROLLMENT="false"
    fi

    if prompt_yesno "Enable Federation (server-to-server)?" "n"; then
        FEDERATION="true"
    else
        FEDERATION="false"
    fi
}

confirm_config() {
    echo ""
    echo -e "${BOLD}${CYAN}==========================================================${NC}"
    echo -e "${BOLD}            CONFIGURATION SUMMARY${NC}"
    echo -e "${BOLD}${CYAN}==========================================================${NC}"
    echo -e "  Architecture:         ${GREEN}${TAK_ARCH}${NC}"
    echo -e "  Server Name:          ${GREEN}${TAK_SERVER_NAME}${NC}"
    echo -e "  Server IP:            ${GREEN}${HOST_IP}${NC}"
    echo ""
    echo -e "  ${BOLD}Certificate Metadata:${NC}"
    echo -e "    Country:            ${CERT_COUNTRY}"
    echo -e "    State:              ${CERT_STATE}"
    echo -e "    City:               ${CERT_CITY}"
    echo -e "    Organisation:       ${CERT_ORG}"
    echo -e "    Org Unit:           ${CERT_OU}"
    echo ""
    echo -e "  Root CA:              ${ROOT_CA_NAME}"
    echo -e "  Intermediate CA:      ${INT_CA_NAME}"
    echo -e "  Certificate Password: ${CERT_PASS}"
    echo ""
    echo -e "  Auto-Enrollment:      ${CERT_ENROLLMENT}"
    echo -e "  Federation:           ${FEDERATION}"
    echo -e "${BOLD}${CYAN}==========================================================${NC}"
    echo ""

    if ! prompt_yesno "Proceed with this configuration?" "y"; then
        info "Restarting configuration..."
        configure_server
        confirm_config
    fi
}

#===============================================================================
# EXTRACTION AND SETUP
#===============================================================================
extract_release() {
    local zip_file="$1"
    local zip_name
    zip_name=$(basename "$zip_file" .zip)

    info "Extracting ${zip_file}..."
    unzip -o "$zip_file" -d "$SCRIPT_DIR" 2>&1 | tee -a "$LOGFILE"

    # The ZIP typically extracts to a directory named like the zip
    if [[ -d "${SCRIPT_DIR}/${zip_name}" ]]; then
        TAK_RELEASE_DIR="${SCRIPT_DIR}/${zip_name}"
    else
        # Try to find the extracted directory
        TAK_RELEASE_DIR=$(find "$SCRIPT_DIR" -maxdepth 1 -type d -name 'takserver-docker-*' | sort -r | head -1)
    fi

    if [[ -z "$TAK_RELEASE_DIR" || ! -d "$TAK_RELEASE_DIR" ]]; then
        abort "Could not locate extracted TAK Server release directory."
    fi

    # Detect Dockerfile layout
    # Layout A (standard): docker/<arch>/Dockerfile.takserver + Dockerfile.takserver-db
    # Layout B (hardened): docker/Dockerfile.hardened-takserver + Dockerfile.hardened-takserver-db
    # Layout C (flat):     docker/Dockerfile.takserver + Dockerfile.takserver-db (no arch subdir)
    detect_dockerfile_layout

    ok "Release extracted to: ${TAK_RELEASE_DIR}"
    ok "Dockerfile layout: ${DOCKER_LAYOUT} (server: ${DOCKERFILE_SERVER}, db: ${DOCKERFILE_DB})"
}

detect_dockerfile_layout() {
    local docker_dir="${TAK_RELEASE_DIR}/docker"

    if [[ -f "${docker_dir}/${TAK_ARCH}/Dockerfile.takserver" ]]; then
        # Layout A: architecture subdirectories (e.g. 5.2-5.5 standard releases)
        DOCKER_LAYOUT="arch-split"
        DOCKERFILE_SERVER="./docker/${TAK_ARCH}/Dockerfile.takserver"
        DOCKERFILE_DB="./docker/${TAK_ARCH}/Dockerfile.takserver-db"

    elif [[ -f "${docker_dir}/Dockerfile.hardened-takserver" ]]; then
        # Layout B: hardened release (e.g. 5.8+), single Dockerfile, no arch split
        DOCKER_LAYOUT="hardened"
        DOCKERFILE_SERVER="./docker/Dockerfile.hardened-takserver"
        DOCKERFILE_DB="./docker/Dockerfile.hardened-takserver-db"

    elif [[ -f "${docker_dir}/Dockerfile.takserver" ]]; then
        # Layout C: flat directory, no arch split
        DOCKER_LAYOUT="flat"
        DOCKERFILE_SERVER="./docker/Dockerfile.takserver"
        DOCKERFILE_DB="./docker/Dockerfile.takserver-db"

    else
        err "Could not find Dockerfiles in: ${docker_dir}/"
        info "Contents of docker/ directory:"
        ls -la "${docker_dir}/" 2>&1 | tee -a "$LOGFILE"
        abort "No recognised Dockerfile layout. Check the TAK Server release ZIP."
    fi

    # Verify both files exist
    if [[ ! -f "${TAK_RELEASE_DIR}/${DOCKERFILE_SERVER}" ]]; then
        abort "Server Dockerfile not found: ${TAK_RELEASE_DIR}/${DOCKERFILE_SERVER}"
    fi
    if [[ ! -f "${TAK_RELEASE_DIR}/${DOCKERFILE_DB}" ]]; then
        abort "Database Dockerfile not found: ${TAK_RELEASE_DIR}/${DOCKERFILE_DB}"
    fi
}

generate_compose_file() {
    info "Generating docker-compose.yml (layout: ${DOCKER_LAYOUT})..."
    cat > "${TAK_RELEASE_DIR}/docker-compose.yml" <<COMPOSEOF
services:
  tak-db:
    build:
      context: .
      dockerfile: ${DOCKERFILE_DB}
    container_name: takserver-db
    volumes:
      - "db_data:/var/lib/postgresql/data"
      - "./tak:/opt/tak:z"
      - "./postgresql.conf:/opt/tak/postgresql.conf:ro"
    networks:
      tak:
        aliases:
          - tak-database
    restart: unless-stopped

  tak-server:
    build:
      context: .
      dockerfile: ${DOCKERFILE_SERVER}
    container_name: takserver
    env_file:
      - .env
    volumes:
      - "./tak:/opt/tak:z"
    ports:
      - "8089:8089"
      - "8443:8443"
      - "8444:8444"
      - "8446:8446"
      - "9000:9000"
      - "9001:9001"
    networks:
      tak:
    depends_on:
      - tak-db
    restart: unless-stopped

volumes:
  db_data:

networks:
  tak:
COMPOSEOF
    ok "docker-compose.yml generated"
}

patch_dockerfiles() {
    info "Patching Dockerfiles for compatibility..."
    local patched=0

    for df in "${TAK_RELEASE_DIR}/${DOCKERFILE_SERVER}" "${TAK_RELEASE_DIR}/${DOCKERFILE_DB}"; do
        [[ -f "$df" ]] || continue

        # Fix UBI 10 microdnf dependency resolution failures: the base image's
        # exclude filters block openssl-libs upgrades, which breaks curl updates.
        # Adding --nobest lets microdnf skip unresolvable upgrades instead of failing.
        if grep -q 'microdnf update -y' "$df" && ! grep -q 'microdnf update -y --nobest' "$df"; then
            sed -i 's/microdnf update -y/microdnf update -y --nobest/g' "$df"
            ok "Patched $(basename "$df"): added --nobest to microdnf update"
            patched=$((patched + 1))
        fi

        # Same fix for dnf-based Dockerfiles (hardened DB image uses dnf)
        if grep -q 'dnf update -y' "$df" && ! grep -q 'dnf update -y --nobest' "$df"; then
            sed -i 's/dnf update -y/dnf update -y --nobest/g' "$df"
            ok "Patched $(basename "$df"): added --nobest to dnf update"
            patched=$((patched + 1))
        fi
    done

    if [[ $patched -eq 0 ]]; then
        ok "Dockerfiles need no patching"
    fi
}

setup_working_directory() {
    info "Setting up working directory..."

    # Fix script permissions — ZIP extraction often strips execute bits
    info "Setting execute permissions on TAK scripts..."
    find "${TAK_RELEASE_DIR}/tak" -name "*.sh" -exec chmod +x {} + 2>/dev/null || true
    if [[ -d "${TAK_RELEASE_DIR}/tak/db-utils" ]]; then
        chmod +x "${TAK_RELEASE_DIR}/tak/db-utils/"*.sh 2>/dev/null || true
    fi
    ok "Script permissions set"

    # Generate docker-compose.yml with the detected Dockerfile paths
    generate_compose_file

    # Patch Dockerfiles for known compatibility issues
    patch_dockerfiles
    cp "${SCRIPT_DIR}/postgresql.conf" "${TAK_RELEASE_DIR}/postgresql.conf"

    # Create .env file with architecture and DB password
    cat > "${TAK_RELEASE_DIR}/.env" <<EOF
TAK_ARCH=${TAK_ARCH}
POSTGRES_PASSWORD=${DB_PASSWORD}
EOF

    # Configure CoreConfig.xml
    local core_config="${TAK_RELEASE_DIR}/tak/CoreConfig.xml"
    local template="${SCRIPT_DIR}/CoreConfig.xml.template"
    local example="${TAK_RELEASE_DIR}/tak/CoreConfig.example.xml"

    local server_id
    server_id=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || openssl rand -hex 16)

    local tak_version=""
    if [[ -f "$example" ]]; then
        tak_version=$(grep -oP 'version="[^"]*"' "$example" | head -1 | sed 's/version="//;s/"//')
    fi
    tak_version="${tak_version:-5.5-RELEASE}"

    if [[ -f "$template" ]]; then
        # Preferred: build from our template (already has correct placeholders)
        info "Building CoreConfig.xml from template..."
        sed -e "s|__SERVER_ID__|${server_id}|g" \
            -e "s|__TAK_VERSION__|${tak_version}|g" \
            -e "s|__DB_PASSWORD__|${DB_PASSWORD}|g" \
            -e "s|__HOST_IP__|${HOST_IP}|g" \
            -e "s|__CERT_ORG__|${CERT_ORG}|g" \
            -e "s|__CERT_OU__|${CERT_OU}|g" \
            -e "s|__HOSTNAME__|${TAK_SERVER_NAME}|g" \
            -e "s|__CERT_PASS__|${CERT_PASS}|g" \
            -e "s|__TRUSTSTORE__|truststore-${INT_CA_NAME}|g" \
            -e "s|__INT_CA_NAME__|${INT_CA_NAME}|g" \
            "$template" > "$core_config"
    elif [[ -f "$example" ]]; then
        # Fallback: patch the release's own CoreConfig.example.xml
        info "Template not found — patching release CoreConfig.example.xml..."
        cp "$example" "$core_config"

        # Server identity
        sed -i "s|serverId=\"[^\"]*\"|serverId=\"${server_id}\"|" "$core_config"

        # Database connection
        sed -i "/<connection / s|password=\"[^\"]*\"|password=\"${DB_PASSWORD}\"|" "$core_config"

        # TLS / security keystores (server cert + password)
        sed -i "s|keystoreFile=\"[^\"]*\"|keystoreFile=\"certs/files/${TAK_SERVER_NAME}.jks\"|g" "$core_config"
        sed -i "s|keystorePass=\"[^\"]*\"|keystorePass=\"${CERT_PASS}\"|g" "$core_config"
        sed -i "s|truststorePass=\"[^\"]*\"|truststorePass=\"${CERT_PASS}\"|g" "$core_config"

        # Truststore (non-federation)
        sed -i "/<security>/,/<\/security>/ s|truststoreFile=\"[^\"]*\"|truststoreFile=\"certs/files/truststore-${INT_CA_NAME}.jks\"|" "$core_config"

        # Host IP in URLs
        sed -i "s|host=\"https://[^\"]*\"|host=\"https://${HOST_IP}:8443\"|" "$core_config"
        sed -i "s|webBaseUrl=\"[^\"]*\"|webBaseUrl=\"https://${HOST_IP}:8443/Marti\"|" "$core_config"

        # Certificate signing org
        sed -i "/<nameEntry name=\"O\"/ s|value=\"[^\"]*\"|value=\"${CERT_ORG}\"|" "$core_config"
        sed -i "/<nameEntry name=\"OU\"/ s|value=\"[^\"]*\"|value=\"${CERT_OU}\"|" "$core_config"

        # TAKServerCAConfig: signing keystore + CA paths for CRL
        sed -i "/TAKServerCAConfig/ s|keystoreFile=\"[^\"]*\"|keystoreFile=\"certs/files/${INT_CA_NAME}-signing.jks\"|" "$core_config"
        sed -i "/TAKServerCAConfig/ s|keystorePass=\"[^\"]*\"|keystorePass=\"${CERT_PASS}\"|" "$core_config"
        if ! grep -q 'CAkey=' "$core_config"; then
            sed -i "/TAKServerCAConfig/ s|/>| CAkey=\"/opt/tak/certs/files/${INT_CA_NAME}\" CAcertificate=\"/opt/tak/certs/files/${INT_CA_NAME}\"/>|" "$core_config"
        fi

        # Enable certificate revocation checking
        if ! grep -q 'x509checkRevocation' "$core_config"; then
            sed -i 's|<auth |<auth x509checkRevocation="true" |' "$core_config"
        fi

        # Add CRL to security TLS block
        if ! grep -q '<crl ' "$core_config"; then
            sed -i "/<security>/,/<\/security>/ s|keymanager=\"SunX509\"/>|keymanager=\"SunX509\"><crl _name=\"TAKServer CA\" crlFile=\"certs/files/${INT_CA_NAME}.crl\"/></tls>|" "$core_config"
            sed -i "/<security>/,/<\/security>/ s|</tls></tls>|</tls>|" "$core_config"
        fi
    else
        abort "No CoreConfig template or example config found. Cannot configure the server."
    fi

    # Enable TAK Channels: add x509useGroupCache if not already present
    if ! grep -q 'x509useGroupCache' "$core_config"; then
        sed -i 's|<auth |<auth x509useGroupCache="true" |' "$core_config"
        ok "TAK Channels enabled (x509useGroupCache)"
    fi

    # Keep the example in sync for reference
    if [[ -f "$example" ]]; then
        cp "$core_config" "$example"
    fi

    # Update cert-metadata.sh
    local cert_meta="${TAK_RELEASE_DIR}/tak/certs/cert-metadata.sh"
    if [[ -f "$cert_meta" ]]; then
        info "Updating cert-metadata.sh..."
        sed -i "s/^COUNTRY=.*/COUNTRY='${CERT_COUNTRY}'/" "$cert_meta"
        sed -i "s/^STATE=.*/STATE='${CERT_STATE}'/" "$cert_meta"
        sed -i "s/^CITY=.*/CITY='${CERT_CITY}'/" "$cert_meta"
        sed -i "s/^ORGANIZATION=.*/ORGANIZATION='${CERT_ORG}'/" "$cert_meta"
        sed -i "s/^ORGANIZATIONAL_UNIT=.*/ORGANIZATIONAL_UNIT='${CERT_OU}'/" "$cert_meta"
        if [[ "$CERT_PASS" != "atakatak" ]]; then
            sed -i "s/atakatak/${CERT_PASS}/g" "$cert_meta"
        fi
    fi

    ok "Working directory configured"
}

#===============================================================================
# DOCKER BUILD AND LAUNCH
#===============================================================================
build_and_start() {
    info "Building Docker containers for ${TAK_ARCH} (${DOCKER_LAYOUT} layout)..."
    cd "${TAK_RELEASE_DIR}"

    ${COMPOSE_CMD} build 2>&1 | tee -a "$LOGFILE"
    ok "Containers built"

    # Hardened images (5.8+) run as tak (uid 1001, gid 0). The bind-mounted
    # ./tak directory must be writable by that user, otherwise the server
    # crashes with AccessDeniedException on TAKIgniteConfig.xml.
    if [[ "$DOCKER_LAYOUT" == "hardened" ]]; then
        info "Fixing directory ownership for hardened container (uid 1001:0)..."
        chown -R 1001:0 "${TAK_RELEASE_DIR}/tak"
        chmod -R g+rwX "${TAK_RELEASE_DIR}/tak"
        ok "Directory ownership set for tak user"
    fi

    info "Starting TAK Server containers..."
    ${COMPOSE_CMD} up -d 2>&1 | tee -a "$LOGFILE"

    # The server won't fully start yet — it needs certificates that are generated
    # in the next step. Just wait for the container to accept exec commands.
    info "Waiting for containers to be ready for certificate generation..."
    local timeout=60
    local elapsed=0
    while [[ $elapsed -lt $timeout ]]; do
        if docker exec takserver true 2>/dev/null; then
            break
        fi
        sleep 3
        elapsed=$((elapsed + 3))
        echo -ne "\r  Waiting... ${elapsed}s / ${timeout}s"
    done
    echo ""

    if [[ $elapsed -ge $timeout ]]; then
        abort "Containers failed to start. Check: docker logs takserver"
    fi
    ok "Containers running (full startup after certificate generation)"
}

#===============================================================================
# CERTIFICATE GENERATION
#===============================================================================
generate_certificates() {
    # Hardened images run as non-root; run admin commands as root inside the container
    local EXEC_USER=""
    if [[ "$DOCKER_LAYOUT" == "hardened" ]]; then
        EXEC_USER="-u root"
    fi

    info "Generating Root CA: ${ROOT_CA_NAME}..."
    docker exec ${EXEC_USER} takserver bash -c "cd /opt/tak/certs && ./makeRootCa.sh --ca-name '${ROOT_CA_NAME}'" 2>&1 | tee -a "$LOGFILE"
    ok "Root CA created"

    info "Generating Intermediate CA: ${INT_CA_NAME}..."
    docker exec ${EXEC_USER} takserver bash -c "cd /opt/tak/certs && echo y | ./makeCert.sh ca '${INT_CA_NAME}'" 2>&1 | tee -a "$LOGFILE"
    ok "Intermediate CA created"

    info "Generating server certificate for: ${TAK_SERVER_NAME}..."
    docker exec ${EXEC_USER} takserver bash -c "cd /opt/tak/certs && ./makeCert.sh server '${TAK_SERVER_NAME}'" 2>&1 | tee -a "$LOGFILE"
    ok "Server certificate created"

    info "Generating admin certificate..."
    docker exec ${EXEC_USER} takserver bash -c "cd /opt/tak/certs && echo y | ./makeCert.sh client admin" 2>&1 | tee -a "$LOGFILE"
    ok "Admin certificate created"

    # Fix ownership so the tak user can read certs after restart
    if [[ "$DOCKER_LAYOUT" == "hardened" ]]; then
        info "Fixing certificate file ownership..."
        chown -R 1001:0 "${TAK_RELEASE_DIR}/tak/certs"
        chmod -R g+rX "${TAK_RELEASE_DIR}/tak/certs"
    fi

    # Restart so the server loads the newly generated certificates.
    # The first boot crashed because no keystore existed yet — this restart
    # is what actually brings the API process up.
    info "Restarting TAK Server to load certificates..."
    cd "${TAK_RELEASE_DIR}"
    ${COMPOSE_CMD} restart 2>&1 | tee -a "$LOGFILE"

    info "Waiting for TAK Server to become healthy (this may take 2-4 minutes)..."
    local timeout=240
    local elapsed=0
    while [[ $elapsed -lt $timeout ]]; do
        local health
        health=$(docker inspect --format='{{.State.Health.Status}}' takserver 2>/dev/null || echo "unknown")
        if [[ "$health" == "healthy" ]]; then
            break
        fi
        # Fallback: some images have no healthcheck — check logs instead
        if [[ "$health" == "unknown" || "$health" == "" ]]; then
            if docker logs takserver 2>&1 | tail -50 | grep -q "Started TAK Server"; then
                break
            fi
        fi
        sleep 5
        elapsed=$((elapsed + 5))
        echo -ne "\r  Waiting... ${elapsed}s / ${timeout}s (${health})"
    done
    echo ""

    if [[ $elapsed -ge $timeout ]]; then
        warn "TAK Server may still be starting. Check: docker logs -f takserver"
        warn "If the API log shows errors, run: docker exec takserver cat /opt/tak/logs/takserver-api.log"
    else
        ok "TAK Server is running with certificates"
    fi

    # The API must be up before UserManager can connect via Ignite
    info "Granting admin privileges..."
    docker exec ${EXEC_USER} takserver bash -c "cd /opt/tak && java -jar utils/UserManager.jar certmod -A /opt/tak/certs/files/admin.pem" 2>&1 | tee -a "$LOGFILE"
    ok "Admin privileges granted"
}

#===============================================================================
# POST-INSTALL: copy user management script
#===============================================================================
install_user_manager() {
    info "Installing user management script..."
    cp "${SCRIPT_DIR}/tak-user-manager.sh" "${TAK_RELEASE_DIR}/tak-user-manager.sh"
    chmod +x "${TAK_RELEASE_DIR}/tak-user-manager.sh"

    # Write a small config file the user manager reads
    # Values are shell-quoted (%q) so the file can be safely sourced even when
    # a value contains spaces or special characters (e.g. "docker compose").
    {
        for var in TAK_RELEASE_DIR TAK_SERVER_NAME INT_CA_NAME CERT_PASS HOST_IP \
                   CERT_ENROLLMENT DB_PASSWORD COMPOSE_CMD DOCKER_LAYOUT; do
            printf '%s=%q\n' "$var" "${!var}"
        done
    } > "${TAK_RELEASE_DIR}/.tak-deploy.conf"
    chmod 600 "${TAK_RELEASE_DIR}/.tak-deploy.conf"

    # Also write config to the top-level script directory so the original
    # tak-user-manager.sh works without needing to cd into the release dir
    if [[ "${SCRIPT_DIR}" != "${TAK_RELEASE_DIR}" ]]; then
        cp "${TAK_RELEASE_DIR}/.tak-deploy.conf" "${SCRIPT_DIR}/.tak-deploy.conf"
        chmod 600 "${SCRIPT_DIR}/.tak-deploy.conf"
    fi

    ok "User manager installed at: ${TAK_RELEASE_DIR}/tak-user-manager.sh"
}

#===============================================================================
# SUMMARY
#===============================================================================
print_summary() {
    local certs_dir="${TAK_RELEASE_DIR}/tak/certs/files"

    echo ""
    echo -e "${BOLD}${GREEN}==========================================================${NC}"
    echo -e "${BOLD}${GREEN}         TAK SERVER DEPLOYMENT COMPLETE${NC}"
    echo -e "${BOLD}${GREEN}==========================================================${NC}"
    echo ""
    echo -e "  ${BOLD}Web UI:${NC}             https://${HOST_IP}:8443"
    echo -e "  ${BOLD}Admin Certificate:${NC}  ${certs_dir}/admin.p12"
    echo -e "  ${BOLD}Certificate Pass:${NC}   ${CERT_PASS}"
    echo ""
    echo -e "  ${BOLD}${RED}--- SAVE THESE PASSWORDS ---${NC}"
    echo -e "  PostgreSQL Password:  ${DB_PASSWORD}"
    echo -e "  Certificate Password: ${CERT_PASS}"
    echo -e "  ${BOLD}${RED}--- THESE WILL NOT BE SHOWN AGAIN ---${NC}"
    echo ""
    echo -e "  ${BOLD}Architecture:${NC}  ${TAK_ARCH}"
    echo -e "  ${BOLD}Root CA:${NC}       ${ROOT_CA_NAME}"
    echo -e "  ${BOLD}Int CA:${NC}        ${INT_CA_NAME}"
    echo -e "  ${BOLD}Server Name:${NC}   ${TAK_SERVER_NAME}"
    echo ""
    echo -e "  ${BOLD}Working Directory:${NC}  ${TAK_RELEASE_DIR}"
    echo -e "  ${BOLD}Log File:${NC}          ${LOGFILE}"
    echo ""
    echo -e "  ${BOLD}User Management:${NC}"
    echo -e "    Create a user and get their cert package:"
    echo -e "    ${CYAN}sudo ${TAK_RELEASE_DIR}/tak-user-manager.sh create <username>${NC}"
    echo ""
    echo -e "    List users:"
    echo -e "    ${CYAN}sudo ${TAK_RELEASE_DIR}/tak-user-manager.sh list${NC}"
    echo ""
    echo -e "  ${BOLD}Docker Commands:${NC}"
    echo -e "    Stop:    cd ${TAK_RELEASE_DIR} && ${COMPOSE_CMD} down"
    echo -e "    Start:   cd ${TAK_RELEASE_DIR} && ${COMPOSE_CMD} up -d"
    echo -e "    Logs:    docker logs -f takserver"
    echo ""
    echo -e "${BOLD}${GREEN}==========================================================${NC}"
}

#===============================================================================
# MAIN
#===============================================================================
main() {
    banner

    if [[ $# -lt 1 ]]; then
        echo -e "${BOLD}Usage:${NC} sudo $0 <takserver-docker-X.X-RELEASE.zip>"
        echo ""
        echo "  Download the TAK Server Docker release from https://tak.gov"
        echo "  Place the ZIP in this directory and run this script."
        echo ""
        echo -e "${BOLD}Example:${NC}"
        echo "  sudo ./deploy-tak.sh takserver-docker-5.5-RELEASE-58.zip"
        echo ""
        echo -e "${BOLD}User Management (after deployment):${NC}"
        echo "  sudo ./tak-user-manager.sh create <username>"
        echo "  sudo ./tak-user-manager.sh list"
        exit 1
    fi

    local zip_file="$1"
    if [[ ! -f "$zip_file" ]]; then
        # Try relative to script dir
        if [[ -f "${SCRIPT_DIR}/${zip_file}" ]]; then
            zip_file="${SCRIPT_DIR}/${zip_file}"
        else
            abort "File not found: ${zip_file}"
        fi
    fi

    # Preflight
    preflight

    # Interactive configuration
    configure_server
    confirm_config

    # Deploy
    extract_release "$zip_file"
    setup_working_directory
    build_and_start
    generate_certificates
    install_user_manager

    # Done
    print_summary
}

main "$@"
