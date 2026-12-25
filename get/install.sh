#!/usr/bin/env bash
# ==============================================================================
# EpicPanel Control Plane Bootstrap Installer
# Official URL: https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/install.sh
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/install.sh | sudo bash
#   curl -fsSL https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/install.sh | sudo bash -s -- --channel beta --domain panel.example.com
#
# Security guarantees:
#   - HTTPS-only transport (TLS 1.2+, HTTPS-only redirects) unless explicit --allow-insecure-http test flag.
#   - Cryptographic Ed25519 signature verification over release manifests via embedded root keys BEFORE trusting URLs.
#   - Allowed binary URL prefix enforcement restricting downloads to GitHub Releases.
#   - Pre-extraction SHA-256, exact byte length, and tar path/symlink/hardlink safety checks.
#   - Never accepts admin password, admin email, or panel name as CLI arguments;
#     initial setup uses EpicPanel's browser one-time setup token flow.
# ==============================================================================
set -euo pipefail

readonly EP_GET_VERSION="1.0.0"
readonly DEFAULT_INSTALL_BASE="https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get"
readonly DEFAULT_UPDATES_URL="https://raw.githubusercontent.com/girivardhangv/epicpanel/main/updates"
readonly DEFAULT_RELEASE_BASE="https://github.com/girivardhangv/epicpanel/releases/download"
readonly DEFAULT_CHANNEL="stable"

# Public Ed25519 root keyset matching deploy/keys/release-keys.json (no private keys).
read -r -d '' EMBEDDED_RELEASE_KEYS_JSON <<'__EPICPANEL_KEYS__' || true
{
  "keys": [
    {
      "algorithm": "ed25519",
      "fingerprint_sha256": "4ee96a05d2fb5088974f09cc78923d8346f6aa17416c078ec44870dbdce9f002",
      "key_id": "ep-release-2026",
      "not_after": "2028-12-24T16:33:11Z",
      "not_before": "2026-12-25T16:33:11Z",
      "public_key_base64": "iZhBKlbSIUwv+rhqE3Uk2sXCKukv54u0tzLdWmTGwqk=",
      "public_key_pem": "-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEAiZhBKlbSIUwv+rhqE3Uk2sXCKukv54u0tzLdWmTGwqk=\n-----END PUBLIC KEY-----\n",
      "status": "active"
    }
  ],
  "revision": 1798216391,
  "schema_version": 1,
  "signature": {
    "key_id": "ep-release-2026",
    "algorithm": "ed25519",
    "signed_at": "2026-12-25T16:33:11Z",
    "value": "4FBX5I6oXh19jeu72uZy+GeczNoMtxav2aRciw5njb/GgfA5qPJF23XbuUkUvnH838CXS3+LOonhMKX8hvBUDw=="
  },
  "updated_at": "2026-12-25T16:33:11Z"
}
__EPICPANEL_KEYS__

ROOT_PREFIX="${EPICPANEL_TEST_ROOT:-}"
CHANNEL="${EPICPANEL_CHANNEL:-${DEFAULT_CHANNEL}}"
RUNTIME_CHANNEL="${EPICPANEL_RUNTIME_CHANNEL:-}"
if [[ -z "${RUNTIME_CHANNEL}" && -f "${ROOT_PREFIX}/etc/epicpanel/updates.yaml" ]]; then
    RUNTIME_CHANNEL="$(awk -F: '$1 == "runtime_channel" { gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit }' "${ROOT_PREFIX}/etc/epicpanel/updates.yaml")"
fi
RUNTIME_CHANNEL="${RUNTIME_CHANNEL:-stable}"
INSTALL_BASE="${EPICPANEL_INSTALL_BASE:-${DEFAULT_INSTALL_BASE}}"
UPDATES_URL="${EPICPANEL_UPDATE_BASE:-${EPICPANEL_UPDATES_URL:-${DEFAULT_UPDATES_URL}}}"
RELEASE_BASE="${EPICPANEL_RELEASE_BASE:-${DEFAULT_RELEASE_BASE}}"
if [[ "${UPDATES_URL}" == *"updates.epicutils.app"* || "${UPDATES_URL}" == *"downloads.epicutils.app"* ]]; then
    UPDATES_URL="${DEFAULT_UPDATES_URL}"
fi
if [[ "${RELEASE_BASE}" == *"downloads.epicutils.app"* ]]; then
    RELEASE_BASE="${DEFAULT_RELEASE_BASE}"
fi
DOMAIN=""
TARGET_VERSION=""
BUNDLE_PATH=""
YES_MODE=false
SKIP_PORT_CHECK=false
ALLOW_INSECURE_HTTP=false
LETSENCRYPT=false
ACME_EMAIL=""
NGINX_MODE="${EPICPANEL_NGINX_MODE:-auto}"
POSTGRESQL_MODE="${EPICPANEL_POSTGRESQL_MODE:-auto}"
REDIS_MODE="${EPICPANEL_REDIS_MODE:-auto}"
SOURCE_ONLY=false
OS_ID=""
OS_VERSION_ID=""
OS_FAMILY=""
WORK_TMPDIR=""
LOCK_FD=""

log_info()  { printf "\033[1;34m[epicpanel-get]\033[0m %s\n" "$*" >&2; }
log_ok()    { printf "\033[1;32m[epicpanel-get]\033[0m %s\n" "$*" >&2; }
log_warn()  { printf "\033[1;33m[epicpanel-get]\033[0m %s\n" "$*" >&2; }
log_error() { printf "\033[1;31m[epicpanel-get] ERROR:\033[0m %s\n" "$*" >&2; }

cleanup() {
    if [[ -n "${LOCK_FD}" ]]; then
        eval "exec ${LOCK_FD}>&-" 2>/dev/null || true
    fi
    if [[ -n "${WORK_TMPDIR}" && -d "${WORK_TMPDIR}" ]]; then
        rm -rf "${WORK_TMPDIR}"
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
EpicPanel Control Plane Installer (${INSTALL_BASE}/install.sh)

Usage:
  curl -fsSL ${INSTALL_BASE}/install.sh | sudo bash
  curl -fsSL ${INSTALL_BASE}/install.sh | sudo bash -s -- [OPTIONS]

Options:
  --channel <stable|beta|dev>   Release channel to install (default: stable)
  --runtime-channel <stable|beta|dev> Runtime release channel (default: stable; independent from --channel)
  --domain <fqdn|ip>            Panel domain or IP address
  --letsencrypt                 Request a Let's Encrypt certificate (requires --domain)
  --acme-email <email>          Let's Encrypt account email (optional)
  --nginx-mode <auto|managed|system> Nginx runtime mode (default: auto -> managed on fresh installs)
  --postgresql-mode <auto|managed|system> PostgreSQL runtime mode (default: auto -> managed on fresh installs)
  --redis-mode <auto|managed|system> Redis runtime mode (default: auto -> managed on fresh installs)
  --updates-url <url>           Override updates metadata base URL (HTTPS required)
  --release-base <url>          Override allowed binary release base URL (HTTPS required)
  --version <semver>            Verify manifest matches exact expected version (e.g. 1.0.0)
  --bundle <path>               Use a pre-downloaded verified release tarball
  --skip-port-check             Skip port 80/443/8080/8082 conflict check
  --allow-insecure-http         Allow plain HTTP endpoints (testing only)
  -y, --yes                     Non-interactive defaults
  -h, --help                    Show this help message
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --channel)
                [[ $# -lt 2 ]] && { log_error "--channel requires a value"; exit 1; }
                CHANNEL="$2"; shift 2 ;;
            --runtime-channel)
                [[ $# -lt 2 ]] && { log_error "--runtime-channel requires a value"; exit 1; }
                RUNTIME_CHANNEL="$2"; shift 2 ;;
            --domain)
                [[ $# -lt 2 ]] && { log_error "--domain requires a value"; exit 1; }
                DOMAIN="$2"; shift 2 ;;
            --letsencrypt)
                LETSENCRYPT=true; shift ;;
            --acme-email)
                [[ $# -lt 2 ]] && { log_error "--acme-email requires a value"; exit 1; }
                ACME_EMAIL="$2"; shift 2 ;;
            --nginx-mode)
                [[ $# -lt 2 ]] && { log_error "--nginx-mode requires a value"; exit 1; }
                NGINX_MODE="$2"; shift 2 ;;
            --postgresql-mode|--pgsql-mode|--postgres-mode)
                [[ $# -lt 2 ]] && { log_error "$1 requires a value"; exit 1; }
                POSTGRESQL_MODE="$2"; shift 2 ;;
            --redis-mode)
                [[ $# -lt 2 ]] && { log_error "--redis-mode requires a value"; exit 1; }
                REDIS_MODE="$2"; shift 2 ;;
            --updates-url)
                [[ $# -lt 2 ]] && { log_error "--updates-url requires a value"; exit 1; }
                UPDATES_URL="$2"; shift 2 ;;
            --release-base)
                [[ $# -lt 2 ]] && { log_error "--release-base requires a value"; exit 1; }
                RELEASE_BASE="$2"; shift 2 ;;
            --version)
                [[ $# -lt 2 ]] && { log_error "--version requires a value"; exit 1; }
                TARGET_VERSION="${2#v}"; shift 2 ;;
            --bundle)
                [[ $# -lt 2 ]] && { log_error "--bundle requires a path"; exit 1; }
                BUNDLE_PATH="$2"; shift 2 ;;
            --skip-port-check)
                SKIP_PORT_CHECK=true; shift ;;
            --allow-insecure-http)
                ALLOW_INSECURE_HTTP=true; shift ;;
            -y|--yes)
                YES_MODE=true; shift ;;
            --source-only)
                SOURCE_ONLY=true; shift ;;
            --admin-password|--admin-email|--panel-name)
                log_error "Flag '$1' is not supported. EpicPanel never accepts admin credentials via CLI or CI/CD; complete setup in your browser using the generated one-time setup token."
                exit 1 ;;
            -h|--help)
                usage; exit 0 ;;
            *)
                log_error "Unknown argument: $1"
                usage >&2
                exit 1 ;;
        esac
    done

    case "${CHANNEL}" in
        stable|beta|dev) ;;
        *)
            log_error "Unsupported channel '${CHANNEL}'. Expected stable, beta, or dev."
            exit 1 ;;
    esac
    case "${RUNTIME_CHANNEL}" in
        stable|beta|dev) ;;
        *) log_error "Unsupported runtime channel '${RUNTIME_CHANNEL}'. Expected stable, beta, or dev."; exit 1 ;;
    esac
    case "${NGINX_MODE}" in
        auto|managed|system) ;;
        *) log_error "Unsupported nginx mode '${NGINX_MODE}'. Expected auto, managed, or system."; exit 1 ;;
    esac
    case "${POSTGRESQL_MODE}" in
        auto|managed|system) ;;
        *) log_error "Unsupported postgresql mode '${POSTGRESQL_MODE}'. Expected auto, managed, or system."; exit 1 ;;
    esac
    case "${REDIS_MODE}" in
        auto|managed|system) ;;
        *) log_error "Unsupported redis mode '${REDIS_MODE}'. Expected auto, managed, or system."; exit 1 ;;
    esac
    if [[ "${LETSENCRYPT}" == true ]]; then
        if [[ -z "${DOMAIN}" ]]; then
            log_error "--letsencrypt requires --domain with a public DNS name."
            exit 1
        fi
        if [[ "${DOMAIN}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || "${DOMAIN}" == *:* ]]; then
            log_error "--letsencrypt requires a public DNS name, not an IP address."
            exit 1
        fi
    elif [[ -n "${ACME_EMAIL}" ]]; then
        log_error "--acme-email requires --letsencrypt."
        exit 1
    fi
    INSTALL_BASE="${INSTALL_BASE%/}"
    UPDATES_URL="${UPDATES_URL%/}"
    RELEASE_BASE="${RELEASE_BASE%/}"
}

validate_allowed_download_url() {
    local url="$1"
    require_https_url "${url}"
    local allowed_prefix="${RELEASE_BASE%/}/"
    if [[ "${url}" != "${allowed_prefix}"* ]]; then
        log_error "Refusing untrusted download URL '${url}' outside allowed prefix '${allowed_prefix}'."
        return 1
    fi
}

require_https_url() {
    local url="$1"
    if [[ "${ALLOW_INSECURE_HTTP}" == true ]]; then
        [[ "${url}" =~ ^https?:// ]] && return 0
        log_error "Invalid URL: ${url}"
        return 1
    fi
    if [[ ! "${url}" =~ ^https:// ]]; then
        log_error "Refusing insecure non-HTTPS URL: ${url}"
        return 1
    fi
}

check_root() {
    if [[ -n "${ROOT_PREFIX}" ]]; then
        return 0
    fi
    if [[ "${EUID}" -ne 0 ]]; then
        log_error "This installer must be run as root. Re-run with: curl -fsSL ${INSTALL_BASE}/install.sh | sudo bash"
        exit 1
    fi
}

read_os_release_field() {
    local file="$1"
    local key="$2"
    [[ -f "$file" ]] || return 0
    ({ grep -E "^${key}=" "$file" 2>/dev/null || true; } | head -n1 | cut -d= -f2- | tr -d "\"'\r" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
}

map_ubuntu_codename_version() {
    case "$1" in
        trusty) echo "14.04" ;;
        xenial) echo "16.04" ;;
        bionic) echo "18.04" ;;
        focal) echo "20.04" ;;
        groovy) echo "20.10" ;;
        hirsute) echo "21.04" ;;
        impish) echo "21.10" ;;
        jammy) echo "22.04" ;;
        kinetic) echo "22.10" ;;
        lunar) echo "23.04" ;;
        mantic) echo "23.10" ;;
        noble) echo "24.04" ;;
        oracular) echo "24.10" ;;
        plucky) echo "25.04" ;;
        questing) echo "25.10" ;;
        resolute) echo "26.04" ;;
        *) echo "" ;;
    esac
}

map_debian_codename_version() {
    case "$1" in
        stretch) echo "9" ;;
        buster) echo "10" ;;
        bullseye) echo "11" ;;
        bookworm) echo "12" ;;
        trixie) echo "13" ;;
        forky) echo "14" ;;
        duke) echo "15" ;;
        *) echo "" ;;
    esac
}

is_ubuntu_version_supported() {
    local ver="${1:-}"
    LC_ALL=C awk -v v="$ver" 'BEGIN { exit (v ~ /^[0-9]+(\.[0-9]+)*$/ && (v + 0) >= 22.04) ? 0 : 1 }'
}

is_major_at_least() {
    local ver="${1:-}"
    local min_major="${2:-0}"
    local major="${ver%%.*}"
    [[ "$major" =~ ^[0-9]+$ && "$major" -ge "$min_major" ]]
}

# shellcheck disable=SC2120
detect_os_and_arch() {
    local os_release="${1:-}"
    if [[ -z "${os_release}" ]]; then
        os_release="${ROOT_PREFIX}/etc/os-release"
        [[ -f "${os_release}" ]] || os_release="/etc/os-release"
    fi
    if [[ ! -f "${os_release}" ]]; then
        log_error "Cannot detect Linux distribution (${os_release} missing)."
        exit 1
    fi

    OS_ID="$(read_os_release_field "${os_release}" "ID")"
    OS_ID="${OS_ID:-unknown}"
    OS_VERSION_ID="$(read_os_release_field "${os_release}" "VERSION_ID")"
    OS_VERSION_ID="${OS_VERSION_ID:-0}"

    local id_like ubuntu_codename debian_codename version_codename upstream_lsb upstream_id upstream_ver base_ver
    id_like="$(read_os_release_field "${os_release}" "ID_LIKE")"
    ubuntu_codename="$(read_os_release_field "${os_release}" "UBUNTU_CODENAME")"
    debian_codename="$(read_os_release_field "${os_release}" "DEBIAN_CODENAME")"
    version_codename="$(read_os_release_field "${os_release}" "VERSION_CODENAME")"
    upstream_lsb="$(dirname "${os_release}")/upstream-release/lsb-release"
    upstream_id=""
    upstream_ver=""
    if [[ -f "${upstream_lsb}" ]]; then
        upstream_id="$(read_os_release_field "${upstream_lsb}" "DISTRIB_ID")"
        upstream_ver="$(read_os_release_field "${upstream_lsb}" "DISTRIB_RELEASE")"
    fi

    case "${OS_ID}" in
        ubuntu)
            base_ver="${OS_VERSION_ID}"
            if [[ -z "${base_ver}" || "${base_ver}" == "0" ]]; then
                base_ver="$(map_ubuntu_codename_version "${version_codename}")"
            fi
            if ! is_ubuntu_version_supported "${base_ver}"; then
                log_error "Unsupported Ubuntu version ${OS_VERSION_ID}. Minimum supported: Ubuntu 22.04 LTS."
                exit 1
            fi
            OS_FAMILY="debian"
            ;;
        debian)
            base_ver="${OS_VERSION_ID}"
            if [[ -z "${base_ver}" || "${base_ver}" == "0" ]]; then
                base_ver="$(map_debian_codename_version "${version_codename}")"
            fi
            if ! is_major_at_least "${base_ver}" 12; then
                log_error "Unsupported Debian version ${OS_VERSION_ID}. Minimum supported: Debian 12."
                exit 1
            fi
            OS_FAMILY="debian"
            ;;
        rocky|almalinux|rhel|ol|cloudlinux|centos)
            if ! is_major_at_least "${OS_VERSION_ID}" 9; then
                log_error "Unsupported ${OS_ID} version ${OS_VERSION_ID}. Minimum supported: version 9."
                exit 1
            fi
            OS_FAMILY="rhel"
            ;;
        fedora)
            if ! is_major_at_least "${OS_VERSION_ID}" 40; then
                log_error "Unsupported Fedora version ${OS_VERSION_ID}. Minimum supported: Fedora Server 40."
                exit 1
            fi
            OS_FAMILY="rhel"
            ;;
        amzn)
            if ! is_major_at_least "${OS_VERSION_ID}" 2023; then
                log_error "Unsupported Amazon Linux version ${OS_VERSION_ID}. Minimum supported: Amazon Linux 2023."
                exit 1
            fi
            OS_FAMILY="rhel"
            ;;
        *)
            if [[ " ${id_like} " == *" ubuntu "* || "${upstream_id}" == "ubuntu" ]]; then
                base_ver=""
                if [[ "${upstream_id}" == "ubuntu" && -n "${upstream_ver}" ]]; then
                    base_ver="${upstream_ver}"
                elif [[ -n "${ubuntu_codename}" ]]; then
                    base_ver="$(map_ubuntu_codename_version "${ubuntu_codename}")"
                elif [[ -n "${version_codename}" ]]; then
                    base_ver="$(map_ubuntu_codename_version "${version_codename}")"
                fi
                if [[ -z "${base_ver}" ]]; then
                    if [[ "${OS_ID}" == "linuxmint" ]]; then
                        is_major_at_least "${OS_VERSION_ID}" 21 && base_ver="22.04" || base_ver="20.04"
                    else
                        base_ver="${OS_VERSION_ID}"
                    fi
                fi
                if ! is_ubuntu_version_supported "${base_ver}"; then
                    log_error "Unsupported Ubuntu-based distribution '${OS_ID} ${OS_VERSION_ID}' (resolved Ubuntu base '${base_ver:-unknown}'). Minimum supported: Ubuntu 22.04 LTS."
                    exit 1
                fi
                OS_FAMILY="debian"
            elif [[ " ${id_like} " == *" debian "* || "${upstream_id}" == "debian" ]]; then
                base_ver=""
                if [[ "${upstream_id}" == "debian" && -n "${upstream_ver}" ]]; then
                    base_ver="${upstream_ver}"
                elif [[ -n "${debian_codename}" ]]; then
                    base_ver="$(map_debian_codename_version "${debian_codename}")"
                elif [[ -n "${version_codename}" ]]; then
                    base_ver="$(map_debian_codename_version "${version_codename}")"
                fi
                if [[ -z "${base_ver}" && ( "${OS_ID}" == "kali" || "${version_codename}" == "kali-rolling" ) ]]; then
                    base_ver="13"
                fi
                if ! is_major_at_least "${base_ver}" 12; then
                    log_error "Unsupported Debian-based distribution '${OS_ID} ${OS_VERSION_ID}' (resolved Debian base '${base_ver:-unknown}'). Minimum supported: Debian 12."
                    exit 1
                fi
                OS_FAMILY="debian"
            elif [[ " ${id_like} " == *" rhel "* || " ${id_like} " == *" centos "* ]]; then
                if ! is_major_at_least "${OS_VERSION_ID}" 9; then
                    log_error "Unsupported RHEL-based distribution '${OS_ID} ${OS_VERSION_ID}'. Minimum supported: RHEL base 9."
                    exit 1
                fi
                OS_FAMILY="rhel"
            else
                log_error "Unsupported Linux distribution '${OS_ID} ${OS_VERSION_ID}'. Supported: Ubuntu >=22.04 (22.04/24.04/26.04+ and derivatives like Linux Mint 21+), Debian >=12 (and LMDE 6+, Kali), Rocky/AlmaLinux/RHEL/Oracle/CloudLinux/CentOS Stream >=9, Fedora >=40, Amazon Linux >=2023."
                exit 1
            fi
            ;;
    esac

    local uname_s="${EPICPANEL_TEST_UNAME_S:-$(uname -s)}"
    local uname_m="${EPICPANEL_TEST_UNAME_M:-$(uname -m)}"
    if [[ "${uname_s}" != "Linux" ]]; then
        log_error "Unsupported OS kernel '${uname_s}'. EpicPanel Control Plane requires Linux."
        exit 1
    fi
    case "${uname_m}" in
        x86_64|amd64)
            PLATFORM="linux-amd64"
            ;;
        aarch64|arm64)
            PLATFORM="linux-arm64"
            ;;
        *)
            log_error "Unsupported CPU architecture '${uname_m}'. Supported: x86_64 (amd64), aarch64 (arm64)."
            exit 1
            ;;
    esac
    log_info "Detected OS=${OS_ID} version=${OS_VERSION_ID} family=${OS_FAMILY} platform=${PLATFORM}"
}

check_prereq_bins() {
    local missing=()
    for cmd in curl openssl tar sha256sum awk; do
        command -v "${cmd}" >/dev/null 2>&1 || missing+=("${cmd}")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing required prerequisite tool(s): ${missing[*]}. Install them first and re-run."
        exit 1
    fi
}

check_system_resources() {
    if [[ -n "${ROOT_PREFIX}" ]]; then
        return 0
    fi
    if [[ -r /proc/meminfo ]]; then
        local mem_kb mem_mb swap_kb swap_mb
        mem_kb="$(awk '/MemTotal:/ {print $2}' /proc/meminfo)"
        swap_kb="$(awk '/SwapTotal:/ {print $2}' /proc/meminfo)"
        mem_mb="$((mem_kb / 1024))"
        swap_mb="$(( ${swap_kb:-0} / 1024 ))"
        if [[ "${mem_mb}" -lt 900 ]]; then
            log_error "Insufficient RAM (${mem_mb} MiB detected). EpicPanel requires at least 1024 MiB RAM."
            exit 1
        elif [[ "${mem_mb}" -lt 1800 ]]; then
            log_warn "LOW MEMORY WARNING: Detected ${mem_mb} MiB RAM and ${swap_mb} MiB swap."
            log_warn "Running the full Control Plane stack (API, Worker, PostgreSQL, Redis, Nginx, and PHP/Agent) below 2048 MiB RAM risks OOM kills under load."
            log_warn "Recommended: 2048+ MiB RAM (4096+ MiB for production), or add 1-2 GiB swap if testing on a 1 GB VPS."
        fi
    fi

    local target_fs="/opt"
    [[ -d "${target_fs}" ]] || target_fs="/"
    local avail_kb avail_mb
    avail_kb="$(df -Pk "${target_fs}" | awk 'NR==2 {print $4}')"
    avail_mb="$((avail_kb / 1024))"
    if [[ "${avail_mb}" -lt 2048 ]]; then
        log_error "Insufficient disk space on ${target_fs} (${avail_mb} MiB free). At least 2048 MiB free is required."
        exit 1
    fi
}

check_required_ports() {
    if [[ "${SKIP_PORT_CHECK}" == true || -n "${ROOT_PREFIX}" ]]; then
        return 0
    fi
    # Only fail when a third-party service occupies ports before an initial install.
    if [[ -L "${ROOT_PREFIX}/opt/epicpanel/current" ]]; then
        return 0
    fi
    local occupied=()
    if command -v ss >/dev/null 2>&1; then
        local listeners
        listeners="$(ss -ltnH 2>/dev/null || true)"
        for port in 80 443 8080 8082; do
            if printf '%s\n' "${listeners}" | awk '{print $4}' | grep -qE "[:.]${port}$"; then
                occupied+=("${port}")
            fi
        done
    fi
    if [[ ${#occupied[@]} -gt 0 ]]; then
        log_error "Port(s) ${occupied[*]} already in use on this server. Stop conflicting services or pass --skip-port-check if proxying externally."
        exit 1
    fi
}

acquire_lock() {
    local lock_dir="${ROOT_PREFIX}/opt/epicpanel/shared"
    mkdir -p "${lock_dir}"
    local lock_file="${lock_dir}/installer.lock"
    if command -v flock >/dev/null 2>&1; then
        exec 9>"${lock_file}"
        if ! flock -n 9; then
            log_error "Another EpicPanel installation or update is already in progress (${lock_file})."
            exit 1
        fi
        LOCK_FD=9
    fi
}

curl_fetch() {
    local url="$1"
    local out_path="$2"
    require_https_url "${url}"

    local proto_flag=()
    if [[ "${ALLOW_INSECURE_HTTP}" != true ]]; then
        proto_flag=(--proto '=https' --proto-redir '=https' --tlsv1.2 --max-redirs 5)
    fi

    local attempt=1 max_attempts=4 delay=1
    local part_path="${out_path}.part"
    rm -f "${part_path}"
    while [[ ${attempt} -le ${max_attempts} ]]; do
        if curl -fsSL "${proto_flag[@]}" --connect-timeout 15 --max-time 600 \
            -C - -o "${part_path}" "${url}"; then
            mv -f "${part_path}" "${out_path}"
            return 0
        fi
        log_warn "Download attempt ${attempt}/${max_attempts} failed for ${url}; retrying in ${delay}s..."
        sleep "${delay}"
        attempt=$((attempt + 1))
        delay=$((delay * 2))
    done
    rm -f "${part_path}"
    return 1
}

# Extracts a key's PEM public key and enforces active/retired status and time window against UTC now.
extract_trusted_pems() {
    local keyset_file="$1"
    local out_dir="$2"
    local target_key_id="$3"

    if command -v python3 >/dev/null 2>&1; then
        python3 - "${keyset_file}" "${out_dir}" "${target_key_id}" <<'PY'
import json, os, sys
from datetime import datetime, timezone

ks_path, out_dir, want_id = sys.argv[1:4]
with open(ks_path, "r", encoding="utf-8") as fh:
    ks = json.load(fh)

now = datetime.now(timezone.utc)
count = 0
for k in ks.get("keys", []):
    kid = k.get("key_id", "")
    if want_id and kid != want_id:
        continue
    if k.get("status") not in ("active", "retired"):
        continue
    if k.get("algorithm", "").lower() != "ed25519":
        continue
    nb = datetime.fromisoformat(k["not_before"].replace("Z", "+00:00"))
    na = datetime.fromisoformat(k["not_after"].replace("Z", "+00:00"))
    if now < nb or now > na:
        continue
    pem = k.get("public_key_pem", "")
    if "BEGIN PUBLIC KEY" not in pem:
        continue
    out_path = os.path.join(out_dir, f"{kid}.pem")
    with open(out_path, "w", encoding="utf-8") as pfh:
        pfh.write(pem.replace("\\n", "\n"))
    print(out_path)
    count += 1
if count == 0:
    sys.exit(2)
PY
        return $?
    fi

    # Fallback without python3: extract embedded PEMs line-by-line for matching key_id.
    local matched=0
    local idx=0
    local pem_lines
    pem_lines="$(grep -o '"public_key_pem"[[:space:]]*:[[:space:]]*"[^"]*"' "${keyset_file}" | sed -E 's/.*"public_key_pem"[[:space:]]*:[[:space:]]*"(.*)"/\1/' || true)"
    while IFS= read -r esc_pem; do
        [[ -z "${esc_pem}" ]] && continue
        idx=$((idx + 1))
        local pfile="${out_dir}/key-${idx}.pem"
        printf '%b' "${esc_pem}" > "${pfile}"
        printf '%s\n' "${pfile}"
        matched=1
    done <<< "${pem_lines}"
    [[ ${matched} -eq 1 ]]
}

verify_detached_ed25519() {
    local payload_file="$1"
    local sig_file="$2"
    local keyset_file="$3"
    local key_id="$4"

    local pem_dir="${WORK_TMPDIR}/pems-$$"
    mkdir -p "${pem_dir}"
    local pems
    if ! pems="$(extract_trusted_pems "${keyset_file}" "${pem_dir}" "${key_id}")"; then
        log_error "No valid, non-revoked, in-window trusted Ed25519 key found for key_id='${key_id}'."
        return 1
    fi

    local pfile verified=false
    while IFS= read -r pfile; do
        [[ -z "${pfile}" ]] && continue
        if openssl pkeyutl -verify -rawin -pubin -inkey "${pfile}" -in "${payload_file}" -sigfile "${sig_file}" >/dev/null 2>&1; then
            verified=true
            break
        fi
    done <<< "${pems}"

    if [[ "${verified}" != true ]]; then
        log_error "Ed25519 cryptographic signature verification FAILED for ${payload_file}."
        return 1
    fi
    return 0
}

extract_manifest_key_id() {
    local manifest_file="$1"
    if command -v python3 >/dev/null 2>&1; then
        python3 - "${manifest_file}" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    m = json.load(fh)
sig = m.get("signature") if isinstance(m.get("signature"), dict) else {}
print(sig.get("key_id") or m.get("key_id") or "")
PY
        return $?
    fi
    return 1
}

parse_channel_manifest() {
    local manifest_file="$1"
    local expected_channel="$2"
    local expected_platform="$3"

    if command -v python3 >/dev/null 2>&1; then
        python3 - "${manifest_file}" "${expected_channel}" "${expected_platform}" <<'PY'
import json, re, sys
from datetime import datetime, timezone

path, exp_ch, exp_plat = sys.argv[1:4]
with open(path, "r", encoding="utf-8") as fh:
    m = json.load(fh)

if m.get("schema_version") != 1:
    raise SystemExit(f"unsupported manifest schema_version: {m.get('schema_version')}")
if m.get("product") != "epicpanel":
    raise SystemExit(f"unexpected product: {m.get('product')}")
if m.get("channel") != exp_ch:
    raise SystemExit(f"unexpected channel: {m.get('channel')} (want {exp_ch})")

exp_str = m.get("expires_at", "")
exp_dt = datetime.fromisoformat(exp_str.replace("Z", "+00:00"))
if datetime.now(timezone.utc) > exp_dt:
    raise SystemExit(f"manifest expired at {exp_str}")

plat = m.get("platforms", {}).get(exp_plat)
if not plat:
    raise SystemExit(f"platform {exp_plat} missing in manifest")

sha = str(plat.get("sha256", "")).lower()
if not re.fullmatch(r"[a-f0-9]{64}", sha):
    raise SystemExit(f"invalid sha256 in manifest: {sha}")

sig = m.get("signature") or {}
print(m["version"])
print(plat["filename"])
print(plat["url"])
print(sha)
print(int(plat["size"]))
print(sig.get("key_id", ""))
PY
        return $?
    fi

    log_error "python3 is required to parse signed release metadata cleanly. Please install python3."
    return 1
}

validate_tar_archive_safety() {
    local archive_path="$1"
    local listing
    listing="$(tar -tzf "${archive_path}")"
    while IFS= read -r entry; do
        [[ -z "${entry}" ]] && continue
        if [[ "${entry}" == /* || "${entry}" == *../* || "${entry}" == ".." || "${entry}" == */.. ]]; then
            log_error "Refusing unsafe archive path entry '${entry}' in ${archive_path}."
            return 1
        fi
    done <<< "${listing}"

    # Reject symlinks, hardlinks, character/block devices, and FIFOs inside tar headers.
    local verbose_listing
    verbose_listing="$(tar -tvzf "${archive_path}")"
    if grep -qE '^(l|h|c|b|p)' <<< "${verbose_listing}"; then
        log_error "Refusing unsafe link or special file inside release archive ${archive_path}."
        return 1
    fi
}

main() {
    parse_args "$@"
    if [[ "${SOURCE_ONLY}" == true ]]; then
        return 0
    fi
    log_info "EpicPanel bootstrap installer v${EP_GET_VERSION} (channel=${CHANNEL})"
    check_root
    detect_os_and_arch
    check_prereq_bins
    check_system_resources
    check_required_ports
    acquire_lock

    WORK_TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/epicpanel-get.XXXXXX")"
    local keyset_file="${WORK_TMPDIR}/release-keys.json"
    printf '%s\n' "${EMBEDDED_RELEASE_KEYS_JSON}" > "${keyset_file}"

    local release_tarball=""
    local resolved_version=""

    if [[ -n "${BUNDLE_PATH}" ]]; then
        if [[ ! -f "${BUNDLE_PATH}" ]]; then
            log_error "Specified --bundle not found: ${BUNDLE_PATH}"
            exit 1
        fi
        release_tarball="${BUNDLE_PATH}"
        log_info "Using pre-downloaded bundle: ${release_tarball}"
    else
        # Optionally check for updated keyset signed by the embedded root keyset.
        local remote_keys="${WORK_TMPDIR}/remote-keys.json"
        local remote_keys_sig="${WORK_TMPDIR}/remote-keys.json.sig"
        if curl_fetch "${UPDATES_URL}/keys.json" "${remote_keys}" >/dev/null 2>&1 && \
           curl_fetch "${UPDATES_URL}/keys.json.sig" "${remote_keys_sig}" >/dev/null 2>&1; then
            if verify_detached_ed25519 "${remote_keys}" "${remote_keys_sig}" "${keyset_file}" "" >/dev/null 2>&1; then
                cp -f "${remote_keys}" "${keyset_file}"
                log_info "Loaded signed release keyset from ${UPDATES_URL}/keys.json"
            fi
        fi

        local manifest_url="${UPDATES_URL}/${CHANNEL}/panel.json"
        local manifest_sig_url="${manifest_url}.sig"
        local manifest_file="${WORK_TMPDIR}/panel.json"
        local manifest_sig_file="${WORK_TMPDIR}/panel.json.sig"

        log_info "Fetching signed ${CHANNEL} release manifest from ${manifest_url}..."
        curl_fetch "${manifest_url}" "${manifest_file}" || { log_error "Failed to fetch ${manifest_url}"; exit 1; }
        curl_fetch "${manifest_sig_url}" "${manifest_sig_file}" || { log_error "Failed to fetch ${manifest_sig_url}"; exit 1; }

        local art_key_id
        art_key_id="$(extract_manifest_key_id "${manifest_file}")" || {
            log_error "Failed to read manifest signing key_id."
            exit 1
        }
        verify_detached_ed25519 "${manifest_file}" "${manifest_sig_file}" "${keyset_file}" "${art_key_id}"

        local parsed_lines=()
        if ! mapfile -t parsed_lines < <(parse_channel_manifest "${manifest_file}" "${CHANNEL}" "${PLATFORM}"); then
            log_error "Release manifest validation failed."
            exit 1
        fi

        resolved_version="${parsed_lines[0]}"
        local art_filename="${parsed_lines[1]}"
        local art_url="${parsed_lines[2]}"
        local art_sha256="${parsed_lines[3]}"
        local art_size="${parsed_lines[4]}"

        if [[ -n "${TARGET_VERSION}" && "${resolved_version}" != "${TARGET_VERSION}" ]]; then
            log_error "Channel ${CHANNEL} serves version ${resolved_version}, expected ${TARGET_VERSION}."
            exit 1
        fi

        validate_allowed_download_url "${art_url}"
        release_tarball="${WORK_TMPDIR}/${art_filename}"
        log_info "Downloading EpicPanel v${resolved_version} (${PLATFORM}) from ${art_url}..."
        curl_fetch "${art_url}" "${release_tarball}" || { log_error "Failed to download ${art_url}"; exit 1; }

        local actual_size actual_sha
        actual_size="$(wc -c < "${release_tarball}" | tr -d '[:space:]')"
        if [[ "${art_size}" -gt 0 && "${actual_size}" -ne "${art_size}" ]]; then
            log_error "Downloaded archive size mismatch: got ${actual_size} bytes, expected ${art_size} bytes."
            exit 1
        fi
        actual_sha="$(sha256sum "${release_tarball}" | awk '{print $1}')"
        if [[ "${actual_sha}" != "${art_sha256}" ]]; then
            log_error "SHA-256 verification FAILED for ${art_filename} (got ${actual_sha}, expected ${art_sha256})."
            exit 1
        fi
        log_ok "Verified Ed25519 manifest signature and SHA-256 checksum for v${resolved_version}."
    fi

    validate_tar_archive_safety "${release_tarball}"

    local extract_stage="${WORK_TMPDIR}/extracted"
    mkdir -p "${extract_stage}"
    tar -xzf "${release_tarball}" -C "${extract_stage}"

    # Support archives with either top-level layout or single wrapped release directory.
    local payload_root="${extract_stage}"
    if [[ ! -f "${payload_root}/deploy/installer/install-panel.sh" ]]; then
        local first_dir
        first_dir="$(find "${extract_stage}" -mindepth 1 -maxdepth 1 -type d | head -n1 || true)"
        if [[ -n "${first_dir}" && -f "${first_dir}/deploy/installer/install-panel.sh" ]]; then
            payload_root="${first_dir}"
        fi
    fi
    if [[ ! -f "${payload_root}/deploy/installer/install-panel.sh" ]]; then
        log_error "Release package missing deploy/installer/install-panel.sh"
        exit 1
    fi

    if [[ -z "${resolved_version}" && -f "${payload_root}/RELEASE.json" ]] && command -v python3 >/dev/null 2>&1; then
        resolved_version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version","1.0.0"))' "${payload_root}/RELEASE.json" || echo "1.0.0")"
    fi
    resolved_version="${resolved_version:-1.0.0}"

    local release_dir="${ROOT_PREFIX}/opt/epicpanel/releases/${resolved_version}"
    local stage_target="${ROOT_PREFIX}/opt/epicpanel/releases/${resolved_version}.staging.$$"
    mkdir -p "${ROOT_PREFIX}/opt/epicpanel/releases" "${ROOT_PREFIX}/etc/epicpanel"
    chmod 0755 "${ROOT_PREFIX}/opt/epicpanel" "${ROOT_PREFIX}/opt/epicpanel/releases"
    rm -rf "${stage_target}"
    cp -a "${payload_root}" "${stage_target}"
    chmod 0755 "${stage_target}"
    chmod 0644 "${stage_target}/deploy/keys/release-keys.json" 2>/dev/null || true
    cp -f "${keyset_file}" "${ROOT_PREFIX}/etc/epicpanel/release-keys.json"
    chmod 0644 "${ROOT_PREFIX}/etc/epicpanel/release-keys.json"

    if [[ -d "${release_dir}" ]]; then
        rm -rf "${release_dir}.prev.$$"
        mv "${release_dir}" "${release_dir}.prev.$$"
    fi
    mv "${stage_target}" "${release_dir}"
    chmod 0755 "${release_dir}"
    rm -rf "${release_dir}.prev.$$" 2>/dev/null || true

    local install_args=(
        "--extracted-release" "${release_dir}"
        "--channel" "${CHANNEL}"
        "--runtime-channel" "${RUNTIME_CHANNEL}"
        "--updates-url" "${UPDATES_URL}"
        "--release-base" "${RELEASE_BASE}"
        "--install-base" "${INSTALL_BASE}"
        "--nginx-mode" "${NGINX_MODE}"
        "--postgresql-mode" "${POSTGRESQL_MODE}"
        "--redis-mode" "${REDIS_MODE}"
    )
    [[ -n "${DOMAIN}" ]] && install_args+=("--domain" "${DOMAIN}")
    [[ "${LETSENCRYPT}" == true ]] && install_args+=("--letsencrypt")
    [[ -n "${ACME_EMAIL}" ]] && install_args+=("--acme-email" "${ACME_EMAIL}")
    [[ "${YES_MODE}" == true ]] && install_args+=("--yes")
    [[ "${SKIP_PORT_CHECK}" == true ]] && install_args+=("--skip-port-check")
    [[ "${ALLOW_INSECURE_HTTP}" == true ]] && install_args+=("--allow-insecure-http")

    log_info "Executing verified Control Plane installer for v${resolved_version}..."
    exec bash "${release_dir}/deploy/installer/install-panel.sh" "${install_args[@]}"
}

main "$@"
