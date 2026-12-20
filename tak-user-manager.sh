#!/bin/bash
#===============================================================================
# TAK Server User Manager
# Create users, generate certificates, and package them into deployment ZIPs
#
# Usage:
#   sudo ./tak-user-manager.sh create <package> <username> [--admin]
#   sudo ./tak-user-manager.sh delete <username>
#   sudo ./tak-user-manager.sh list
#   sudo ./tak-user-manager.sh package <package> <username>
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

normalize_package_type() {
    case "$(echo "${1:-}" | tr '[:upper:]' '[:lower:]')" in
        atak) echo "atak" ;;
        itak) echo "itak" ;;
        win|wintak) echo "win" ;;
        *) abort "Package must be 'atak', 'itak', or 'win'." ;;
    esac
}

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
    local package_type="$1"
    local username="$2"
    local is_admin="${3:-false}"

    package_type=$(normalize_package_type "$package_type")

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
    package_user "$package_type" "$username"
}

#===============================================================================
# PACKAGE USER CERTS
# Creates one client-compatible ZIP in ATAK, iTAK, or WinTAK format.
#===============================================================================
package_user_legacy() {
    local package_type="$1"
    local username="$2"
    local certs_dir="${TAK_RELEASE_DIR}/tak/certs/files"
    local output_dir="${TAK_RELEASE_DIR}/user-packages"
    local tmp_dir
    tmp_dir=$(mktemp -d)

    package_type=$(normalize_package_type "$package_type")
    if [[ -z "$username" ]]; then
        abort "Username required: ./tak-user-manager.sh package <atak|itak|win> <username>"
    fi
    if [[ ! "$username" =~ ^[a-zA-Z0-9_-]+$ ]]; then
        abort "Username must contain only letters, numbers, hyphens, and underscores."
    fi
    if [[ ! -f "${certs_dir}/${username}.p12" ]]; then
        abort "No certificate found for '${username}'. Create the user first."
    fi
    mkdir -p "$output_dir"
    info "Packaging ${package_type} certificates for: ${username}..."

    local truststore=""
    if [[ -f "${certs_dir}/truststore-${INT_CA_NAME}.p12" ]]; then
        truststore="truststore-${INT_CA_NAME}.p12"
    else
        truststore=$(ls "${certs_dir}"/truststore-*.p12 2>/dev/null | head -1 | xargs basename 2>/dev/null || true)
    fi
    if [[ -z "$truststore" ]]; then
        abort "No intermediate truststore found in ${certs_dir}."
    fi

    local connect_string="${HOST_IP}:8089:ssl"
    local uuid
    uuid=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || openssl rand -hex 16 | sed 's/\(........\)\(....\)\(....\)\(....\)\(............\)/\1-\2-\3-\4-\5/')

    if [[ "$package_type" == "atak" ]]; then
        mkdir -p "${tmp_dir}/certs" "${tmp_dir}/MANIFEST"
        cp "${certs_dir}/${truststore}" "${tmp_dir}/certs/caCert.p12"
        cp "${certs_dir}/${username}.p12" "${tmp_dir}/certs/clientCert.p12"
        cat > "${tmp_dir}/certs/config.pref" <<PREFEOF
<?xml version='1.0' encoding='ASCII' standalone='yes'?>
<preferences>
    <preference version="1" name="cot_streams">
        <entry key="count" class="class java.lang.Integer">1</entry>
        <entry key="description0" class="class java.lang.String">${TAK_SERVER_NAME}</entry>
        <entry key="enabled0" class="class java.lang.Boolean">true</entry>
        <entry key="connectString0" class="class java.lang.String">${connect_string}</entry>
        <entry key="caLocation0" class="class java.lang.String">cert/caCert.p12</entry>
        <entry key="caPassword0" class="class java.lang.String">${CERT_PASS}</entry>
        <entry key="clientPassword0" class="class java.lang.String">${CERT_PASS}</entry>
        <entry key="certificateLocation0" class="class java.lang.String">cert/clientCert.p12</entry>
    </preference>
    <preference version="1" name="com.atakmap.app_preferences">
        <entry key="displayServerConnectionWidget" class="class java.lang.Boolean">true</entry>
    </preference>
</preferences>
PREFEOF
        cat > "${tmp_dir}/MANIFEST/manifest.xml" <<MANIFESTEOF
<MissionPackageManifest version="2">
  <Configuration>
    <Parameter name="uid" value="${uuid}"/>
    <Parameter name="name" value="TAK_Server.zip"/>
    <Parameter name="onReceiveDelete" value="true"/>
  </Configuration>
  <Contents>
    <Content ignore="false" zipEntry="certs/config.pref"/>
    <Content ignore="false" zipEntry="certs/caCert.p12"/>
  </Contents>
</MissionPackageManifest>
MANIFESTEOF
        local zip_file="${output_dir}/${username}_ATAK.zip"
        (cd "${tmp_dir}" && zip -qr "${zip_file}" certs MANIFEST)
    else
        cp "${certs_dir}/${truststore}" "${tmp_dir}/server.p12"
        cp "${certs_dir}/${username}.p12" "${tmp_dir}/iphone.p12"
        cat > "${tmp_dir}/tak-server.pref" <<PREFEOF
<?xml version='1.0' encoding='ASCII' standalone='yes'?>
<preferences>
    <preference version="1" name="cot_streams">
        <entry key="count" class="class java.lang.Integer">1</entry>
        <entry key="description0" class="class java.lang.String">${TAK_SERVER_NAME}</entry>
        <entry key="enabled0" class="class java.lang.Boolean">true</entry>
        <entry key="connectString0" class="class java.lang.String">${connect_string}</entry>
    </preference>
    <preference version="1" name="com.atakmap.app_preferences">
        <entry key="displayServerConnectionWidget" class="class java.lang.Boolean">true</entry>
        <entry key="caLocation" class="class java.lang.String">server.p12</entry>
        <entry key="caPassword" class="class java.lang.String">${CERT_PASS}</entry>
        <entry key="clientPassword" class="class java.lang.String">${CERT_PASS}</entry>
        <entry key="certificateLocation" class="class java.lang.String">iphone.p12</entry>
    </preference>
</preferences>
PREFEOF
        cat > "${tmp_dir}/manifest.xml" <<MANIFESTEOF
<MissionPackageManifest version="2">
<Configuration>
    <Parameter name="uid" value="${uuid}"/>
    <Parameter name="name" value="${TAK_SERVER_NAME//[^A-Za-z0-9]/_}_${username}"/>
    <Parameter name="onReceiveDelete" value="true"/>
</Configuration>
<Contents>
    <Content ignore="false" zipEntry="iphone.p12"/>
    <Content ignore="false" zipEntry="server.p12"/>
    <Content ignore="false" zipEntry="tak-server.pref"/>
</Contents>
</MissionPackageManifest>
MANIFESTEOF
        local zip_file="${output_dir}/${username}_iTAK.zip"
        (cd "${tmp_dir}" && zip -qr "${zip_file}" iphone.p12 server.p12 tak-server.pref manifest.xml)
    fi

    rm -rf "${tmp_dir}"
    ok "${package_type} package created: ${zip_file}"
    echo ""
    echo -e "  ${BOLD}Deploy to ${package_type}:${NC}"
    echo -e "  1. Copy ${CYAN}${zip_file}${NC} to the device"
    echo -e "  2. Import via: Settings > Import > Local SD"
    echo -e "  3. Certificate password: ${CERT_PASS}"
    echo ""
}

#===============================================================================
# PACKAGE USER CERTS USING THE USER MANAGER TEMPLATES
# ATAK, iTAK, and WinTAK use the generated client certificate directly. This avoids
# prompting for TAK Server username/password credentials during import.
#===============================================================================
package_user() {
    local package_type
    package_type=$(normalize_package_type "$1")
    local username="$2"
    local certs_dir="${TAK_RELEASE_DIR}/tak/certs/files"
    local output_dir="${TAK_RELEASE_DIR}/user-packages"
    local tmp_dir
    tmp_dir=$(mktemp -d)

    if [[ -z "$username" ]]; then
        abort "Username required: ./tak-user-manager.sh package <atak|itak|win> <username>"
    fi
    if [[ ! "$username" =~ ^[a-zA-Z0-9_-]+$ ]]; then
        abort "Username must contain only letters, numbers, hyphens, and underscores."
    fi
    if [[ ! -f "${certs_dir}/${username}.p12" ]]; then
        abort "No certificate found for '${username}'. Create the user first."
    fi
    mkdir -p "$output_dir"

    local truststore=""
    if [[ -f "${certs_dir}/truststore-${INT_CA_NAME}.p12" ]]; then
        truststore="truststore-${INT_CA_NAME}.p12"
    else
        truststore=$(ls "${certs_dir}"/truststore-*.p12 2>/dev/null | head -1 | xargs basename 2>/dev/null || true)
    fi
    if [[ -z "$truststore" ]]; then
        abort "No intermediate truststore found in ${certs_dir}."
    fi

    local connect_string="${HOST_IP}:8089:ssl"
    local uuid
    uuid=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || openssl rand -hex 16 | sed 's/\(........\)\(....\)\(....\)\(....\)\(............\)/\1-\2-\3-\4-\5/')

    if [[ "$package_type" == "win" ]]; then
        # WinTAK imports the connection package from an outer data package.
        # Keep the certs and config in a nested package, each under a random
        # folder, so Import Manager processes the inner package on extraction.
        local outer_dir="${tmp_dir}/outer"
        local inner_dir="${tmp_dir}/inner"
        local outer_folder inner_folder inner_name uuid_inner
        outer_folder=$(openssl rand -hex 16)
        inner_folder=$(openssl rand -hex 16)
        uuid_inner=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || openssl rand -hex 16)
        inner_name="${username}_WinTAK_inner.zip"

        mkdir -p "${inner_dir}/MANIFEST" "${inner_dir}/${inner_folder}" \
                 "${outer_dir}/MANIFEST" "${outer_dir}/${outer_folder}"
        cp "${certs_dir}/${truststore}" "${inner_dir}/${inner_folder}/caCert.p12"
        cp "${certs_dir}/${username}.p12" "${inner_dir}/${inner_folder}/clientCert.p12"
        cat > "${inner_dir}/${inner_folder}/config.pref" <<PREFEOF
<?xml version='1.0' encoding='ASCII' standalone='yes'?>
<preferences>
  <preference version="1" name="cot_streams">
    <entry key="count" class="class java.lang.Integer">1</entry>
    <entry key="description0" class="class java.lang.String">${TAK_SERVER_NAME}</entry>
    <entry key="enabled0" class="class java.lang.Boolean">true</entry>
    <entry key="connectString0" class="class java.lang.String">${connect_string}</entry>
    <entry key="caLocation0" class="class java.lang.String">cert/caCert.p12</entry>
    <entry key="caPassword0" class="class java.lang.String">${CERT_PASS}</entry>
    <entry key="clientPassword0" class="class java.lang.String">${CERT_PASS}</entry>
    <entry key="certificateLocation0" class="class java.lang.String">cert/clientCert.p12</entry>
  </preference>
  <preference version="1" name="com.atakmap.app_preferences">
    <entry key="displayServerConnectionWidget" class="class java.lang.Boolean">true</entry>
  </preference>
</preferences>
PREFEOF
        cat > "${inner_dir}/MANIFEST/manifest.xml" <<MANIFESTEOF
<MissionPackageManifest version="2">
  <Configuration>
    <Parameter name="uid" value="${uuid_inner}"/>
    <Parameter name="name" value="${inner_name}"/>
    <Parameter name="onReceiveDelete" value="true"/>
  </Configuration>
  <Contents>
    <Content ignore="false" zipEntry="${inner_folder}/config.pref"/>
    <Content ignore="false" zipEntry="${inner_folder}/caCert.p12"/>
    <Content ignore="false" zipEntry="${inner_folder}/clientCert.p12"/>
  </Contents>
</MissionPackageManifest>
MANIFESTEOF
        (cd "${inner_dir}" && zip -qr "${outer_dir}/${outer_folder}/${inner_name}" MANIFEST "${inner_folder}")

        cat > "${outer_dir}/MANIFEST/manifest.xml" <<MANIFESTEOF
<MissionPackageManifest version="2">
  <Configuration>
    <Parameter name="uid" value="${uuid}"/>
    <Parameter name="name" value="${username}_WinTAK.zip"/>
    <Parameter name="onReceiveDelete" value="true"/>
  </Configuration>
  <Contents>
    <Content ignore="false" zipEntry="${outer_folder}/${inner_name}"/>
  </Contents>
</MissionPackageManifest>
MANIFESTEOF
        local zip_file="${output_dir}/${username}_WinTAK.zip"
        (cd "${outer_dir}" && zip -qr "$zip_file" MANIFEST "${outer_folder}")
    elif [[ "$package_type" == "atak" ]]; then
        mkdir -p "${tmp_dir}/certs" "${tmp_dir}/MANIFEST"
        cp "${certs_dir}/${truststore}" "${tmp_dir}/certs/caCert.p12"
        cp "${certs_dir}/${username}.p12" "${tmp_dir}/certs/clientCert.p12"
        cat > "${tmp_dir}/certs/config.pref" <<PREFEOF
<?xml version='1.0' encoding='ASCII' standalone='yes'?>
<preferences>
  <preference version="1" name="cot_streams">
    <entry key="count" class="class java.lang.Integer">1</entry>
    <entry key="description0" class="class java.lang.String">${TAK_SERVER_NAME}</entry>
    <entry key="enabled0" class="class java.lang.Boolean">true</entry>
    <entry key="connectString0" class="class java.lang.String">${connect_string}</entry>
    <entry key="caLocation0" class="class java.lang.String">cert/caCert.p12</entry>
    <entry key="caPassword0" class="class java.lang.String">${CERT_PASS}</entry>
    <entry key="clientPassword0" class="class java.lang.String">${CERT_PASS}</entry>
    <entry key="certificateLocation0" class="class java.lang.String">cert/clientCert.p12</entry>
  </preference>
  <preference version="1" name="com.atakmap.app_preferences">
    <entry key="displayServerConnectionWidget" class="class java.lang.Boolean">true</entry>
    <entry key="locationCallsign" class="class java.lang.String">${username}</entry>
    <entry key="locationTeam" class="class java.lang.String">Blue</entry>
    <entry key="atakRoleType" class="class java.lang.String">Team Member</entry>
  </preference>
</preferences>
PREFEOF
        cat > "${tmp_dir}/MANIFEST/manifest.xml" <<MANIFESTEOF
<MissionPackageManifest version="2">
  <Configuration>
    <Parameter name="uid" value="${uuid}"/>
    <Parameter name="name" value="${TAK_SERVER_NAME} - ${username} (${package_type})"/>
    <Parameter name="onReceiveDelete" value="true"/>
  </Configuration>
  <Contents>
    <Content ignore="false" zipEntry="certs/config.pref"/>
    <Content ignore="false" zipEntry="certs/caCert.p12"/>
    <Content ignore="false" zipEntry="certs/clientCert.p12"/>
  </Contents>
</MissionPackageManifest>
MANIFESTEOF
        local zip_file="${output_dir}/${username}_ATAK.zip"
        (cd "${tmp_dir}" && zip -qr "$zip_file" certs MANIFEST)
    else
        cp "${certs_dir}/${truststore}" "${tmp_dir}/caCert.p12"
        cp "${certs_dir}/${username}.p12" "${tmp_dir}/clientCert.p12"
        cat > "${tmp_dir}/config.pref" <<PREFEOF
<?xml version='1.0' encoding='ASCII' standalone='yes'?>
<preferences>
  <preference version="1" name="cot_streams">
    <entry key="count" class="class java.lang.Integer">1</entry>
    <entry key="description0" class="class java.lang.String">${TAK_SERVER_NAME}</entry>
    <entry key="enabled0" class="class java.lang.Boolean">true</entry>
    <entry key="connectString0" class="class java.lang.String">${connect_string}</entry>
  </preference>
  <preference version="1" name="com.atakmap.app_preferences">
    <entry key="displayServerConnectionWidget" class="class java.lang.Boolean">true</entry>
    <entry key="caLocation" class="class java.lang.String">cert/caCert.p12</entry>
    <entry key="caPassword" class="class java.lang.String">${CERT_PASS}</entry>
    <entry key="clientPassword" class="class java.lang.String">${CERT_PASS}</entry>
    <entry key="certificateLocation" class="class java.lang.String">cert/clientCert.p12</entry>
  </preference>
</preferences>
PREFEOF
        local zip_file="${output_dir}/${username}_iTAK.zip"
        (cd "${tmp_dir}" && zip -qr "$zip_file" config.pref caCert.p12 clientCert.p12)
    fi

    rm -rf "$tmp_dir"
    ok "${package_type} package created: ${zip_file}"
    echo ""
    echo -e "  ${BOLD}Deploy to ${package_type}:${NC}"
    echo -e "  1. Copy ${CYAN}${zip_file}${NC} to the device"
    if [[ "$package_type" == "win" ]]; then
        echo -e "  2. In WinTAK, use Import Manager > Import Files and select the ZIP"
    else
        echo -e "  2. Import via: Settings > Import > Local SD"
    fi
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
        echo "  sudo $0 create atak <username>      Create user + ATAK ZIP"
        echo "  sudo $0 create itak <username>       Create user + iTAK ZIP"
        echo "  sudo $0 create <package> <username> --admin"
        echo "  sudo $0 package atak <username>     Repackage an ATAK ZIP"
        echo "  sudo $0 package itak <username>      Repackage an iTAK ZIP"
        echo "  sudo $0 package win <username>       Create a WinTAK ZIP"
        echo "  sudo $0 delete <username>           Revoke user certificate"
        echo "  sudo $0 list                        List all users and packages"
        echo ""
        echo -e "${BOLD}Examples:${NC}"
        echo "  sudo $0 create atak operator1"
        echo "  sudo $0 package atak Test"
        echo "  sudo $0 package win Test"
        echo "  sudo $0 create itak teamlead --admin"
        echo "  sudo $0 list"
        exit 0
    fi

    load_config
    check_container

    local command="$1"
    shift

    case "$command" in
        create)
            local package_type="${1:-}"
            local username="${2:-}"
            local admin_flag="false"
            if [[ "${3:-}" == "--admin" ]]; then
                admin_flag="true"
            fi
            create_user "$package_type" "$username" "$admin_flag"
            ;;
        package)
            package_user "${1:-}" "${2:-}"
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
