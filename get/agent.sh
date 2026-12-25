#!/usr/bin/env bash
# ==============================================================================
# EpicPanel Node Agent Installer
# Official URL: https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/agent.sh
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/agent.sh | sudo bash -s -- \
#     --url https://panel.example.com --token <registration-token> --yes
#
# Installs into /opt/epicpanel/agent/releases/<version>/epicpanel-agent with
# /opt/epicpanel/agent/current symlink and /usr/local/bin/epicpanel-agent link
# so independent self-updates work under systemd ProtectSystem=strict.
# ==============================================================================
set -euo pipefail

readonly EP_AGENT_INSTALLER_VERSION="1.0.0"
readonly DEFAULT_INSTALL_BASE="https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get"
readonly DEFAULT_UPDATES_URL="https://raw.githubusercontent.com/girivardhangv/epicpanel/main/updates"
readonly DEFAULT_RELEASE_BASE="https://github.com/girivardhangv/epicpanel/releases/download"
readonly DEFAULT_CHANNEL="stable"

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
CORE_URL="${EPICPANEL_CORE_URL:-}"
TOKEN="${EPICPANEL_AGENT_TOKEN:-}"
CHANNEL="${EPICPANEL_CHANNEL:-${DEFAULT_CHANNEL}}"
RUNTIME_CHANNEL="${EPICPANEL_RUNTIME_CHANNEL:-}"
if [[ -z "${RUNTIME_CHANNEL}" && -f "${ROOT_PREFIX}/etc/epicpanel/agent.env" ]]; then
    RUNTIME_CHANNEL="$(awk -F= '$1 == "EPICPANEL_RUNTIME_CHANNEL" { print $2; exit }' "${ROOT_PREFIX}/etc/epicpanel/agent.env")"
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
SELF_HOSTED_DOWNLOADS_URL="${EPICPANEL_DOWNLOADS_URL:-}"
RUNTIME_MIRROR_URL="${EPICPANEL_RUNTIME_MIRROR_URL:-}"
RUNTIME_MIRROR_EXPLICIT=false
if [[ "${RUNTIME_MIRROR_URL}" == *"updates.epicutils.app"* || "${RUNTIME_MIRROR_URL}" == *"downloads.epicutils.app"* ]]; then
    RUNTIME_MIRROR_URL=""
fi
LISTEN_ADDR="0.0.0.0:8081"
LOCAL_BINARY=""
TARGET_VERSION=""
YES_MODE=false
SKIP_PORT_CHECK=false
ALLOW_INSECURE_HTTP=false
SOURCE_ONLY=false
OS_ID=""
OS_VERSION_ID=""
OS_FAMILY=""
WORK_TMPDIR=""

log_info()  { printf "\033[1;34m[epicpanel-agent-install]\033[0m %s\n" "$*" >&2; }
log_ok()    { printf "\033[1;32m[epicpanel-agent-install]\033[0m %s\n" "$*" >&2; }
log_warn()  { printf "\033[1;33m[epicpanel-agent-install]\033[0m %s\n" "$*" >&2; }
log_error() { printf "\033[1;31m[epicpanel-agent-install] ERROR:\033[0m %s\n" "$*" >&2; }

cleanup() {
    if [[ -n "${WORK_TMPDIR}" && -d "${WORK_TMPDIR}" ]]; then
        rm -rf "${WORK_TMPDIR}"
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
EpicPanel Node Agent Installer (${INSTALL_BASE}/agent.sh)

Usage:
  curl -fsSL ${INSTALL_BASE}/agent.sh | sudo bash -s -- --url https://panel.example.com --token <token> --yes

Options:
  --url <panel-url>             Control Plane API URL (HTTPS required in production)
  --token <token>               One-time server registration token
  --channel <stable|beta|dev>   Release channel (default: stable)
  --runtime-channel <stable|beta|dev> Runtime release channel (default: stable; independent from --channel)
  --updates-url <url>           Override agent updates manifest base URL
  --release-base <url>          Override allowed binary release base URL
  --downloads-url <url>         Use self-hosted /downloads mirror (with --self-hosted)
  --self-hosted                 Prefer self-hosted panel /downloads metadata instead of get.epicutils.app/updates
  --runtime-mirror-url <url>    PHP runtime catalog URL (default: <updates-url>/<runtime-channel>)
  --listen <addr>               Agent HTTP listen address (default: 0.0.0.0:8081)
  --local-binary <path>         Install pre-staged agent ELF binary (offline/test use)
  --version <semver>            Verify manifest matches exact expected version
  --skip-port-check             Skip port 8081 availability check
  --allow-insecure-http         Allow plain HTTP endpoints (testing only)
  -y, --yes                     Non-interactive installation
  -h, --help                    Show this help message
EOF
}

parse_args() {
    local self_hosted=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --url)
                [[ $# -lt 2 ]] && { log_error "--url requires a value"; exit 1; }
                CORE_URL="$2"; shift 2 ;;
            --token)
                [[ $# -lt 2 ]] && { log_error "--token requires a value"; exit 1; }
                TOKEN="$2"; shift 2 ;;
            --channel)
                [[ $# -lt 2 ]] && { log_error "--channel requires a value"; exit 1; }
                CHANNEL="$2"; shift 2 ;;
            --runtime-channel)
                [[ $# -lt 2 ]] && { log_error "--runtime-channel requires a value"; exit 1; }
                RUNTIME_CHANNEL="$2"; shift 2 ;;
            --updates-url)
                [[ $# -lt 2 ]] && { log_error "--updates-url requires a value"; exit 1; }
                UPDATES_URL="$2"; shift 2 ;;
            --release-base)
                [[ $# -lt 2 ]] && { log_error "--release-base requires a value"; exit 1; }
                RELEASE_BASE="$2"; shift 2 ;;
            --downloads-url)
                [[ $# -lt 2 ]] && { log_error "--downloads-url requires a value"; exit 1; }
                SELF_HOSTED_DOWNLOADS_URL="$2"; shift 2 ;;
            --self-hosted)
                self_hosted=true; shift ;;
            --runtime-mirror-url)
                [[ $# -lt 2 ]] && { log_error "--runtime-mirror-url requires a value"; exit 1; }
                RUNTIME_MIRROR_URL="$2"; RUNTIME_MIRROR_EXPLICIT=true; shift 2 ;;
            --listen)
                [[ $# -lt 2 ]] && { log_error "--listen requires a value"; exit 1; }
                LISTEN_ADDR="$2"; shift 2 ;;
            --local-binary)
                [[ $# -lt 2 ]] && { log_error "--local-binary requires a path"; exit 1; }
                LOCAL_BINARY="$2"; shift 2 ;;
            --version)
                [[ $# -lt 2 ]] && { log_error "--version requires a value"; exit 1; }
                TARGET_VERSION="${2#v}"; shift 2 ;;
            --skip-port-check)
                SKIP_PORT_CHECK=true; shift ;;
            --allow-insecure-http)
                ALLOW_INSECURE_HTTP=true; shift ;;
            -y|--yes)
                YES_MODE=true; shift ;;
            --source-only)
                SOURCE_ONLY=true; shift ;;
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
        *) log_error "Unsupported channel '${CHANNEL}'. Expected stable, beta, or dev."; exit 1 ;;
    esac
    case "${RUNTIME_CHANNEL}" in
        stable|beta|dev) ;;
        *) log_error "Unsupported runtime channel '${RUNTIME_CHANNEL}'. Expected stable, beta, or dev."; exit 1 ;;
    esac
    CORE_URL="${CORE_URL%/}"
    INSTALL_BASE="${INSTALL_BASE%/}"
    UPDATES_URL="${UPDATES_URL%/}"
    RELEASE_BASE="${RELEASE_BASE%/}"
    SELF_HOSTED_DOWNLOADS_URL="${SELF_HOSTED_DOWNLOADS_URL%/}"
    if [[ "${RUNTIME_MIRROR_EXPLICIT}" != true ]]; then
        case "${RUNTIME_MIRROR_URL}" in
            "${UPDATES_URL}/stable"|"${UPDATES_URL}/beta"|"${UPDATES_URL}/dev"|https://raw.githubusercontent.com/girivardhangv/epicpanel/main/updates/stable|https://raw.githubusercontent.com/girivardhangv/epicpanel/main/updates/beta|https://raw.githubusercontent.com/girivardhangv/epicpanel/main/updates/dev)
                RUNTIME_MIRROR_URL="${UPDATES_URL}/${RUNTIME_CHANNEL}"
                ;;
        esac
    fi
    if [[ "${self_hosted}" == true && -z "${SELF_HOSTED_DOWNLOADS_URL}" && -n "${CORE_URL}" ]]; then
        SELF_HOSTED_DOWNLOADS_URL="${CORE_URL}/downloads"
    fi
    if [[ -z "${RUNTIME_MIRROR_URL}" ]]; then
        RUNTIME_MIRROR_URL="${UPDATES_URL}/${RUNTIME_CHANNEL}"
    fi
}

validate_allowed_download_url() {
    local url="$1"
    local allowed_prefix="$2"
    require_https_url "${url}"
    allowed_prefix="${allowed_prefix%/}/"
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
        log_error "Please run as root (sudo bash)."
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
            is_ubuntu_version_supported "${base_ver}" || { log_error "Ubuntu >= 22.04 required (detected '${OS_VERSION_ID}')."; exit 1; }
            OS_FAMILY="debian"
            ;;
        debian)
            base_ver="${OS_VERSION_ID}"
            if [[ -z "${base_ver}" || "${base_ver}" == "0" ]]; then
                base_ver="$(map_debian_codename_version "${version_codename}")"
            fi
            is_major_at_least "${base_ver}" 12 || { log_error "Debian >= 12 required (detected '${OS_VERSION_ID}')."; exit 1; }
            OS_FAMILY="debian"
            ;;
        rocky|almalinux|rhel|ol|cloudlinux|centos)
            is_major_at_least "${OS_VERSION_ID}" 9 || { log_error "${OS_ID} >= 9 required (detected '${OS_VERSION_ID}')."; exit 1; }
            OS_FAMILY="rhel"
            ;;
        fedora)
            is_major_at_least "${OS_VERSION_ID}" 40 || { log_error "Fedora >= 40 required (detected '${OS_VERSION_ID}')."; exit 1; }
            OS_FAMILY="rhel"
            ;;
        amzn)
            is_major_at_least "${OS_VERSION_ID}" 2023 || { log_error "Amazon Linux >= 2023 required (detected '${OS_VERSION_ID}')."; exit 1; }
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
                is_ubuntu_version_supported "${base_ver}" || {
                    log_error "Unsupported Ubuntu-based distribution '${OS_ID} ${OS_VERSION_ID}' (Ubuntu base '${base_ver:-unknown}'; Ubuntu >= 22.04 required)."
                    exit 1
                }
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
                is_major_at_least "${base_ver}" 12 || {
                    log_error "Unsupported Debian-based distribution '${OS_ID} ${OS_VERSION_ID}' (Debian base '${base_ver:-unknown}'; Debian >= 12 required)."
                    exit 1
                }
                OS_FAMILY="debian"
            elif [[ " ${id_like} " == *" rhel "* || " ${id_like} " == *" centos "* ]]; then
                is_major_at_least "${OS_VERSION_ID}" 9 || {
                    log_error "Unsupported RHEL-based distribution '${OS_ID} ${OS_VERSION_ID}' (RHEL >= 9 required)."
                    exit 1
                }
                OS_FAMILY="rhel"
            else
                log_error "Unsupported Linux distribution '${OS_ID} ${OS_VERSION_ID}'. Supported: Ubuntu >=22.04 (22.04/24.04/26.04+ and derivatives like Linux Mint 21+), Debian >=12 (and LMDE 6+, Kali), Rocky/AlmaLinux/RHEL/Oracle/CloudLinux/CentOS Stream >=9, Fedora >=40, Amazon Linux >=2023."
                exit 1
            fi
            ;;
    esac

    local uname_s="${EPICPANEL_TEST_UNAME_S:-$(uname -s)}"
    local uname_m="${EPICPANEL_TEST_UNAME_M:-$(uname -m)}"
    [[ "${uname_s}" == "Linux" ]] || { log_error "Linux is required."; exit 1; }
    case "${uname_m}" in
        x86_64|amd64) PLATFORM="linux-amd64" ;;
        aarch64|arm64) PLATFORM="linux-arm64" ;;
        *) log_error "Unsupported architecture '${uname_m}'."; exit 1 ;;
    esac
    log_info "Detected OS=${OS_ID} version=${OS_VERSION_ID} family=${OS_FAMILY} platform=${PLATFORM}"
}

check_resources_and_port() {
    if [[ -n "${ROOT_PREFIX}" ]]; then
        return 0
    fi
    local opt_base="/opt"
    [[ -d "${opt_base}" ]] || opt_base="/"
    local avail_mb
    avail_mb="$(( $(df -Pk "${opt_base}" | awk 'NR==2 {print $4}') / 1024 ))"
    if [[ "${avail_mb}" -lt 512 ]]; then
        log_error "Insufficient disk space on ${opt_base} (${avail_mb} MiB free, need >= 512 MiB)."
        exit 1
    fi
    if [[ "${SKIP_PORT_CHECK}" != true && ! -L /opt/epicpanel/agent/current ]] && command -v ss >/dev/null 2>&1; then
        local listen_port="${LISTEN_ADDR##*:}"
        if ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${listen_port}$"; then
            log_error "Port ${listen_port} is already in use. Specify --listen or pass --skip-port-check."
            exit 1
        fi
    fi
}

curl_fetch() {
    local url="$1" out_path="$2"
    require_https_url "${url}"
    local proto_flag=()
    [[ "${ALLOW_INSECURE_HTTP}" == true ]] || proto_flag=(--proto '=https' --proto-redir '=https' --tlsv1.2 --max-redirs 5)
    local attempt=1 max_attempts=4 delay=1 part="${out_path}.part"
    rm -f "${part}"
    while [[ ${attempt} -le ${max_attempts} ]]; do
        if curl -fsSL "${proto_flag[@]}" --connect-timeout 15 --max-time 300 -C - -o "${part}" "${url}"; then
            mv -f "${part}" "${out_path}"
            return 0
        fi
        log_warn "Attempt ${attempt}/${max_attempts} failed for ${url}; retrying in ${delay}s..."
        sleep "${delay}"
        attempt=$((attempt + 1))
        delay=$((delay * 2))
    done
    rm -f "${part}"
    return 1
}

verify_detached_ed25519() {
    local payload="$1" sig="$2" keyset="$3" want_id="$4"
    local pem_dir="${WORK_TMPDIR}/pems"
    mkdir -p "${pem_dir}"
    local pems
    pems="$(python3 - "${keyset}" "${pem_dir}" "${want_id}" <<'PY'
import json, os, sys
from datetime import datetime, timezone
ks = json.load(open(sys.argv[1]))
now = datetime.now(timezone.utc)
want = sys.argv[3]
n = 0
for k in ks.get("keys", []):
    if want and k.get("key_id") != want: continue
    if k.get("status") not in ("active", "retired"): continue
    if k.get("algorithm", "").lower() != "ed25519": continue
    nb = datetime.fromisoformat(k["not_before"].replace("Z", "+00:00"))
    na = datetime.fromisoformat(k["not_after"].replace("Z", "+00:00"))
    if now < nb or now > na: continue
    p = os.path.join(sys.argv[2], f"{k['key_id']}.pem")
    open(p, "w").write(k["public_key_pem"].replace("\\n", "\n"))
    print(p)
    n += 1
if n == 0:
    sys.exit(2)
PY
)"
    local p verified=false
    while IFS= read -r p; do
        [[ -z "${p}" ]] && continue
        if openssl pkeyutl -verify -rawin -pubin -inkey "${p}" -in "${payload}" -sigfile "${sig}" >/dev/null 2>&1; then
            verified=true
            break
        fi
    done <<< "${pems}"
    if [[ "${verified}" != true ]]; then
        log_error "Ed25519 signature verification failed for ${payload}."
        return 1
    fi
}

install_verified_binary() {
    local src_bin="$1"
    local version="$2"
    local agent_root="${ROOT_PREFIX}/opt/epicpanel/agent"
    local rel_dir="${agent_root}/releases/${version}"
    local stage_dir="${agent_root}/releases/${version}.staging.$$"
    local bin_link_dir="${ROOT_PREFIX}/usr/local/bin"

    mkdir -p "${agent_root}/releases" "${agent_root}/shared" "${agent_root}/backups" "${bin_link_dir}"
    rm -rf "${stage_dir}"
    mkdir -p "${stage_dir}"
    install -m 0755 "${src_bin}" "${stage_dir}/epicpanel-agent"
    printf '%s\n' "${version}" > "${stage_dir}/VERSION"
    date -u +"%Y-%m-%dT%H:%M:%SZ" > "${stage_dir}/.verified"

    if [[ -d "${rel_dir}" ]]; then
        rm -rf "${rel_dir}.prev.$$"
        mv "${rel_dir}" "${rel_dir}.prev.$$"
    fi
    mv "${stage_dir}" "${rel_dir}"
    rm -rf "${rel_dir}.prev.$$" 2>/dev/null || true

    local tmp_link="${agent_root}/.sym-current.$$"
    ln -s "releases/${version}" "${tmp_link}"
    mv -Tf "${tmp_link}" "${agent_root}/current"

    ln -sf "/opt/epicpanel/agent/current/epicpanel-agent" "${bin_link_dir}/epicpanel-agent"
    ln -sf "/opt/epicpanel/agent/current/epicpanel-agent" "${bin_link_dir}/epicpanel-shell"
    if [[ -n "${ROOT_PREFIX}" ]]; then
        ln -sf "${agent_root}/current/epicpanel-agent" "${bin_link_dir}/epicpanel-agent"
        ln -sf "${agent_root}/current/epicpanel-agent" "${bin_link_dir}/epicpanel-shell"
    fi
    log_ok "Installed epicpanel-agent v${version} to ${rel_dir}"
}

write_agent_config_and_service() {
    local version="$1"
    local cfg_dir="${ROOT_PREFIX}/etc/epicpanel"
    local data_dir="${ROOT_PREFIX}/var/lib/epicpanel/agent"
    local log_dir="${ROOT_PREFIX}/var/log/epicpanel"
    local svc_dir="${ROOT_PREFIX}/etc/systemd/system"
    local opt_dir="${ROOT_PREFIX}/opt/epicpanel"

    # Paths named in the unit's ReadWritePaths= must exist before systemd sets up
    # the mount namespace, otherwise the service fails with status=226/NAMESPACE.
    mkdir -p "${cfg_dir}" "${data_dir}" "${log_dir}" "${svc_dir}" "${opt_dir}/runtimes"
    (umask 022 && mkdir -p "${ROOT_PREFIX}/var/www/acme-challenges" "${ROOT_PREFIX}/home")
    if [[ -n "${ROOT_PREFIX}" && -d "${ROOT_PREFIX}/var" ]]; then
        chmod 0755 "${ROOT_PREFIX}/var"
    fi
    chmod 0755 "${ROOT_PREFIX}/var/www" "${ROOT_PREFIX}/var/www/acme-challenges" "${ROOT_PREFIX}/home"
    chmod 0750 "${cfg_dir}" "${data_dir}" "${log_dir}"

    if [[ -z "${ROOT_PREFIX}" && "${OS_FAMILY}" == "rhel" ]]; then
        getent group nginx >/dev/null 2>&1 || groupadd --system nginx >/dev/null 2>&1 || true
        id -u nginx >/dev/null 2>&1 || useradd --system --gid nginx --no-create-home --shell /sbin/nologin nginx >/dev/null 2>&1 || true
    fi

    if [[ ! -f "${cfg_dir}/agent.key" ]]; then
        openssl genpkey -algorithm Ed25519 -out "${cfg_dir}/agent.key" 2>/dev/null
        chmod 0600 "${cfg_dir}/agent.key"
        openssl pkey -in "${cfg_dir}/agent.key" -pubout -out "${cfg_dir}/agent.pub" 2>/dev/null || true
    fi

    cat > "${cfg_dir}/agent.env" <<EOF
# EpicPanel Node Agent Configuration
EPICPANEL_AGENT_HOST=0.0.0.0
EPICPANEL_AGENT_PORT=${LISTEN_ADDR##*:}
EPICPANEL_AGENT_VERSION=${version}
EPICPANEL_AGENT_CHANNEL=${CHANNEL}
EPICPANEL_RUNTIME_CHANNEL=${RUNTIME_CHANNEL}
EPICPANEL_INSTALL_BASE=${INSTALL_BASE}
EPICPANEL_UPDATE_BASE=${UPDATES_URL}
EPICPANEL_UPDATES_URL=${UPDATES_URL}
EPICPANEL_RELEASE_BASE=${RELEASE_BASE}
EPICPANEL_CORE_URL=${CORE_URL}
EPICPANEL_REGISTRATION_TOKEN=${TOKEN}
EPICPANEL_CONFIG_DIR=/etc/epicpanel
EPICPANEL_AGENT_ROOT=/opt/epicpanel/agent
EPICPANEL_RELEASE_KEYS_FILE=/etc/epicpanel/release-keys.json
EPICPANEL_RUNTIME_ROOT=/opt/epicpanel/runtimes
EPICPANEL_RUNTIME_RUN_DIR=/run/epicpanel/php
EPICPANEL_RUNTIME_CACHE_DIR=/var/lib/epicpanel/runtime-cache
EPICPANEL_RUNTIME_MIRROR_URL=${RUNTIME_MIRROR_URL}
EPICPANEL_RUNTIME_PUBLIC_KEYS_FILE=/etc/epicpanel/release-keys.json
EPICPANEL_LOG_LEVEL=info
EOF
    chmod 0600 "${cfg_dir}/agent.env"

    cat > "${svc_dir}/epicpanel-agent.service" <<EOF
[Unit]
Description=EpicPanel Agent - Hosting Control Panel Node Agent
Documentation=https://docs.epicutils.app
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=/var/lib/epicpanel
EnvironmentFile=/etc/epicpanel/agent.env
ExecStart=/opt/epicpanel/agent/current/epicpanel-agent
Restart=always
RestartSec=5
UMask=0027
StandardOutput=journal
StandardError=journal
ProtectSystem=strict
ProtectHome=false
PrivateTmp=true
ProtectKernelModules=true
ProtectKernelLogs=true
ProtectClock=true
LockPersonality=true
RestrictRealtime=true
# MemoryDenyWriteExecute omitted: managed Node.js/V8 and runtime child processes require JIT W^X mappings.
ReadWritePaths=${ROOT_PREFIX}/etc ${ROOT_PREFIX}/etc/epicpanel -${ROOT_PREFIX}/etc/ssh/sshd_config.d -${ROOT_PREFIX}/etc/nginx -${ROOT_PREFIX}/etc/php -${ROOT_PREFIX}/etc/php-fpm.d -${ROOT_PREFIX}/etc/httpd -${ROOT_PREFIX}/etc/apache2 -${ROOT_PREFIX}/usr/local/lsws -${ROOT_PREFIX}/etc/bind -${ROOT_PREFIX}/var/cache/bind -${ROOT_PREFIX}/etc/named -${ROOT_PREFIX}/var/named -${ROOT_PREFIX}/etc/ufw -${ROOT_PREFIX}/etc/default/ufw -${ROOT_PREFIX}/etc/nftables.conf -${ROOT_PREFIX}/etc/firewalld -${ROOT_PREFIX}/etc/cron.d -${ROOT_PREFIX}/etc/letsencrypt -${ROOT_PREFIX}/etc/ssl/epicpanel ${ROOT_PREFIX}/etc/systemd/system -${ROOT_PREFIX}/run -${ROOT_PREFIX}/run/php -${ROOT_PREFIX}/run/epicpanel -${ROOT_PREFIX}/run/mysqld -${ROOT_PREFIX}/run/postgresql -${ROOT_PREFIX}/run/redis ${ROOT_PREFIX}/opt/epicpanel ${ROOT_PREFIX}/var/lib/epicpanel ${ROOT_PREFIX}/var/www -${ROOT_PREFIX}/var/log/epicpanel -${ROOT_PREFIX}/var/log/nginx -${ROOT_PREFIX}/var/log/lastlog -${ROOT_PREFIX}/var/log/faillog -${ROOT_PREFIX}/var/mail -${ROOT_PREFIX}/var/spool/mail -${ROOT_PREFIX}/var/backups ${ROOT_PREFIX}/home -${ROOT_PREFIX}/usr/bin -${ROOT_PREFIX}/usr/sbin -${ROOT_PREFIX}/usr/lib -${ROOT_PREFIX}/usr/share -${ROOT_PREFIX}/usr/local -${ROOT_PREFIX}/var/lib/apt -${ROOT_PREFIX}/var/cache/apt -${ROOT_PREFIX}/var/lib/dpkg -${ROOT_PREFIX}/var/log/apt -${ROOT_PREFIX}/var/lib/dnf -${ROOT_PREFIX}/var/cache/dnf -${ROOT_PREFIX}/var/lib/rpm -${ROOT_PREFIX}/var/lib/mysql -${ROOT_PREFIX}/var/lib/postgresql -${ROOT_PREFIX}/var/lib/redis -${ROOT_PREFIX}/var/lib/valkey
ReadOnlyPaths=-${ROOT_PREFIX}/etc/ssh -${ROOT_PREFIX}/etc/sudoers -${ROOT_PREFIX}/etc/sudoers.d -${ROOT_PREFIX}/etc/pam.d -${ROOT_PREFIX}/etc/security -${ROOT_PREFIX}/etc/polkit-1 -${ROOT_PREFIX}/etc/sysctl.d -${ROOT_PREFIX}/etc/apt -${ROOT_PREFIX}/etc/dnf -${ROOT_PREFIX}/etc/yum.repos.d

[Install]
WantedBy=multi-user.target
EOF

    mkdir -p "${ROOT_PREFIX}/etc/ssh/sshd_config.d" "${ROOT_PREFIX}/etc/sysctl.d" "${ROOT_PREFIX}/var/lib/epicpanel/jails" "${ROOT_PREFIX}/var/lib/epicpanel/jail-base"
    chmod 0755 "${ROOT_PREFIX}/etc/ssh/sshd_config.d"
    chmod 0711 "${ROOT_PREFIX}/var/lib/epicpanel/jails"
    chmod 0755 "${ROOT_PREFIX}/var/lib/epicpanel/jail-base"
    cat > "${ROOT_PREFIX}/etc/sysctl.d/99-epicpanel-jail.conf" <<'EOF'
# Managed by EpicPanel Jailed SSH — prevent symlink/hardlink race escapes
fs.protected_symlinks = 1
fs.protected_hardlinks = 1
EOF
    chmod 0644 "${ROOT_PREFIX}/etc/sysctl.d/99-epicpanel-jail.conf"
    if [[ -f "${ROOT_PREFIX}/etc/ssh/sshd_config" ]] && ! grep -qE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "${ROOT_PREFIX}/etc/ssh/sshd_config"; then
        printf '\nInclude /etc/ssh/sshd_config.d/*.conf\n' >> "${ROOT_PREFIX}/etc/ssh/sshd_config"
    fi

    cat > "${svc_dir}/epicpanel-ssh-jails.service" <<EOF
[Unit]
Description=EpicPanel Jailed SSH Bind Mounts
After=local-fs.target
Before=ssh.service sshd.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/opt/epicpanel/agent/current/epicpanel-agent ssh-jail mount-all
ExecStop=/opt/epicpanel/agent/current/epicpanel-agent ssh-jail unmount-all

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 "${svc_dir}/epicpanel-ssh-jails.service"

    if [[ -z "${ROOT_PREFIX}" ]] && command -v systemctl >/dev/null 2>&1; then
        if [[ "${OS_FAMILY}" == "debian" ]] && command -v apt-get >/dev/null 2>&1; then
            local deb_pkgs=()
            command -v sshd >/dev/null 2>&1 || deb_pkgs+=(openssh-server openssh-client)
            command -v named >/dev/null 2>&1 || deb_pkgs+=(bind9)
            command -v ufw >/dev/null 2>&1 || deb_pkgs+=(ufw)
            if [[ ${#deb_pkgs[@]} -gt 0 ]]; then
                if apt-cache show bind9utils >/dev/null 2>&1; then
                    deb_pkgs+=(bind9utils)
                elif apt-cache show bind9-utils >/dev/null 2>&1; then
                    deb_pkgs+=(bind9-utils)
                fi
                DEBIAN_FRONTEND=noninteractive apt-get update -qq && apt-get install -y -qq "${deb_pkgs[@]}"
            fi
        elif [[ "${OS_FAMILY}" == "rhel" ]] && command -v dnf >/dev/null 2>&1; then
            case "${OS_ID}" in
                amzn|fedora) ;;
                ol)
                    dnf install -y -q "oracle-epel-release-el${OS_VERSION_ID%%.*}" >/dev/null 2>&1 \
                        || dnf install -y -q epel-release >/dev/null 2>&1 || true ;;
                rhel)
                    dnf install -y -q epel-release >/dev/null 2>&1 \
                        || dnf install -y -q "https://dl.fedoraproject.org/pub/epel/epel-release-latest-${OS_VERSION_ID%%.*}.noarch.rpm" >/dev/null 2>&1 || true ;;
                *)
                    dnf install -y -q epel-release >/dev/null 2>&1 || true ;;
            esac
            local rhel_pkgs=()
            command -v sshd >/dev/null 2>&1 || rhel_pkgs+=(openssh-server openssh-clients)
            command -v named >/dev/null 2>&1 || rhel_pkgs+=(bind bind-utils)
            if ! command -v ufw >/dev/null 2>&1; then
                if dnf list available ufw >/dev/null 2>&1; then
                    rhel_pkgs+=(ufw)
                elif ! command -v firewall-cmd >/dev/null 2>&1 && ! command -v nft >/dev/null 2>&1; then
                    if dnf list available nftables >/dev/null 2>&1; then
                        rhel_pkgs+=(nftables)
                    elif dnf list available firewalld >/dev/null 2>&1; then
                        rhel_pkgs+=(firewalld)
                    fi
                fi
            fi
            if [[ ${#rhel_pkgs[@]} -gt 0 ]]; then
                dnf install -y -q --allowerasing "${rhel_pkgs[@]}"
            fi
        fi
    fi

    local bind_dir="${ROOT_PREFIX}/etc/bind"
    local zones_dir="${bind_dir}/zones"
    local inc_file="${bind_dir}/named.conf.epicpanel"
    mkdir -p "${bind_dir}" "${zones_dir}"
    chmod 0755 "${bind_dir}" "${zones_dir}"
    if [[ ! -f "${inc_file}" ]]; then
        printf '// Managed by EpicPanel — Do not edit manually\n' > "${inc_file}"
        chmod 0644 "${inc_file}"
    fi
    if [[ -f "${bind_dir}/named.conf.local" ]] && ! grep -qF '/etc/bind/named.conf.epicpanel' "${bind_dir}/named.conf.local"; then
        printf '\ninclude "/etc/bind/named.conf.epicpanel";\n' >> "${bind_dir}/named.conf.local"
    fi
    if [[ -f "${ROOT_PREFIX}/etc/named.conf" ]] && ! grep -qF '/etc/bind/named.conf.epicpanel' "${ROOT_PREFIX}/etc/named.conf"; then
        printf '\ninclude "/etc/bind/named.conf.epicpanel";\n' >> "${ROOT_PREFIX}/etc/named.conf"
    fi
    if [[ -z "${ROOT_PREFIX}" ]] && command -v systemctl >/dev/null 2>&1; then
        if [[ "${OS_FAMILY}" == "rhel" ]]; then
            if [[ ! -f /etc/rndc.key ]] && command -v rndc-confgen >/dev/null 2>&1; then
                rndc-confgen -a -r /dev/urandom >/dev/null 2>&1 || true
            fi
            if command -v getenforce >/dev/null 2>&1 && [[ "$(getenforce 2>/dev/null || true)" == "Enforcing" ]]; then
                restorecon -RF /etc/bind /etc/named.conf /etc/rndc.key 2>/dev/null || true
                chcon -R -t named_conf_t /etc/bind 2>/dev/null || true
                chcon -R -t named_zone_t /etc/bind/zones 2>/dev/null || true
            fi
        fi
        if systemctl list-unit-files named.service >/dev/null 2>&1 && systemctl list-unit-files named.service | grep -q '^named\.service'; then
            systemctl enable --now named >/dev/null 2>&1 || true
        elif systemctl list-unit-files bind9.service >/dev/null 2>&1 && systemctl list-unit-files bind9.service | grep -q '^bind9\.service'; then
            systemctl enable --now bind9 >/dev/null 2>&1 || true
        fi
        if command -v ufw >/dev/null 2>&1; then
            local ssh_port="22"
            if [[ -f /etc/ssh/sshd_config ]]; then
                local cfg_port
                cfg_port="$(grep -hE '^[[:space:]]*Port[[:space:]]+[0-9]+' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | awk '{print $2}' | tail -n1 || true)"
                if [[ -n "${cfg_port}" && "${cfg_port}" =~ ^[0-9]+$ ]]; then
                    ssh_port="${cfg_port}"
                fi
            fi
            ufw allow "${ssh_port}/tcp" >/dev/null 2>&1 || true
            ufw allow 80/tcp >/dev/null 2>&1 || true
            ufw allow 443/tcp >/dev/null 2>&1 || true
        fi
    fi

    if [[ -z "${ROOT_PREFIX}" ]] && command -v systemctl >/dev/null 2>&1; then
        sysctl -p "${ROOT_PREFIX}/etc/sysctl.d/99-epicpanel-jail.conf" >/dev/null 2>&1 || true
        if ! /opt/epicpanel/agent/current/epicpanel-agent ssh-jail check >/dev/null 2>&1; then
            /opt/epicpanel/agent/current/epicpanel-agent ssh-jail check || true
            log_error "Host failed EpicPanel Jailed SSH preflight validation."
            exit 1
        fi
        /opt/epicpanel/agent/current/epicpanel-agent ssh-jail sync-base >/dev/null 2>&1 || true
        systemctl daemon-reload
        systemctl enable epicpanel-ssh-jails >/dev/null 2>&1 || true
        systemctl enable epicpanel-agent >/dev/null 2>&1 || true
        systemctl restart epicpanel-agent
        local tries=15 ready_ok=false
        while [[ ${tries} -gt 0 ]]; do
            if curl -fsS "http://127.0.0.1:${LISTEN_ADDR##*:}/ready" >/dev/null 2>&1; then
                ready_ok=true
                break
            fi
            sleep 1
            tries=$((tries - 1))
        done
        if [[ "${ready_ok}" != true ]]; then
            log_warn "epicpanel-agent started; inspect logs with: journalctl -u epicpanel-agent -n 50 --no-pager"
        else
            log_ok "epicpanel-agent is active and passing /ready health checks."
        fi
    fi
}

main() {
    parse_args "$@"
    if [[ "${SOURCE_ONLY}" == true ]]; then
        return 0
    fi
    log_info "EpicPanel Node Agent installer v${EP_AGENT_INSTALLER_VERSION} (channel=${CHANNEL}, yes=${YES_MODE})"
    check_root
    detect_os_and_arch
    check_resources_and_port

    if [[ -z "${CORE_URL}" ]]; then
        log_error "--url is required (e.g., --url https://panel.example.com --token <token>)"
        exit 1
    fi
    require_https_url "${CORE_URL}"

    WORK_TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/epicpanel-agent-get.XXXXXX")"
    local keyset_file="${WORK_TMPDIR}/release-keys.json"
    printf '%s\n' "${EMBEDDED_RELEASE_KEYS_JSON}" > "${keyset_file}"

    local staged_bin="" resolved_version="${TARGET_VERSION:-1.0.0}"

    if [[ -n "${LOCAL_BINARY}" ]]; then
        [[ -f "${LOCAL_BINARY}" ]] || { log_error "--local-binary not found: ${LOCAL_BINARY}"; exit 1; }
        staged_bin="${LOCAL_BINARY}"
    else
        for cmd in curl openssl python3 sha256sum; do
            command -v "${cmd}" >/dev/null 2>&1 || { log_error "Missing required tool '${cmd}'."; exit 1; }
        done
        local man_url="${UPDATES_URL}/${CHANNEL}/agent.json"
        if [[ -n "${SELF_HOSTED_DOWNLOADS_URL}" ]]; then
            require_https_url "${SELF_HOSTED_DOWNLOADS_URL}"
            man_url="${SELF_HOSTED_DOWNLOADS_URL}/agent.json"
        fi
        local man_file="${WORK_TMPDIR}/agent.json" man_sig="${WORK_TMPDIR}/agent.json.sig"
        log_info "Fetching signed agent manifest from ${man_url}..."
        curl_fetch "${man_url}" "${man_file}" || { log_error "Failed to fetch ${man_url}"; exit 1; }
        curl_fetch "${man_url}.sig" "${man_sig}" || { log_error "Failed to fetch ${man_url}.sig"; exit 1; }

        local kid
        kid="$(python3 - "${man_file}" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
sig = m.get("signature") if isinstance(m.get("signature"), dict) else {}
print(sig.get("key_id") or m.get("key_id") or "")
PY
)"
        verify_detached_ed25519 "${man_file}" "${man_sig}" "${keyset_file}" "${kid}"

        local parsed=()
        mapfile -t parsed < <(python3 - "${man_file}" "${CHANNEL}" "${PLATFORM}" <<'PY'
import json, re, sys
from datetime import datetime, timezone
m = json.load(open(sys.argv[1]))
if m.get("schema_version") != 1: raise SystemExit("invalid schema_version")
if m.get("product") != "epicpanel-agent": raise SystemExit("unexpected product")
if m.get("channel") != sys.argv[2]: raise SystemExit("channel mismatch")
exp = datetime.fromisoformat(m["expires_at"].replace("Z", "+00:00"))
if datetime.now(timezone.utc) > exp: raise SystemExit("manifest expired")
plat = m.get("platforms", {}).get(sys.argv[3])
if not plat: raise SystemExit(f"platform {sys.argv[3]} missing")
sha = str(plat.get("sha256", "")).lower()
if not re.fullmatch(r"[a-f0-9]{64}", sha): raise SystemExit("invalid sha256")
print(m["version"])
print(plat["url"])
print(sha)
print(int(plat["size"]))
PY
)
        resolved_version="${parsed[0]}"
        local bin_url="${parsed[1]}" bin_sha="${parsed[2]}" bin_size="${parsed[3]}"
        if [[ -n "${TARGET_VERSION}" && "${resolved_version}" != "${TARGET_VERSION}" ]]; then
            log_error "Expected agent v${TARGET_VERSION}, got v${resolved_version}."
            exit 1
        fi
        if [[ -n "${SELF_HOSTED_DOWNLOADS_URL}" ]]; then
            validate_allowed_download_url "${bin_url}" "${SELF_HOSTED_DOWNLOADS_URL}"
        else
            validate_allowed_download_url "${bin_url}" "${RELEASE_BASE}"
        fi
        staged_bin="${WORK_TMPDIR}/epicpanel-agent"
        log_info "Downloading epicpanel-agent v${resolved_version} (${PLATFORM})..."
        curl_fetch "${bin_url}" "${staged_bin}" || { log_error "Download failed for ${bin_url}"; exit 1; }
        local actual_size actual_sha
        actual_size="$(wc -c < "${staged_bin}" | tr -d '[:space:]')"
        if [[ "${bin_size}" -gt 0 && "${actual_size}" -ne "${bin_size}" ]]; then
            log_error "Binary size mismatch: got ${actual_size}, expected ${bin_size}"
            exit 1
        fi
        actual_sha="$(sha256sum "${staged_bin}" | awk '{print $1}')"
        if [[ "${actual_sha}" != "${bin_sha}" ]]; then
            log_error "SHA-256 verification failed for agent binary."
            exit 1
        fi
        log_ok "Verified Ed25519 signature and SHA-256 checksum for epicpanel-agent v${resolved_version}."
    fi

    mkdir -p "${ROOT_PREFIX}/etc/epicpanel"
    cp -f "${keyset_file}" "${ROOT_PREFIX}/etc/epicpanel/release-keys.json"
    chmod 0644 "${ROOT_PREFIX}/etc/epicpanel/release-keys.json"

    install_verified_binary "${staged_bin}" "${resolved_version}"
    write_agent_config_and_service "${resolved_version}"
}

main "$@"
