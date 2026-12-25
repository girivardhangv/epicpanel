#!/usr/bin/env bash
# ==============================================================================
# EpicPanel Safe Uninstaller
# Official URL: https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/uninstall.sh
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/uninstall.sh | sudo bash -s -- --component panel
#   curl -fsSL https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/uninstall.sh | sudo bash -s -- --component agent
#   curl -fsSL https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/uninstall.sh | sudo bash -s -- --component all --purge-data
# ==============================================================================
set -euo pipefail

ROOT_PREFIX="${EPICPANEL_TEST_ROOT:-}"
COMPONENT=""
PURGE_DATA=false
YES_MODE=false

log_info()  { printf "\033[1;34m[epicpanel-uninstall]\033[0m %s\n" "$*" >&2; }
log_ok()    { printf "\033[1;32m[epicpanel-uninstall]\033[0m %s\n" "$*" >&2; }
log_error() { printf "\033[1;31m[epicpanel-uninstall] ERROR:\033[0m %s\n" "$*" >&2; }

usage() {
    cat <<'EOF'
EpicPanel Uninstaller (https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/uninstall.sh)

Options:
  --component <panel|agent|all>  Component to remove (auto-detected if omitted)
  --purge-data                   Also remove state/data/database directories
  -y, --yes                      Skip interactive confirmation
  -h, --help                     Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --component)
            [[ $# -lt 2 ]] && { log_error "--component requires panel, agent, or all"; exit 1; }
            COMPONENT="$2"; shift 2 ;;
        --purge-data) PURGE_DATA=true; shift ;;
        -y|--yes) YES_MODE=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) log_error "Unknown option: $1"; usage >&2; exit 1 ;;
    esac
done

if [[ -z "${ROOT_PREFIX}" && "${EUID}" -ne 0 ]]; then
    log_error "Run as root (sudo bash)."
    exit 1
fi

panel_present=false
agent_present=false
[[ -f "${ROOT_PREFIX}/etc/epicpanel/api.env" || -L "${ROOT_PREFIX}/opt/epicpanel/current" ]] && panel_present=true
[[ -f "${ROOT_PREFIX}/etc/epicpanel/agent.env" || -L "${ROOT_PREFIX}/opt/epicpanel/agent/current" ]] && agent_present=true

if [[ -z "${COMPONENT}" ]]; then
    if [[ "${panel_present}" == true && "${agent_present}" == true ]]; then
        COMPONENT="all"
    elif [[ "${panel_present}" == true ]]; then
        COMPONENT="panel"
    elif [[ "${agent_present}" == true ]]; then
        COMPONENT="agent"
    else
        log_info "No EpicPanel installation detected."
        exit 0
    fi
fi

extra_flags=()
[[ "${PURGE_DATA}" == true ]] && extra_flags+=("--purge-data")
[[ "${YES_MODE}" == true ]] && extra_flags+=("--yes")

remove_panel() {
    local panel_uninst="${ROOT_PREFIX}/opt/epicpanel/current/deploy/installer/uninstall-panel.sh"
    if [[ -f "${panel_uninst}" ]]; then
        bash "${panel_uninst}" "${extra_flags[@]}"
    else
        log_info "Stopping and removing EpicPanel Control Plane files..."
        if [[ -z "${ROOT_PREFIX}" ]] && command -v systemctl >/dev/null 2>&1; then
            systemctl stop epicpanel-api epicpanel-worker 2>/dev/null || true
            systemctl disable epicpanel-api epicpanel-worker 2>/dev/null || true
        fi
        rm -f "${ROOT_PREFIX}/etc/systemd/system/epicpanel-api.service" \
              "${ROOT_PREFIX}/etc/systemd/system/epicpanel-worker.service" \
              "${ROOT_PREFIX}/etc/epicpanel/api.env" \
              "${ROOT_PREFIX}/etc/epicpanel/worker.env" \
              "${ROOT_PREFIX}/usr/local/bin/epicpanel-api" \
              "${ROOT_PREFIX}/usr/local/bin/epicpanel-worker" \
              "${ROOT_PREFIX}/usr/local/bin/epicpanel-updater"
        rm -rf "${ROOT_PREFIX}/opt/epicpanel/releases" \
               "${ROOT_PREFIX}/opt/epicpanel/current" \
               "${ROOT_PREFIX}/opt/epicpanel/shared" \
               "${ROOT_PREFIX}/opt/epicpanel/backups" \
               "${ROOT_PREFIX}/opt/epicpanel/web"
    fi
}

remove_agent() {
    log_info "Stopping and removing EpicPanel Node Agent..."
    if [[ -z "${ROOT_PREFIX}" ]] && command -v systemctl >/dev/null 2>&1; then
        systemctl stop epicpanel-agent 2>/dev/null || true
        systemctl disable epicpanel-agent 2>/dev/null || true
        systemctl daemon-reload 2>/dev/null || true
    fi
    rm -f "${ROOT_PREFIX}/etc/systemd/system/epicpanel-agent.service" \
          "${ROOT_PREFIX}/etc/epicpanel/agent.env" \
          "${ROOT_PREFIX}/etc/epicpanel/agent.key" \
          "${ROOT_PREFIX}/etc/epicpanel/agent.pub" \
          "${ROOT_PREFIX}/usr/local/bin/epicpanel-agent"
    rm -rf "${ROOT_PREFIX}/opt/epicpanel/agent"
    if [[ "${PURGE_DATA}" == true ]]; then
        rm -rf "${ROOT_PREFIX}/var/lib/epicpanel/agent"
    fi
}

case "${COMPONENT}" in
    panel) remove_panel ;;
    agent) remove_agent ;;
    all) remove_panel; remove_agent ;;
    *) log_error "Invalid --component '${COMPONENT}'. Expected panel, agent, or all."; exit 1 ;;
esac

if [[ ! -f "${ROOT_PREFIX}/etc/epicpanel/api.env" && ! -f "${ROOT_PREFIX}/etc/epicpanel/agent.env" ]]; then
    rm -f "${ROOT_PREFIX}/etc/epicpanel/release-keys.json"
    rmdir "${ROOT_PREFIX}/etc/epicpanel" 2>/dev/null || true
    rmdir "${ROOT_PREFIX}/opt/epicpanel" 2>/dev/null || true
fi

log_ok "Uninstall completed (${COMPONENT})."
