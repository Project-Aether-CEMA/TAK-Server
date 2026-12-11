#!/bin/bash
#===============================================================================
# TAK Server Docker Cleanup Script
# Removes containers, images, volumes, and extracted release directories
#
# Usage: sudo ./cleanup.sh [--all]
#
#   No arguments  - stops containers and removes the deployment, keeps Docker
#                   images cached so a re-deploy builds faster
#   --all         - full cleanup including Docker images and build cache
#===============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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

FULL_CLEANUP=false
if [[ "${1:-}" == "--all" ]]; then
    FULL_CLEANUP=true
fi

#===============================================================================
# ROOT CHECK
#===============================================================================
if [[ $EUID -ne 0 ]]; then
    err "This script must be run as root (use sudo)."
    exit 1
fi

echo -e "${BOLD}${CYAN}"
echo "==========================================================="
echo "        TAK Server Docker Cleanup"
echo "==========================================================="
echo -e "${NC}"

#===============================================================================
# FIND RELEASE DIRECTORIES
#===============================================================================
RELEASE_DIRS=()
while IFS= read -r -d '' dir; do
    RELEASE_DIRS+=("$dir")
done < <(find "${SCRIPT_DIR}" -maxdepth 1 -type d -name "takserver-docker-*" -print0 2>/dev/null)

if [[ ${#RELEASE_DIRS[@]} -eq 0 ]]; then
    info "No extracted release directories found in ${SCRIPT_DIR}"
else
    echo -e "${BOLD}Found release directories:${NC}"
    for dir in "${RELEASE_DIRS[@]}"; do
        echo "  - $(basename "$dir")"
    done
    echo ""
fi

#===============================================================================
# CONFIRM
#===============================================================================
echo -e "${BOLD}This will:${NC}"
echo "  1. Stop and remove TAK Server containers (takserver, takserver-db)"
echo "  2. Remove associated Docker networks and volumes"
echo "  3. Delete extracted release directories"
echo "  4. Remove generated config files (.tak-deploy.conf)"
if [[ "$FULL_CLEANUP" == true ]]; then
    echo -e "  5. ${YELLOW}Remove all TAK Docker images and build cache${NC}"
fi
echo ""
read -rp "Are you sure? (y/n): " confirm
if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "Cleanup cancelled."
    exit 0
fi
echo ""

#===============================================================================
# STOP AND REMOVE CONTAINERS
#===============================================================================
info "Stopping TAK Server containers..."

# Try docker compose down from each release directory
for dir in "${RELEASE_DIRS[@]}"; do
    if [[ -f "${dir}/docker-compose.yml" ]]; then
        info "Running docker compose down in $(basename "$dir")..."
        cd "$dir"
        if docker compose down --remove-orphans 2>/dev/null; then
            ok "Containers stopped ($(basename "$dir"))"
        elif docker-compose down --remove-orphans 2>/dev/null; then
            ok "Containers stopped ($(basename "$dir"))"
        else
            warn "docker compose down failed in $(basename "$dir") — will remove containers manually"
        fi
        cd "${SCRIPT_DIR}"
    fi
done

# Force-remove containers by name in case compose down missed them
for container in takserver takserver-db; do
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -q "^${container}$"; then
        info "Removing container: ${container}"
        docker stop "$container" 2>/dev/null || true
        docker rm -f "$container" 2>/dev/null || true
        ok "Removed ${container}"
    fi
done

#===============================================================================
# REMOVE DOCKER VOLUMES
#===============================================================================
info "Removing TAK Docker volumes..."
for vol in $(docker volume ls -q 2>/dev/null | grep -E "takserver|tak-server" || true); do
    info "Removing volume: ${vol}"
    docker volume rm "$vol" 2>/dev/null || warn "Could not remove volume: ${vol}"
done
ok "Docker volumes cleaned"

#===============================================================================
# REMOVE DOCKER NETWORKS
#===============================================================================
info "Removing TAK Docker networks..."
for net in $(docker network ls --format '{{.Name}}' 2>/dev/null | grep -E "takserver|tak-server|_tak$" || true); do
    if [[ "$net" != "bridge" && "$net" != "host" && "$net" != "none" ]]; then
        info "Removing network: ${net}"
        docker network rm "$net" 2>/dev/null || warn "Could not remove network: ${net}"
    fi
done
ok "Docker networks cleaned"

#===============================================================================
# REMOVE DOCKER IMAGES (--all only)
#===============================================================================
if [[ "$FULL_CLEANUP" == true ]]; then
    info "Removing TAK Docker images..."
    for img in $(docker images --format '{{.Repository}}:{{.Tag}} {{.ID}}' 2>/dev/null | grep -iE "takserver|tak-server|tak-db" | awk '{print $2}' || true); do
        info "Removing image: ${img}"
        docker rmi -f "$img" 2>/dev/null || warn "Could not remove image: ${img}"
    done

    info "Pruning Docker build cache..."
    docker builder prune -f 2>/dev/null || true
    ok "Docker images and build cache cleaned"
fi

#===============================================================================
# REMOVE RELEASE DIRECTORIES
#===============================================================================
info "Removing extracted release directories..."
for dir in "${RELEASE_DIRS[@]}"; do
    info "Deleting: $(basename "$dir")"
    rm -rf "$dir"
    ok "Removed $(basename "$dir")"
done

#===============================================================================
# REMOVE LEFTOVER CONFIG FILES
#===============================================================================
if [[ -f "${SCRIPT_DIR}/.tak-deploy.conf" ]]; then
    rm -f "${SCRIPT_DIR}/.tak-deploy.conf"
    ok "Removed .tak-deploy.conf"
fi

# Remove any stale user-packages directory at the script level
if [[ -d "${SCRIPT_DIR}/user-packages" ]]; then
    warn "Found user-packages/ directory — this contains user certificate ZIPs"
    read -rp "Delete user-packages/? (y/n): " del_pkgs
    if [[ "$del_pkgs" =~ ^[Yy]$ ]]; then
        rm -rf "${SCRIPT_DIR}/user-packages"
        ok "Removed user-packages/"
    else
        info "Kept user-packages/"
    fi
fi

#===============================================================================
# SUMMARY
#===============================================================================
echo ""
echo -e "${BOLD}${GREEN}==========================================================="
echo "        Cleanup complete"
echo "===========================================================${NC}"
echo ""
echo "  You can now re-deploy with:"
echo "    sudo ./deploy-tak.sh <takserver-docker-X.X-RELEASE.zip>"
echo ""
if [[ "$FULL_CLEANUP" != true ]]; then
    echo "  Tip: Docker images were kept to speed up re-builds."
    echo "  To remove everything including images, run:"
    echo "    sudo ./cleanup.sh --all"
    echo ""
fi
