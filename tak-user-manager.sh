#!/bin/bash
#===============================================================================
# TAK Server User Manager
# Create users, generate certificates, and package them into deployment ZIPs
#
# Usage:
#   sudo ./tak-user-manager.sh create <username> [--admin]
#   sudo ./tak-user-manager.sh delete <username>
#   sudo ./tak-user-manager.sh list
#   sudo ./tak-user-manager.sh package <username>
#===============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_FILE="${SCRIPT_DIR}/.tak-deploy.conf"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

info() { echo -e "${CYAN}[INFO]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()  { echo -e "${RED}[ERROR]${NC} $*"; }

abort() { err "$1"; exit 1; }

load_config() {
    if [[ ! -f "$CONF_FILE" ]]; then
        # Config not in script's directory — search release subdirectories
        local found=""
        for candidate in "${SCRIPT_DIR}"/takserver-docker-*/.tak-deploy.conf; do
            if [[ -f "$candidate" ]]; then
                found="$candidate"
                break
            fi
        done
        if [[ -z "$found" ]]; then
            abort "Config not found: ${CONF_FILE}\nRun deploy-tak.sh first, or run this script from the release directory."
        fi
        CONF_FILE="$found"
        info "Using config: ${CONF_FILE}"
    fi
    # shellcheck source=/dev/null
    source "$CONF_FILE"
}

check_container() {
    if ! docker inspect -f '{{.State.Running}}' takserver &>/dev/null; then
        abort "TAK Server container is not running. Start it first."
    fi
}

#===============================================================================
# CREATE USER
# 1. Generate client certificate inside the container
# 2. Register the user in TAK Server via UserManager.jar
# 3. Package all required certs into a deployment ZIP
#===============================================================================
create_user() {
    local username="$1"
    local is_admin="${2:-false}"

    if [[ -z "$username" ]]; then
        abort "Username required: ./tak-user-manager.sh create <username>"
    fi

    # Sanitise username (alphanumeric, hyphens, underscores only)
    if [[ ! "$username" =~ ^[a-zA-Z0-9_-]+$ ]]; then
        abort "Username must contain only letters, numbers, hyphens, and underscores."
    fi

    local certs_dir="${TAK_RELEASE_DIR}/tak/certs/files"

    # Check if cert already exists
    if [[ -f "${certs_dir}/${username}.p12" ]]; then
        warn "Certificate for '${username}' already exists."
        read -rp "Regenerate and repackage? (y/n): " confirm
        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            info "Skipping. Use 'package ${username}' to repackage existing certs."
            return
        fi
    fi

    info "Generating client certificate for: ${username}..."
    docker exec takserver bash -c "cd /opt/tak/certs && echo y | ./makeCert.sh client '${username}'" 2>&1
    ok "Certificate created: ${username}.p12"

    # Register user with TAK Server
    if [[ "$is_admin" == "true" ]]; then
        info "Registering ${username} as admin..."
        docker exec takserver bash -c "cd /opt/tak && java -jar utils/UserManager.jar certmod -A /opt/tak/certs/files/${username}.pem" 2>&1
        ok "${username} registered as admin"
    else
        info "Registering ${username} as standard user..."
        docker exec takserver bash -c "cd /opt/tak && java -jar utils/UserManager.jar certmod /opt/tak/certs/files/${username}.pem" 2>&1
        ok "${username} registered"
    fi

    # Package the certs
    package_user "$username"
}

#===============================================================================
# PACKAGE USER CERTS
# Creates a ZIP containing:
#   - <username>.p12          (client certificate)
#   - truststore-<CA>.p12    (CA trust store)
#   - config.pref            (ATAK connection profile)
#   - MANIFEST.xml           (data package manifest)
#===============================================================================
package_user() {
    local username="$1"
    local certs_dir="${TAK_RELEASE_DIR}/tak/certs/files"
    local output_dir="${TAK_RELEASE_DIR}/user-packages"
    local tmp_dir
    tmp_dir=$(mktemp -d)

    if [[ ! -f "${certs_dir}/${username}.p12" ]]; then
        abort "No certificate found for '${username}'. Create the user first."
    fi

    mkdir -p "$output_dir"

    info "Packaging certificates for: ${username}..."

    # Copy client certificate
    cp "${certs_dir}/${username}.p12" "${tmp_dir}/${username}.p12"

    # Copy truststore (CA certificate)
    local truststore=""
    if [[ -f "${certs_dir}/truststore-${INT_CA_NAME}.p12" ]]; then
        truststore="truststore-${INT_CA_NAME}.p12"
    else
        # Fall back to any truststore
        truststore=$(ls "${certs_dir}"/truststore-*.p12 2>/dev/null | head -1 | xargs basename 2>/dev/null || true)
    fi

    if [[ -n "$truststore" ]]; then
        cp "${certs_dir}/${truststore}" "${tmp_dir}/${truststore}"
    else
        warn "No truststore found. ZIP will only contain the client cert."
    fi

    # Generate ATAK connection preference file
    local uuid
    uuid=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || openssl rand -hex 16 | sed 's/\(........\)\(....\)\(....\)\(....\)\(............\)/\1-\2-\3-\4-\5/')

    cat > "${tmp_dir}/config.pref" <<PREFEOF
<?xml version='1.0' encoding='ASCII' standalone='yes'?>
<preferences>
<preference version="1" name="cot_streams">
    <entry key="count" class="class java.lang.Integer">1</entry>
    <entry key="description0" class="class java.lang.String">${TAK_SERVER_NAME}</entry>
    <entry key="enabled0" class="class java.lang.Boolean">true</entry>
    <entry key="connectString0" class="class java.lang.String">${HOST_IP}:8089:ssl</entry>
    <entry key="caLocation0" class="class java.lang.String">cert/${truststore:-truststore.p12}</entry>
    <entry key="caPassword0" class="class java.lang.String">${CERT_PASS}</entry>
    <entry key="certificateLocation0" class="class java.lang.String">cert/${username}.p12</entry>
    <entry key="clientPassword0" class="class java.lang.String">${CERT_PASS}</entry>
    <entry key="enrollForCertificateWithTrust0" class="class java.lang.Boolean">true</entry>
    <entry key="useAuth0" class="class java.lang.Boolean">true</entry>
    <entry key="cacheCreds0" class="class java.lang.String">Cache credentials</entry>
</preference>
<preference version="1" name="com.atakmap.app_preferences">
    <entry key="displayServerConnectionWidget" class="class java.lang.Boolean">true</entry>
    <entry key="apiSecureServerPort" class="class java.lang.String">8443</entry>
    <entry key="apiCertEnrollmentPort" class="class java.lang.String">8446</entry>
    <entry key="locationTeam" class="class java.lang.String">Blue</entry>
    <entry key="atakRoleType" class="class java.lang.String">Team Member</entry>
</preference>
</preferences>
PREFEOF

    # Generate MANIFEST.xml
    cat > "${tmp_dir}/MANIFEST.xml" <<MANIFESTEOF
<MissionPackageManifest version="2">
<Configuration>
    <Parameter name="uid" value="${uuid}"/>
    <Parameter name="name" value="${username}-dp.zip"/>
    <Parameter name="onReceiveDelete" value="true"/>
</Configuration>
<Contents>
    <Content ignore="false" zipEntry="config.pref"/>
    <Content ignore="false" zipEntry="${username}.p12"/>
    <Content ignore="false" zipEntry="${truststore:-truststore.p12}"/>
</Contents>
</MissionPackageManifest>
MANIFESTEOF

    # Create the ZIP
    local zip_file="${output_dir}/${username}-${TAK_SERVER_NAME}.dp.zip"
    cd "${tmp_dir}"
    zip -j "${zip_file}" ./* 2>/dev/null
    cd - >/dev/null

    # Clean up
    rm -rf "${tmp_dir}"

    ok "User package created: ${zip_file}"
    echo ""
    echo -e "  ${BOLD}Deploy to ATAK/iTAK/WinTAK:${NC}"
    echo -e "  1. Copy ${CYAN}${zip_file}${NC} to the device"
    echo -e "  2. Import via: Settings > Import > Local SD"
    echo -e "  3. Certificate password: ${CERT_PASS}"
    echo ""
}

#===============================================================================
# DELETE USER
#===============================================================================
delete_user() {
    local username="$1"
    if [[ -z "$username" ]]; then
        abort "Username required: ./tak-user-manager.sh delete <username>"
    fi

    warn "This will revoke the certificate for '${username}'."
    read -rp "Continue? (y/n): " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        info "Cancelled."
        return
    fi

    info "Revoking certificate for: ${username}..."
    docker exec takserver bash -c "cd /opt/tak && java -jar utils/UserManager.jar certmod -r /opt/tak/certs/files/${username}.pem" 2>&1 || true
    ok "User '${username}' certificate revoked"
}

#===============================================================================
# LIST USERS
# Queries the TAK Server database for registered users
#===============================================================================
list_users() {
    info "Querying registered users..."
    echo ""

    # List certificate files as a proxy for users
    echo -e "${BOLD}  Client certificates on server:${NC}"
    docker exec takserver bash -c "ls -1 /opt/tak/certs/files/*.p12 2>/dev/null" | \
        grep -v 'truststore\|fed-truststore\|admin' | \
        sed 's|/opt/tak/certs/files/||;s|\.p12||' | \
        while read -r name; do
            echo -e "    ${GREEN}*${NC} ${name}"
        done

    echo ""
    echo -e "${BOLD}  Admin certificates:${NC}"
    docker exec takserver bash -c "ls -1 /opt/tak/certs/files/admin*.p12 2>/dev/null" | \
        sed 's|/opt/tak/certs/files/||;s|\.p12||' | \
        while read -r name; do
            echo -e "    ${YELLOW}*${NC} ${name} (admin)"
        done

    echo ""

    # List packaged ZIPs if any
    local pkg_dir="${TAK_RELEASE_DIR}/user-packages"
    if [[ -d "$pkg_dir" ]] && ls "${pkg_dir}"/*.zip &>/dev/null; then
        echo -e "${BOLD}  Packaged deployment ZIPs:${NC}"
        for zip_file in "${pkg_dir}"/*.zip; do
            echo -e "    ${CYAN}*${NC} $(basename "$zip_file")"
        done
        echo ""
    fi
}

#===============================================================================
# MAIN
#===============================================================================
main() {
    if [[ $# -lt 1 ]]; then
        echo -e "${BOLD}TAK Server User Manager${NC}"
        echo ""
        echo -e "${BOLD}Usage:${NC}"
        echo "  sudo $0 create <username>          Create user + cert + deployment ZIP"
        echo "  sudo $0 create <username> --admin   Create admin user"
        echo "  sudo $0 package <username>          Repackage existing certs into ZIP"
        echo "  sudo $0 delete <username>           Revoke user certificate"
        echo "  sudo $0 list                        List all users and packages"
        echo ""
        echo -e "${BOLD}Examples:${NC}"
        echo "  sudo $0 create operator1"
        echo "  sudo $0 create teamlead --admin"
        echo "  sudo $0 list"
        exit 0
    fi

    load_config
    check_container

    local command="$1"
    shift

    case "$command" in
        create)
            local username="${1:-}"
            local admin_flag="false"
            if [[ "${2:-}" == "--admin" ]]; then
                admin_flag="true"
            fi
            create_user "$username" "$admin_flag"
            ;;
        package)
            package_user "${1:-}"
            ;;
        delete)
            delete_user "${1:-}"
            ;;
        list)
            list_users
            ;;
        *)
            abort "Unknown command: ${command}. Use create, package, delete, or list."
            ;;
    esac
}

main "$@"
