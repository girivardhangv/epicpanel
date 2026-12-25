#!/usr/bin/env bash
# Bootstraps or refreshes the standalone updater from the signed panel release
# bundle without running the panel installer or changing the active panel release.
set -euo pipefail
umask 077

readonly SCRIPT_VERSION="1.0.0"
readonly DEFAULT_UPDATES_URL="https://raw.githubusercontent.com/girivardhangv/epicpanel/main/updates"
readonly DEFAULT_RELEASE_BASE="https://github.com/girivardhangv/epicpanel/releases/download"
readonly DEFAULT_CHANNEL="stable"

read -r -d '' EMBEDDED_KEYS <<'__EPICPANEL_KEYS__' || true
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

CHANNEL="${EPICPANEL_CHANNEL:-${DEFAULT_CHANNEL}}"
RUNTIME_CHANNEL="${EPICPANEL_RUNTIME_CHANNEL:-stable}"
UPDATES_URL="${EPICPANEL_UPDATE_BASE:-${EPICPANEL_UPDATES_URL:-${DEFAULT_UPDATES_URL}}}"
RELEASE_BASE="${EPICPANEL_RELEASE_BASE:-${DEFAULT_RELEASE_BASE}}"
INSTALL_ROOT="${EPICPANEL_INSTALL_ROOT:-/opt/epicpanel}"
BIN_DIR="${EPICPANEL_BIN_DIR:-/usr/local/bin}"
CONFIG_DIR="${EPICPANEL_CONFIG_DIR:-/etc/epicpanel}"
SYSTEMD_DIR="${EPICPANEL_SYSTEMD_DIR:-/etc/systemd/system}"
ROOT_PREFIX="${EPICPANEL_TEST_ROOT:-}"
YES_MODE=false
WORK_DIR=""
LOCK_FD=""
ACTIVATED=false
BACKUP_DESTS=()
BACKUP_EXISTED=()
STAGED_FILES=()

log() { printf '[epicpanel-updater-bootstrap] %s\n' "$*" >&2; }
fail() { log "ERROR: $*"; exit 1; }

usage() {
    cat <<'EOF'
Usage: sudo bash get/updater.sh [--channel stable|beta|dev] [--runtime-channel stable|beta|dev] [--yes]

Options:
  --channel <channel>       Release channel (default: stable)
  --runtime-channel <channel> Runtime channel, independent from panel (default: stable)
  --updates-url <https-url> Signed manifest base URL
  --release-base <https-url> Allowed GitHub Release asset base URL
  --install-root <path>     EpicPanel installation root
  --bin-dir <path>          Updater binary directory
  --config-dir <path>       EpicPanel configuration directory
  --yes                     Do not prompt before installing the verified updater
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --channel) [[ $# -ge 2 ]] || fail "--channel needs a value"; CHANNEL="$2"; shift 2 ;;
            --runtime-channel) [[ $# -ge 2 ]] || fail "--runtime-channel needs a value"; RUNTIME_CHANNEL="$2"; shift 2 ;;
            --updates-url) [[ $# -ge 2 ]] || fail "--updates-url needs a value"; UPDATES_URL="$2"; shift 2 ;;
            --release-base) [[ $# -ge 2 ]] || fail "--release-base needs a value"; RELEASE_BASE="$2"; shift 2 ;;
            --install-root) [[ $# -ge 2 ]] || fail "--install-root needs a value"; INSTALL_ROOT="$2"; shift 2 ;;
            --bin-dir) [[ $# -ge 2 ]] || fail "--bin-dir needs a value"; BIN_DIR="$2"; shift 2 ;;
            --config-dir) [[ $# -ge 2 ]] || fail "--config-dir needs a value"; CONFIG_DIR="$2"; shift 2 ;;
            -y|--yes) YES_MODE=true; shift ;;
            -h|--help) usage; exit 0 ;;
            *) fail "unknown option $1" ;;
        esac
    done
    case "$CHANNEL" in stable|beta|dev) ;; *) fail "unsupported channel $CHANNEL" ;; esac
    case "$RUNTIME_CHANNEL" in stable|beta|dev) ;; *) fail "unsupported runtime channel $RUNTIME_CHANNEL" ;; esac
    UPDATES_URL="${UPDATES_URL%/}"
    RELEASE_BASE="${RELEASE_BASE%/}"
    [[ "$UPDATES_URL" == https://* && "$RELEASE_BASE" == https://* ]] || fail "manifest and release URLs must use HTTPS"
    [[ "$INSTALL_ROOT" == /* && "$BIN_DIR" == /* && "$CONFIG_DIR" == /* ]] || fail "install paths must be absolute"
}

require_tools() {
    local tool
    for tool in curl openssl python3 sha256sum install flock; do
        command -v "$tool" >/dev/null 2>&1 || fail "required tool not found: $tool"
    done
    if [[ -z "$ROOT_PREFIX" && "$EUID" -ne 0 ]]; then
        fail "run this bootstrap as root"
    fi
}

cleanup() {
    local status=$?
    if [[ $status -ne 0 && "$ACTIVATED" == true ]]; then
        log "Installation failed; restoring the previous updater files."
        local i dest backup temp
        for ((i=${#BACKUP_DESTS[@]}-1; i>=0; i--)); do
            dest="${BACKUP_DESTS[$i]}"
            backup="${WORK_DIR}/backups/${i}"
            if [[ "${BACKUP_EXISTED[$i]}" == true ]]; then
                mkdir -p "$(dirname "$dest")"
                temp="${dest}.restore.$$"
                cp -a "$backup" "$temp"
                mv -f "$temp" "$dest"
            else
                rm -f "$dest"
            fi
        done
        if [[ -z "$ROOT_PREFIX" ]]; then systemctl daemon-reload >/dev/null 2>&1 || true; fi
    fi
    if [[ -n "$LOCK_FD" ]]; then eval "exec ${LOCK_FD}>&-"; fi
    local staged
    for staged in "${STAGED_FILES[@]:-}"; do [[ -z "$staged" ]] || rm -f "$staged"; done
    if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then rm -rf "$WORK_DIR"; fi
    exit "$status"
}
trap cleanup EXIT

curl_fetch() {
    local url="$1" output="$2"
    [[ "$url" == https://* ]] || fail "refusing non-HTTPS URL $url"
    curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --max-redirs 5 \
        --retry 4 --retry-all-errors --connect-timeout 15 --max-time 600 -o "$output" "$url"
}

extract_trusted_pems() {
    local keyset="$1" out_dir="$2" key_id="$3"
    python3 - "$keyset" "$out_dir" "$key_id" <<'PY'
import json, os, sys
from datetime import datetime, timezone
source, out_dir, wanted = sys.argv[1:]
now = datetime.now(timezone.utc)
count = 0
with open(source, encoding="utf-8") as fh:
    keys = json.load(fh).get("keys", [])
for key in keys:
    if wanted and key.get("key_id") != wanted:
        continue
    if key.get("status") not in ("active", "retired") or key.get("algorithm", "").lower() != "ed25519":
        continue
    before = datetime.fromisoformat(key["not_before"].replace("Z", "+00:00"))
    after = datetime.fromisoformat(key["not_after"].replace("Z", "+00:00"))
    if not before <= now <= after:
        continue
    pem = key.get("public_key_pem", "").replace("\\n", "\n")
    if "BEGIN PUBLIC KEY" not in pem:
        continue
    path = os.path.join(out_dir, key["key_id"] + ".pem")
    with open(path, "w", encoding="utf-8") as out:
        out.write(pem)
    print(path)
    count += 1
if not count:
    raise SystemExit(2)
PY
}

verify_detached() {
    local payload="$1" signature="$2" keyset="$3" key_id="$4" pem
    local pem_dir="${WORK_DIR}/pems"
    mkdir -p "$pem_dir"
    local pems
    pems="$(extract_trusted_pems "$keyset" "$pem_dir" "$key_id")" || fail "no trusted active Ed25519 key for $key_id"
    while IFS= read -r pem; do
        [[ -n "$pem" ]] || continue
        if openssl pkeyutl -verify -rawin -pubin -inkey "$pem" -in "$payload" -sigfile "$signature" >/dev/null 2>&1; then
            return 0
        fi
    done <<< "$pems"
    fail "Ed25519 signature verification failed for $payload"
}

manifest_key_id() {
    python3 - "$1" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    doc = json.load(fh)
print((doc.get("signature") or {}).get("key_id", ""))
PY
}

parse_panel_manifest() {
    python3 - "$1" "$CHANNEL" "$PLATFORM" "$RELEASE_BASE" "${5:-}" <<'PY'
import json, re, sys
from datetime import datetime, timezone
from urllib.parse import urlparse
path, channel, platform, release_base, current_version = sys.argv[1:]
with open(path, encoding="utf-8") as fh:
    doc = json.load(fh)
if doc.get("schema_version") != 1 or doc.get("product") != "epicpanel":
    raise SystemExit("unsupported panel manifest schema or product")
if doc.get("channel") != channel:
    raise SystemExit("panel manifest channel mismatch")
expires = datetime.fromisoformat(doc["expires_at"].replace("Z", "+00:00"))
if datetime.now(timezone.utc) > expires:
    raise SystemExit("panel manifest is expired")
artifact = doc.get("platforms", {}).get(platform)
if not artifact:
    raise SystemExit(f"panel manifest has no artifact for {platform}")
filename = artifact.get("filename", "")
if not re.fullmatch(r"[A-Za-z0-9._-]+", filename):
    raise SystemExit("unsafe artifact filename")
url = artifact.get("url", "")
base = release_base.rstrip("/") + "/"
if not url.startswith(base) or urlparse(url).scheme != "https":
    raise SystemExit("artifact URL is outside the configured release base")
digest = str(artifact.get("sha256", "")).lower()
if not re.fullmatch(r"[a-f0-9]{64}", digest):
    raise SystemExit("invalid artifact SHA-256")
size = int(artifact.get("size", 0))
if size <= 0:
    raise SystemExit("invalid artifact size")
version = doc.get("version", "")
match = re.fullmatch(r"([0-9]+)\.([0-9]+)\.([0-9]+)(?:-[0-9A-Za-z.-]+)?", version)
if not match:
    raise SystemExit("invalid panel version")
if current_version:
    current = re.fullmatch(r"([0-9]+)\.([0-9]+)\.([0-9]+)(?:-[0-9A-Za-z.-]+)?", current_version)
    if current and tuple(map(int, match.groups())) < tuple(map(int, current.groups())):
        raise SystemExit(f"refusing panel release downgrade from {current_version} to {version}")
revision = int(doc.get("revision", 0))
if revision <= 0:
    raise SystemExit("invalid panel manifest revision")
print(version)
print(filename)
print(url)
print(digest)
print(size)
print(revision)
PY
}

extract_safe_updater_files() {
    python3 - "$1" "$2" <<'PY'
import os, shutil, sys, tarfile
archive, destination = sys.argv[1:]
needed = {"bin/epicpanel-updater", "deploy/systemd/epicpanel-updater.service", "deploy/systemd/epicpanel-updater.timer"}
found = set()
members = {}
seen = set()
total = 0
with tarfile.open(archive, "r:gz") as tf:
    for member in tf.getmembers():
        name = member.name
        if name.startswith("/") or "\\" in name:
            raise SystemExit(f"unsafe archive path: {name}")
        while name.startswith("./"):
            name = name[2:]
        if name in ("", "."):
            if member.isdir():
                continue
            raise SystemExit(f"invalid archive root entry: {member.name}")
        parts = name.split("/")
        if any(part in ("", ".", "..") for part in parts):
            raise SystemExit(f"unsafe archive path: {member.name}")
        if member.issym() or member.islnk() or not (member.isfile() or member.isdir()):
            raise SystemExit(f"unsafe archive entry type: {name}")
        if name in seen:
            raise SystemExit(f"duplicate archive path: {name}")
        seen.add(name)
        total += member.size
        if total > 8 * 1024 * 1024 * 1024:
            raise SystemExit("release archive exceeds the 8 GiB uncompressed size limit")
        if member.isfile() and name in needed:
            found.add(name)
            members[name] = member
if found != needed:
    raise SystemExit(f"release archive is missing updater files: {sorted(needed - found)}")
os.makedirs(destination, mode=0o700, exist_ok=True)
with tarfile.open(archive, "r:gz") as tf:
    for name, member in members.items():
        target = os.path.join(destination, os.path.basename(name))
        source = tf.extractfile(member)
        if source is None:
            raise SystemExit(f"could not read updater file: {name}")
        with source, open(target, "xb") as output:
            shutil.copyfileobj(source, output)
        os.chmod(target, 0o755 if name == "bin/epicpanel-updater" else 0o644)
PY
}

backup_destination() {
    local dest="$1" index=${#BACKUP_DESTS[@]}
    mkdir -p "${WORK_DIR}/backups"
    BACKUP_DESTS+=("$dest")
    if [[ -e "$dest" || -L "$dest" ]]; then
        BACKUP_EXISTED+=(true)
        cp -a "$dest" "${WORK_DIR}/backups/${index}"
    else
        BACKUP_EXISTED+=(false)
    fi
}

atomic_install() {
    local source="$1" destination="$2" mode="$3" directory stage
    directory="$(dirname "$destination")"
    mkdir -p "$directory"
    stage="$(mktemp "${directory}/.$(basename "$destination").new.XXXXXX")"
    STAGED_FILES+=("$stage")
    install -m "$mode" "$source" "$stage"
    mv -f "$stage" "$destination"
}

main() {
    parse_args "$@"
    require_tools
    if [[ -z "$ROOT_PREFIX" && "$YES_MODE" != true ]]; then
        [[ -t 0 ]] || fail "non-interactive use requires --yes"
        read -r -p "Install the independently signed EpicPanel updater from the ${CHANNEL} channel? [y/N] " answer
        [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]] || fail "cancelled"
    fi
    local platform_arch
    case "$(uname -m)" in
        x86_64|amd64) platform_arch=amd64 ;;
        aarch64|arm64) platform_arch=arm64 ;;
        *) fail "unsupported architecture $(uname -m)" ;;
    esac
    [[ "$(uname -s)" == Linux ]] || fail "Linux is required"
    PLATFORM="linux-${platform_arch}"
    log "Updater bootstrap v${SCRIPT_VERSION}; target ${PLATFORM}, channel ${CHANNEL}."

    INSTALL_ROOT="${ROOT_PREFIX}${INSTALL_ROOT}"
    BIN_DIR="${ROOT_PREFIX}${BIN_DIR}"
    CONFIG_DIR="${ROOT_PREFIX}${CONFIG_DIR}"
    SYSTEMD_DIR="${ROOT_PREFIX}${SYSTEMD_DIR}"
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/epicpanel-updater-bootstrap.XXXXXX")"
    mkdir -p "${INSTALL_ROOT}/shared"
    if command -v flock >/dev/null 2>&1; then
        exec 9>"${INSTALL_ROOT}/shared/updates.lock"
        flock -n 9 || fail "another EpicPanel update is in progress"
        LOCK_FD=9
    fi

    local keyset="${WORK_DIR}/release-keys.json"
    printf '%s\n' "$EMBEDDED_KEYS" > "$keyset"
    local remote_keys="${WORK_DIR}/keys.json" remote_sig="${WORK_DIR}/keys.json.sig"
    if curl --fail --location --proto '=https' --proto-redir '=https' -o "$remote_keys" "${UPDATES_URL}/keys.json" 2>/dev/null && \
       curl --fail --location --proto '=https' --proto-redir '=https' -o "$remote_sig" "${UPDATES_URL}/keys.json.sig" 2>/dev/null; then
        if verify_detached "$remote_keys" "$remote_sig" "$keyset" ""; then
            keyset="$remote_keys"
            log "Using the verified rotated release keyset."
        fi
    fi

    local manifest="${WORK_DIR}/panel.json" signature="${WORK_DIR}/panel.json.sig"
    curl_fetch "${UPDATES_URL}/${CHANNEL}/panel.json" "$manifest"
    curl_fetch "${UPDATES_URL}/${CHANNEL}/panel.json.sig" "$signature"
    verify_detached "$manifest" "$signature" "$keyset" "$(manifest_key_id "$manifest")"
    local current_version=""
    if [[ -f "${INSTALL_ROOT}/current/RELEASE.json" ]]; then
        current_version="$(python3 - "${INSTALL_ROOT}/current/RELEASE.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    print(json.load(fh).get("version", ""))
PY
)"
    fi
    local parsed=()
    mapfile -t parsed < <(parse_panel_manifest "$manifest" "$CHANNEL" "$PLATFORM" "$RELEASE_BASE" "$current_version") || fail "invalid signed panel manifest"
    [[ ${#parsed[@]} -eq 6 ]] || fail "could not parse signed updater artifact metadata"
    local version="${parsed[0]}" filename="${parsed[1]}" url="${parsed[2]}" expected_sha="${parsed[3]}" expected_size="${parsed[4]}" manifest_revision="${parsed[5]}"
    local current_revision=0
    if [[ -f "${INSTALL_ROOT}/shared/panel_manifest_revision" ]]; then
        current_revision="$(tr -cd '0-9' < "${INSTALL_ROOT}/shared/panel_manifest_revision")"
        current_revision="${current_revision:-0}"
    fi
    (( manifest_revision >= current_revision )) || fail "refusing replayed panel manifest revision ${manifest_revision} (installed ${current_revision})"
    local archive="${WORK_DIR}/${filename}"
    curl_fetch "$url" "$archive"
    [[ "$(wc -c < "$archive" | tr -d '[:space:]')" == "$expected_size" ]] || fail "release archive size mismatch"
    [[ "$(sha256sum "$archive" | awk '{print $1}')" == "$expected_sha" ]] || fail "release archive SHA-256 mismatch"
    local extract="${WORK_DIR}/extract"
    extract_safe_updater_files "$archive" "$extract" || fail "release archive contains unsafe paths or file types"

    if [[ -z "$ROOT_PREFIX" ]]; then
        command -v systemctl >/dev/null 2>&1 || fail "systemd is required to install the updater timer"
        [[ -d /run/systemd/system ]] || fail "systemd must be running"
    fi
    mkdir -p "$BIN_DIR" "$SYSTEMD_DIR" "$CONFIG_DIR"
    [[ -x "${extract}/epicpanel-updater" ]] || fail "signed panel release has no executable updater"
    "${extract}/epicpanel-updater" version >/dev/null || fail "signed updater binary failed its version probe"

    local updater_dest="${BIN_DIR}/epicpanel-updater"
    local service_dest="${SYSTEMD_DIR}/epicpanel-updater.service"
    local timer_dest="${SYSTEMD_DIR}/epicpanel-updater.timer"
    local keys_dest="${CONFIG_DIR}/release-keys.json"
    backup_destination "$updater_dest"
    backup_destination "$service_dest"
    backup_destination "$timer_dest"
    [[ -e "$keys_dest" || -L "$keys_dest" ]] || backup_destination "$keys_dest"
    local updates_config="${CONFIG_DIR}/updates.yaml"
    [[ -e "$updates_config" || -L "$updates_config" ]] || backup_destination "$updates_config"
    ACTIVATED=true

    atomic_install "${extract}/epicpanel-updater" "$updater_dest" 0755
    atomic_install "${extract}/epicpanel-updater.service" "$service_dest" 0644
    atomic_install "${extract}/epicpanel-updater.timer" "$timer_dest" 0644
    if [[ ! -e "$keys_dest" ]]; then
        atomic_install "$keyset" "$keys_dest" 0644
    fi
    if [[ ! -e "${CONFIG_DIR}/updates.yaml" ]]; then
        cat > "${WORK_DIR}/updates.yaml" <<EOF
channel: ${CHANNEL}
runtime_channel: ${RUNTIME_CHANNEL}
updates_base_url: ${UPDATES_URL}
release_base_url: ${RELEASE_BASE}
keyset_path: ${keys_dest}
EOF
        chmod 0600 "${WORK_DIR}/updates.yaml"
        atomic_install "${WORK_DIR}/updates.yaml" "$updates_config" 0600
    fi
    if [[ -z "$ROOT_PREFIX" ]]; then
        systemctl daemon-reload
        systemctl enable --now epicpanel-updater.timer
    fi
    ACTIVATED=false
    log "Installed the verified EpicPanel updater v${version}; panel files and database were not changed."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
