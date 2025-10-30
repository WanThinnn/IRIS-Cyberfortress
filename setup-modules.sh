#!/bin/bash
#
# Script to automatically install all IRIS modules to Docker containers
# This script should be run by systemd on service start (ExecStartPost)
# 
# Usage: ./setup-modules.sh
# Or in systemd: ExecStartPost=/home/wanthinnn/iris-web/setup-modules.sh
#

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULES_DIR="$SCRIPT_DIR"
LOG_FILE="/var/log/iris-modules-setup.log"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Create log file
touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/iris-modules-setup.log"

# Logging functions
log() {
    echo -e "${GREEN}[$(date +'%Y-%m-%d %H:%M:%S')]${NC} $1" | tee -a "$LOG_FILE"
}

error() {
    echo -e "${RED}[$(date +'%Y-%m-%d %H:%M:%S')] ERROR:${NC} $1" | tee -a "$LOG_FILE"
}

warning() {
    echo -e "${YELLOW}[$(date +'%Y-%m-%d %H:%M:%S')] WARNING:${NC} $1" | tee -a "$LOG_FILE"
}

info() {
    echo -e "${BLUE}[$(date +'%Y-%m-%d %H:%M:%S')] INFO:${NC} $1" | tee -a "$LOG_FILE"
}

# Check if containers are running
check_containers() {
    info "Checking IRIS containers..."
    
    # Wait for containers to be ready
    local max_attempts=30
    local attempt=0
    
    while [ $attempt -lt $max_attempts ]; do
        if docker ps 2>/dev/null | grep -q iriswebapp_app && docker ps | grep -q iriswebapp_worker; then
            log "✅ All containers are running"
            return 0
        fi
        
        attempt=$((attempt + 1))
        if [ $attempt -lt $max_attempts ]; then
            info "Waiting for containers... ($attempt/$max_attempts)"
            sleep 2
        fi
    done
    
    error "Containers not ready after $(($max_attempts * 2)) seconds"
    return 1
}

# Install a single module
install_module() {
    local module_path="$1"
    local module_name="$2"
    
    if [ ! -d "$module_path" ]; then
        warning "Module directory not found: $module_path"
        return 0
    fi
    
    log "================================================"
    log "Installing $module_name"
    log "================================================"
    
    cd "$module_path" || return 1
    
    # Step 1: Clean old builds
    info "[1/5] Cleaning old build artifacts..."
    rm -rf build dist *.egg-info iris_*.egg-info 2>/dev/null || true
    
    # Step 2: Build wheel
    info "[2/5] Building wheel package..."
    if ! python3 setup.py bdist_wheel >> "$LOG_FILE" 2>&1; then
        error "Failed to build wheel for $module_name"
        return 1
    fi
    
    WHEEL_FILE=$(ls dist/*.whl 2>/dev/null | head -1)
    if [ -z "$WHEEL_FILE" ]; then
        error "No wheel file found for $module_name"
        return 1
    fi
    
    WHEEL_NAME=$(basename "$WHEEL_FILE")
    log "Built: $WHEEL_FILE"
    
    # Step 3: Copy to app container
    info "[3/5] Copying wheel to iriswebapp_app..."
    if ! docker cp "$WHEEL_FILE" iriswebapp_app:/tmp/ >> "$LOG_FILE" 2>&1; then
        error "Failed to copy wheel to iriswebapp_app"
        return 1
    fi
    
    # Step 4: Copy to worker container
    info "[4/5] Copying wheel to iriswebapp_worker..."
    if ! docker cp "$WHEEL_FILE" iriswebapp_worker:/tmp/ >> "$LOG_FILE" 2>&1; then
        error "Failed to copy wheel to iriswebapp_worker"
        return 1
    fi
    
    # Step 5a: Install in app container
    info "[5/5] Installing in iriswebapp_app..."
    if ! docker exec iriswebapp_app /opt/venv/bin/pip install --force-reinstall "/tmp/$WHEEL_NAME" >> "$LOG_FILE" 2>&1; then
        error "Failed to install $module_name in iriswebapp_app"
        return 1
    fi
    
    # Step 5b: Install in worker container
    info "[6/6] Installing in iriswebapp_worker..."
    if ! docker exec iriswebapp_worker /opt/venv/bin/pip install --force-reinstall "/tmp/$WHEEL_NAME" >> "$LOG_FILE" 2>&1; then
        error "Failed to install $module_name in iriswebapp_worker"
        return 1
    fi
    
    log "✅ $module_name installed successfully"
    return 0
}

# Restart containers to apply changes
restart_containers() {
    log "Restarting IRIS containers to apply module changes..."
    
    docker restart iriswebapp_app iriswebapp_worker >> "$LOG_FILE" 2>&1
    
    log "Waiting 5 seconds for containers to stabilize..."
    sleep 5
    
    log "✅ Containers restarted"
    return 0
}

# Main execution
main() {
    log "=========================================="
    log "IRIS Modules Auto-Setup Script"
    log "=========================================="
    log "Script directory: $SCRIPT_DIR"
    log "Log file: $LOG_FILE"
    
    # Check if containers are running
    if ! check_containers; then
        error "Cannot proceed - containers not available"
        return 1
    fi
    
    local modules_installed=0
    
    # Install iris-misp-pusher
    if [ -d "$MODULES_DIR/iris-misp-pusher" ]; then
        if install_module "$MODULES_DIR/iris-misp-pusher" "iris-misp-pusher"; then
            modules_installed=$((modules_installed + 1))
        else
            error "Failed to install iris-misp-pusher"
        fi
    else
        warning "iris-misp-pusher directory not found"
    fi
    
    # Install iris-intelowl-module-2
    if [ -d "$MODULES_DIR/iris-intelowl-module-2" ]; then
        if install_module "$MODULES_DIR/iris-intelowl-module-2" "iris-intelowl-module-2"; then
            modules_installed=$((modules_installed + 1))
        else
            error "Failed to install iris-intelowl-module-2"
        fi
    else
        warning "iris-intelowl-module-2 directory not found"
    fi
    
    if [ $modules_installed -gt 0 ]; then
        restart_containers
    fi
    
    log "=========================================="
    log "✅ Module setup completed!"
    log "=========================================="
    log "Modules installed: $modules_installed"
    log "Full log: $LOG_FILE"
    
    return 0
}

# Run main function
main "$@"
exit $?
