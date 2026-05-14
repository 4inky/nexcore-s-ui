#!/bin/bash
# nexcore-s-ui · install (fresh install only — for upgrades use update.sh
# or `nexcore-s-ui update`).
#
# Usage:
#   bash <(curl -Ls https://raw.githubusercontent.com/DoBestone/nexcore-s-ui/main/install.sh)
#   bash <(curl -Ls https://raw.githubusercontent.com/DoBestone/nexcore-s-ui/main/install.sh) v1.0.0
#   bash <(curl -Ls https://raw.githubusercontent.com/DoBestone/nexcore-s-ui/main/install.sh) --force
#   bash <(curl -Ls https://raw.githubusercontent.com/DoBestone/nexcore-s-ui/main/install.sh) --help
#
# Defaults:
#   - Panel port is randomly generated (10000-60000, with port availability check)
#   - Panel path is randomly generated (16-character URL-safe slug)
#   - When --secure-entry is enabled, slug is upgraded to 32 characters
#   - Use --fixed to revert to old defaults 3095 / /app/
#
# Completely independent from upstream alireza0/s-ui, can coexist on the same machine:
#   - Install directory    /usr/local/nexcore-s-ui/      (upstream is /usr/local/s-ui/)
#   - systemd             nexcore-s-ui.service          (upstream is s-ui.service)
#   - CLI command         /usr/bin/nexcore-s-ui         (upstream is /usr/bin/s-ui)
#   - Database            /usr/local/nexcore-s-ui/db/nexcore-s-ui.db
#                                                       (upstream is /usr/local/s-ui/db/s-ui.db)
#
# Environment variables to override defaults:
#   GH_OWNER  GH_REPO  INSTALL_DIR  PKG_PREFIX  CMD_NAME  SERVICE_NAME
#   PANEL_PORT  PANEL_PATH  SECURE_ENTRY  SECURE_ENTRY_PATH  USE_FIXED_DEFAULT
#
# First install: fully automatic with random credentials + random port + random path, outputs all info immediately after install.

set -eo pipefail

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
blue='\033[0;34m'
cyan='\033[0;36m'
plain='\033[0m'

CMD_NAME="${CMD_NAME:-nexcore-s-ui}"
SERVICE_NAME="${SERVICE_NAME:-${CMD_NAME}}"
GH_OWNER="${GH_OWNER:-DoBestone}"
GH_REPO="${GH_REPO:-nexcore-s-ui}"
INSTALL_DIR="${INSTALL_DIR:-/usr/local/${CMD_NAME}}"
PKG_PREFIX="${PKG_PREFIX:-nexcore-s-ui}"   # tarball top-level directory name, consistent with release package structure
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
DB_PATH="${INSTALL_DIR}/db/${CMD_NAME}.db"

FORCE=false
TARGET_VERSION=""
# Panel first-install parameters customizable during installation. Empty value = follow "secure random" path (see apply_initial_settings).
# CLI parameters and ENV variables are equivalent, CLI takes precedence (ENV is fallback).
PANEL_PORT="${PANEL_PORT:-}"
PANEL_PATH="${PANEL_PATH:-}"
# --secure-entry: enable = path uses longer slug (32 characters) + explicit warning "must record".
# --secure-entry=mySlug: enable + use specified slug, skip randomization (custom secure entry).
SECURE_ENTRY="${SECURE_ENTRY:-}"
SECURE_ENTRY_PATH="${SECURE_ENTRY_PATH:-}"
# --fixed: use old defaults (3095 / /app/), fallback for "ops who like the old address".
# Syntactic sugar equivalent to PANEL_PORT=3095 PANEL_PATH=/app/
USE_FIXED_DEFAULT="${USE_FIXED_DEFAULT:-}"

# Installation info callback — "POST credentials to webhook" mechanism for master control/cloud providers.
# Security design:
#   - URL can be passed via CLI / ENV (URL is not a secret)
#   - REPORT_KEY must use ENV only (CLI would expose it in /proc/<pid>/cmdline, leaked by ps)
#   - HMAC-SHA256(body, REPORT_KEY) → X-NexCore-Signature header
#   - Defaults to HTTPS, --report-allow-http only allows plaintext (for testing)
#   - Single POST + 10s timeout, failure warns not dies — credentials already in terminal / journal
# Usage:
#   REPORT_KEY=secret bash <(curl ... install.sh) --report-url=https://x/cb
#   REPORT_URL=https://... REPORT_KEY=secret bash <(curl ... install.sh)
REPORT_URL_RAW="${REPORT_URL:-}"
REPORT_KEY_RAW="${REPORT_KEY:-}"
REPORT_ALLOW_HTTP="${REPORT_ALLOW_HTTP:-}"
REPORT_KEY_VIA_CLI=0

show_help() {
    # Use printf -- "%b" to make ANSI escape work; heredoc under cat is literal characters.
    printf -- "%b\n" \
"${green}nexcore-s-ui · one-click install${plain}

${cyan}Usage:${plain}
  bash <(curl -Ls https://raw.githubusercontent.com/${GH_OWNER}/${GH_REPO}/main/install.sh) [VERSION] [OPTIONS]

${cyan}VERSION${plain} (optional): vX.Y.Z to specify version, default uses latest release.

${cyan}OPTIONS:${plain}
  --port=N             Specify panel port (default: random unused port 10000-60000)
  --path=/xxx/         Specify panel path (default: random 16-character slug)
  --secure-entry       Enable secure entry (random path upgraded to 32 characters, harder to brute-force scan)
  --secure-entry=xxx   Enable secure entry + specify slug
  --fixed              Use old defaults (port 3095 / path /app/), backward compatibility fallback
  --force, -f          Force reinstall (overwrites ${INSTALL_DIR}, preserves db/)
  --help, -h           Show this help

${cyan}Callback (master control auto-deploy nodes):${plain}
  --report-url=URL     POST signed credentials to this URL after install (master receives webhook)
  --report-allow-http  Allow plaintext http:// (default requires https, for testing only)
  REPORT_KEY=secret    HMAC signature KEY (required, ENV only, CLI would leak it)

${cyan}ENV (equivalent to CLI):${plain}
  PANEL_PORT=N         Same as --port=N
  PANEL_PATH=/xxx/     Same as --path=/xxx/
  SECURE_ENTRY=1       Same as --secure-entry
  SECURE_ENTRY_PATH=x  Same as --secure-entry=x
  USE_FIXED_DEFAULT=1  Same as --fixed
  REPORT_URL=URL       Same as --report-url=URL
  REPORT_ALLOW_HTTP=1  Same as --report-allow-http
  GH_OWNER GH_REPO INSTALL_DIR PKG_PREFIX CMD_NAME SERVICE_NAME

${cyan}Examples:${plain}
  # Full random (port + path, safest for first install)
  bash <(curl -Ls .../install.sh)

  # Specify port, random path
  bash <(curl -Ls .../install.sh) --port=33095

  # Long 32-character secure entry (for public production environment)
  bash <(curl -Ls .../install.sh) --secure-entry

  # Old defaults 3095 + /app/ (I'm familiar with this so I use it)
  bash <(curl -Ls .../install.sh) --fixed

  # Upgrade to specific version + force reinstall
  bash <(curl -Ls .../install.sh) v1.5.2 --force"
}

for arg in "$@"; do
    case "$arg" in
        --force|-f)              FORCE=true ;;
        --help|-h)               show_help; exit 0 ;;
        --port=*)                PANEL_PORT="${arg#*=}" ;;
        --path=*)                PANEL_PATH="${arg#*=}" ;;
        --secure-entry)          SECURE_ENTRY=1 ;;
        --secure-entry=*)        SECURE_ENTRY=1; SECURE_ENTRY_PATH="${arg#*=}" ;;
        --fixed)                 USE_FIXED_DEFAULT=1 ;;
        --report-url=*)          REPORT_URL_RAW="${arg#*=}" ;;
        --report-allow-http)     REPORT_ALLOW_HTTP=1 ;;
        --report-key=*)
            # Mark as "KEY passed via CLI"; warn() not yet defined at arg-parse stage,
            # warning issued after helpers are set up.
            REPORT_KEY_RAW="${arg#*=}"
            REPORT_KEY_VIA_CLI=1
            ;;
        v*|V*|[0-9]*)            TARGET_VERSION="$arg" ;;
        *) printf -- "%b\n" "${red}Unknown parameter: $arg${plain}" >&2
           echo "Use --help to see supported parameters" >&2
           exit 1 ;;
    esac
done

# ---------- output helpers ----------

step() { echo -e "${blue}▸${plain} $*"; }
ok()   { echo -e "${green}✓${plain} $*"; }
warn() { echo -e "${yellow}!${plain} $*" >&2; }
err()  { echo -e "${red}✗${plain} $*" >&2; }
die()  { err "$*"; exit 1; }

# ---------- preflight ----------

[[ $EUID -ne 0 ]] && die "This script must be run as root"

if ! command -v systemctl >/dev/null 2>&1; then
    die "This system does not have systemd, cannot install. Only distros with systemd are supported"
fi

case $(uname -m) in
    x86_64|x64|amd64)            ARCH=amd64 ;;
    i*86|x86)                    ARCH=386 ;;
    aarch64|arm64|armv8*|armv8)  ARCH=arm64 ;;
    armv7l|armv7*|armv7|arm)     ARCH=armv7 ;;
    armv6*|armv6)                ARCH=armv6 ;;
    armv5*|armv5)                ARCH=armv5 ;;
    s390x)                       ARCH=s390x ;;
    *) die "Unsupported CPU architecture: $(uname -m)" ;;
esac

# detect existing install — if already installed, use update.sh unless --force
existing_install=false
if [[ -f "${SERVICE_FILE}" ]] || [[ -x "${INSTALL_DIR}/sui" ]]; then
    existing_install=true
fi
if ${existing_install} && ! ${FORCE}; then
    err "Detected ${CMD_NAME} is already installed (${SERVICE_FILE} or ${INSTALL_DIR}/sui exists)."
    echo
    echo -e "  ${cyan}For regular upgrades, use:${plain}"
    echo -e "    bash <(curl -Ls https://raw.githubusercontent.com/${GH_OWNER}/${GH_REPO}/main/update.sh)"
    echo -e "    or:  ${CMD_NAME} update"
    echo
    echo -e "  ${cyan}Force reinstall (overwrite binary, preserve ${INSTALL_DIR}/db/):${plain}"
    echo -e "    bash <(curl -Ls https://raw.githubusercontent.com/${GH_OWNER}/${GH_REPO}/main/install.sh) --force"
    exit 1
fi

# DATA_DIR (db/) parent directory must be writable
if [[ ! -w "$(dirname "${INSTALL_DIR}")" ]]; then
    die "Cannot write to $(dirname "${INSTALL_DIR}") — check root permissions"
fi

free_tmp_kb=$(df -k /tmp 2>/dev/null | awk 'NR==2{print $4}')
if [[ -n "${free_tmp_kb}" && "${free_tmp_kb}" -lt 102400 ]]; then
    warn "/tmp free space < 100MB ($((free_tmp_kb / 1024))MB), download/extract may fail"
fi

mem_kb=$(awk '/MemTotal/{print $2}' /proc/meminfo 2>/dev/null || echo 0)
if [[ "${mem_kb}" -gt 0 && "${mem_kb}" -lt 524288 ]]; then
    warn "System memory < 512MB ($((mem_kb / 1024))MB), sing-box + panel + sqlite running together may OOM"
fi

# Reminder about coexistence with upstream s-ui / 3x-ui
if [[ -f /etc/systemd/system/s-ui.service ]] || [[ -x /usr/local/s-ui/sui ]]; then
    warn "Detected alireza0/s-ui also on this machine. Two panels have independent paths, but avoid port conflicts (this script's random port can help)"
fi

echo -e "${green}Architecture:${plain} ${ARCH}"

# ---------- deps ----------

ensure_pkg() {
    local pkgs="$*"
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -y >/dev/null 2>&1 || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y ${pkgs} >/dev/null 2>&1 || return 1
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y ${pkgs} >/dev/null 2>&1 || return 1
    elif command -v yum >/dev/null 2>&1; then
        yum install -y ${pkgs} >/dev/null 2>&1 || return 1
    elif command -v zypper >/dev/null 2>&1; then
        zypper -q install -y ${pkgs} >/dev/null 2>&1 || return 1
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Sy --noconfirm ${pkgs} >/dev/null 2>&1 || return 1
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache ${pkgs} >/dev/null 2>&1 || return 1
    else
        return 1
    fi
}

required_tools=(curl tar awk grep sed)
missing=()
for t in "${required_tools[@]}"; do
    command -v "$t" >/dev/null 2>&1 || missing+=("$t")
done
if ! command -v sha256sum >/dev/null 2>&1; then
    missing+=(coreutils)
fi
# ss for port detection (random port avoids conflicts) — iproute2 package
if ! command -v ss >/dev/null 2>&1; then
    missing+=(iproute2)
fi
if [[ ${#missing[@]} -gt 0 ]]; then
    step "Installing missing dependencies: ${missing[*]}"
    ensure_pkg "${missing[@]}" || warn "Automatic installation failed — you can manually \`apt install ${missing[*]}\` or equivalent command"
fi
for t in curl tar awk grep sed; do
    command -v "$t" >/dev/null 2>&1 || die "Dependency '$t' not available, cannot continue"
done

# ---------- download + verify ----------

resolve_version() {
    if [[ -n "$1" ]]; then
        echo "$1"
        return
    fi
    # Use /releases?per_page=1 instead of /releases/latest: the latter ignores all prereleases,
    # but this repo's CI by default marks each tag as prerelease (until maintainer manually promotes
    # to official release). The former returns the latest entry — regardless of prerelease status.
    # Read entire API response before grep to avoid grep -m1 early exit causing curl SIGPIPE error
    # (curl 23 "Failure writing output to destination") under set -o pipefail.
    local raw v
    raw=$(curl -fsSL "https://api.github.com/repos/${GH_OWNER}/${GH_REPO}/releases?per_page=1" 2>/dev/null || true)
    v=$(printf '%s\n' "$raw" | grep -m1 -E '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
    if [[ -z "$v" ]]; then
        die "Cannot get latest version number (GitHub API rate limit? or repo has no releases)"
    fi
    echo "$v"
}

download_release() {
    # Caller captures tarball path with $(...), all progress output must go to stderr
    local version="$1"
    local pkg="${PKG_PREFIX}-linux-${ARCH}.tar.gz"
    local url="https://github.com/${GH_OWNER}/${GH_REPO}/releases/download/${version}/${pkg}"
    local sum_url="https://github.com/${GH_OWNER}/${GH_REPO}/releases/download/${version}/checksums.txt"
    local dest="/tmp/${PKG_PREFIX}-${version}-${ARCH}.tar.gz"
    local sum_dest="/tmp/${PKG_PREFIX}-${version}-checksums.txt"

    step "Downloading: ${url}" >&2
    if ! curl -fSL --connect-timeout 10 -o "${dest}" "${url}" >&2; then
        rm -f "${dest}"
        die "Download failed — release ${version} may not exist, or GitHub network is unreachable"
    fi

    # SHA256 best-effort: strict check if checksums.txt exists, warn and continue if not.
    if curl -fsSL --connect-timeout 10 -o "${sum_dest}" "${sum_url}" 2>/dev/null && command -v sha256sum >/dev/null 2>&1; then
        step "Verifying SHA256…" >&2
        local expected actual
        expected=$(awk -v want="${pkg}" '$2 == want || $2 == "*"want {print $1; exit}' "${sum_dest}")
        if [[ -z "${expected}" ]]; then
            warn "No entry for ${pkg} in checksums.txt, skipping verification"
        else
            actual=$(sha256sum "${dest}" | awk '{print $1}')
            if [[ "${expected}" != "${actual}" ]]; then
                rm -f "${dest}" "${sum_dest}"
                die "SHA256 mismatch!  expected=${expected}  actual=${actual}"
            fi
            ok "  SHA256 OK: ${actual}" >&2
        fi
        rm -f "${sum_dest}"
    else
        warn "Release does not provide checksums.txt, skipping SHA256 verification" >&2
    fi

    echo "${dest}"
}

# ---------- install ----------

handle_legacy_singbox() {
    # Old install may have leftover sing-box.service (upstream v1.x old topology), stop and clean up
    # binary remnants — same semantics as original install.sh's prepare_services
    if [[ -f /etc/systemd/system/sing-box.service ]]; then
        step "Cleaning up old sing-box.service…"
        systemctl stop sing-box 2>/dev/null || true
        systemctl disable sing-box 2>/dev/null || true
        rm -f /etc/systemd/system/sing-box.service
        rm -f "${INSTALL_DIR}/bin/sing-box" "${INSTALL_DIR}/bin/runSingbox.sh" "${INSTALL_DIR}/bin/signal" 2>/dev/null || true
    fi
}

install_panel() {
    local version="$1"
    local archive="$2"

    if ${existing_install}; then
        step "Stopping old service"
        systemctl stop "${SERVICE_NAME}" 2>/dev/null || true
    fi

    handle_legacy_singbox

    # Extract to temp directory first, then cp — this way db/ won't be overwritten by release package
    local extract_dir="/tmp/${CMD_NAME}-extract"
    rm -rf "${extract_dir}"
    mkdir -p "${extract_dir}"
    tar -xzf "${archive}" -C "${extract_dir}/"
    if [[ ! -d "${extract_dir}/${PKG_PREFIX}" ]]; then
        rm -rf "${extract_dir}"
        die "Archive structure is abnormal (missing ${PKG_PREFIX}/ directory)"
    fi

    mkdir -p "${INSTALL_DIR}"

    # Replace binary + scripts + service unit; never touch ${INSTALL_DIR}/db/
    install -m 0755 "${extract_dir}/${PKG_PREFIX}/sui" "${INSTALL_DIR}/sui"
    if [[ -f "${extract_dir}/${PKG_PREFIX}/${CMD_NAME}.sh" ]]; then
        install -m 0755 "${extract_dir}/${PKG_PREFIX}/${CMD_NAME}.sh" "${INSTALL_DIR}/${CMD_NAME}.sh"
        install -m 0755 "${INSTALL_DIR}/${CMD_NAME}.sh" "/usr/bin/${CMD_NAME}"
    fi
    if [[ -d "${extract_dir}/${PKG_PREFIX}/bin" ]]; then
        rm -rf "${INSTALL_DIR}/bin"
        cp -a "${extract_dir}/${PKG_PREFIX}/bin" "${INSTALL_DIR}/bin"
        chmod +x "${INSTALL_DIR}/bin/"* 2>/dev/null || true
    fi
    # GitHub Actions runner defaults to uid 1001; if upstream packaging didn't chown, force fix here to root
    chown -R root:root "${INSTALL_DIR}" 2>/dev/null || true
    mkdir -p "${INSTALL_DIR}/db"
    chmod 700 "${INSTALL_DIR}/db"

    # service file: install if in tarball (common name *.service)
    local svc_src
    svc_src=$(find "${extract_dir}/${PKG_PREFIX}" -maxdepth 1 -name "*.service" | head -n1)
    if [[ -n "${svc_src}" ]]; then
        install -m 0644 "${svc_src}" "${SERVICE_FILE}"
    elif [[ ! -f "${SERVICE_FILE}" ]]; then
        # No service file in tarball and no existing one — create one with hardening options
        # (AUDIT.md H6, detailed explanation in repo nexcore-s-ui.service)
        cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=${CMD_NAME} Service
After=network.target
Wants=network.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}/
ExecStart=${INSTALL_DIR}/sui
Restart=on-failure
RestartSec=10s
NoNewPrivileges=true
ProtectSystem=full
ReadWritePaths=${INSTALL_DIR}
ProtectHome=true
PrivateTmp=true
LockPersonality=true
RestrictRealtime=true
RestrictSUIDSGID=true

[Install]
WantedBy=multi-user.target
EOF
        chmod 644 "${SERVICE_FILE}"
    fi

    rm -rf "${extract_dir}" "${archive}"

    systemctl daemon-reload
    systemctl enable "${SERVICE_NAME}" >/dev/null 2>&1 || true
    systemctl reset-failed "${SERVICE_NAME}" 2>/dev/null || true
}

# ---------- post-install: migrate, seed admin, setting, start ----------

# 24-character base64 alphanumeric, remove special characters to avoid URL escape / shell quoting pitfalls.
# /dev/urandom is stronger than $RANDOM (latter is 16-bit entropy, not enough for long slug).
random_slug() {
    local len="${1:-16}"
    head -c 64 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c "$len"
}

random_credential() {
    head -c 12 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c 12
}

# random_free_port finds an unused port between 10000-60000. Max 50 retries
# (theoretically conflict rate near 0, but if ephemeral port pool mostly occupied, keeps escape hatch).
# port-in-use detection prefers ss, fallback to /proc/net/{tcp,tcp6} (pure bash backup).
random_free_port() {
    local p tries
    for tries in $(seq 1 50); do
        # $RANDOM is 0-32767 (15-bit), combine once to get 30-bit sufficient for 10000-60000 range
        p=$(( ( (RANDOM << 15) | RANDOM ) % 50000 + 10000 ))
        if command -v ss >/dev/null 2>&1; then
            if ! ss -tlnH 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${p}\$"; then
                echo "$p"; return
            fi
        else
            # Pure bash fallback: read /proc/net/tcp{,6} second column hex port
            local hex_port
            hex_port=$(printf '%04X' "$p")
            if ! grep -qE "[: ]${hex_port} " /proc/net/tcp /proc/net/tcp6 2>/dev/null; then
                echo "$p"; return
            fi
        fi
    done
    # 50 retries all failed — abnormal environment, fallback to fixed 3095 and let sui report conflict
    warn "50 random attempts found no free port, falling back to 3095"
    echo "3095"
}

# apply_initial_settings determines final port/path values for first install, writes to DB.
# Must be called before systemctl start (otherwise sui process and we compete for sqlite lock).
INITIAL_PORT=""
INITIAL_PATH=""
apply_initial_settings() {
    local port="${PANEL_PORT}"
    local path="${PANEL_PATH}"

    if [[ "${USE_FIXED_DEFAULT}" = "1" ]]; then
        # --fixed gives "ops who like old address" a fallback, skips all randomization
        port="${port:-3095}"
        path="${path:-/app/}"
    else
        # port: CLI/ENV > random
        if [[ -z "${port}" ]]; then
            port="$(random_free_port)"
            step "Randomly assigned panel port: ${cyan}${port}${plain}"
        fi
        # path: CLI/ENV > secure-entry custom > secure-entry random long > default random short
        if [[ -z "${path}" ]]; then
            local slug
            if [[ "${SECURE_ENTRY}" = "1" && -n "${SECURE_ENTRY_PATH}" ]]; then
                slug="${SECURE_ENTRY_PATH}"
            elif [[ "${SECURE_ENTRY}" = "1" ]]; then
                slug="$(random_slug 32)"
                step "Secure entry enabled (${cyan}--secure-entry${plain}, 32-character slug)"
            else
                slug="$(random_slug 16)"
                step "Randomly assigned panel entry (16-character slug)"
            fi
            # Clear leading/trailing /, then add back, ensure /xxx/ format
            slug="${slug##/}"
            slug="${slug%%/}"
            path="/${slug}/"
        else
            # User provided path, ensure leading and trailing / (sui setting requires strict format)
            [[ "${path}" != /* ]] && path="/${path}"
            [[ "${path}" != */ ]] && path="${path}/"
        fi
    fi

    # Write to DB (panel not started, won't block on lock). Failure doesn't die — user can adjust later.
    if ! "${INSTALL_DIR}/sui" setting -port "${port}" -path "${path}" >/dev/null 2>&1; then
        warn "Failed to write port/path to settings — after install, manual adjustment via: ${cyan}${CMD_NAME}${plain} menu"
    fi
    INITIAL_PORT="${port}"
    INITIAL_PATH="${path}"
}

setup_first_run() {
    # migrate is idempotent, runs on both first install/upgrade
    step "Database migration…"
    "${INSTALL_DIR}/sui" migrate || warn "migrate reported error (may be normal for fresh empty db, can ignore)"

    if [[ -f "${DB_PATH}" ]] && "${INSTALL_DIR}/sui" admin -show 2>/dev/null | grep -q '^[[:space:]]*Username:[[:space:]]*[^[:space:]]'; then
        # Admin exists → upgrade semantics, don't touch credentials
        FRESH_USER=""
        FRESH_PASS=""
        return
    fi

    FRESH_USER="admin_$(random_credential | tr 'A-Z' 'a-z' | head -c 6)"
    FRESH_PASS="$(random_credential)"
    step "Creating initial admin credentials (randomly generated)"
    # ⚠️ Cannot redirect stderr — failure must show detailed error (otherwise user stuck,
    # v1.7.12+ bcrypt calculation + DB AutoMigrate on slow machines may hit timeout).
    # stdout removed because success doesn't need intermediate status (password shown together later).
    if ! "${INSTALL_DIR}/sui" admin -username "${FRESH_USER}" -password "${FRESH_PASS}" >/dev/null; then
        warn "Failed to write admin credentials (see stderr above for details)"
        warn "Can manually reset: ${cyan}${INSTALL_DIR}/sui admin -reset${plain} (outputs new plaintext password)"
        FRESH_USER=""
        FRESH_PASS=""
    fi
}

wait_for_active() {
    local max="${1:-30}"
    for i in $(seq 1 "${max}"); do
        if systemctl is-active --quiet "${SERVICE_NAME}"; then
            return 0
        fi
        sleep 1
    done
    return 1
}

show_credentials() {
    echo
    echo -e "${green}═════════════════════════════════════════════${plain}"
    echo -e "${green}  ${CMD_NAME} deployed${plain}"
    echo -e "${green}═════════════════════════════════════════════${plain}"

    "${INSTALL_DIR}/sui" setting -show 2>/dev/null || \
        warn "setting -show failed — try: ${cyan}journalctl -u ${SERVICE_NAME} -n 80${plain}"

    echo
    echo -e "${green}Access address:${plain}"
    "${INSTALL_DIR}/sui" uri 2>/dev/null || warn "Failed to get URI — check service status"

    if [[ -n "${FRESH_USER}" && -n "${FRESH_PASS}" ]]; then
        echo
        echo -e "${yellow}First-install plaintext credentials (★ record immediately, later only reset via ${CMD_NAME} menu):${plain}"
        echo -e "  Username: ${green}${FRESH_USER}${plain}"
        echo -e "  Password: ${green}${FRESH_PASS}${plain}"
    else
        echo
        echo -e "${yellow}Existing admin credentials preserved${plain} (upgrade/reinstall semantics, no new password generated)"
        echo -e "  View current account: ${cyan}${INSTALL_DIR}/sui admin -show${plain}"
    fi

    if [[ -n "${INITIAL_PORT}" || -n "${INITIAL_PATH}" ]]; then
        echo
        echo -e "${yellow}First-install panel config (★ port / path randomly assigned, must record):${plain}"
        [[ -n "${INITIAL_PORT}" ]] && echo -e "  Port:   ${green}${INITIAL_PORT}${plain}"
        [[ -n "${INITIAL_PATH}" ]] && echo -e "  Entry:  ${green}${INITIAL_PATH}${plain}"
        if [[ "${SECURE_ENTRY}" = "1" ]]; then
            echo -e "  ${cyan}Secure entry enabled (--secure-entry): if path lost, only check backend via ${CMD_NAME} setting -show${plain}"
        fi
    fi

    echo
    echo -e "${green}Management commands:${plain}"
    echo "  ${CMD_NAME}                       Interactive menu"
    echo "  systemctl status ${SERVICE_NAME}  Service status"
    echo "  journalctl -u ${SERVICE_NAME} -f  Live logs"
    echo "  ${CMD_NAME} setting -show         Query current port / path / domain / SSL"
    echo
}

# ---------- main ----------

echo -e "${green}nexcore-s-ui · install${plain}"
VERSION="$(resolve_version "${TARGET_VERSION}")"
echo -e "${green}Version:${plain} ${VERSION}"

ARCHIVE="$(download_release "${VERSION}")"
install_panel "${VERSION}" "${ARCHIVE}"

# admin / migrate / setting all must be called before systemctl start — sui CLI and panel
# process share same sqlite, calling admin / setting after start will block on db lock
setup_first_run
apply_initial_settings

# Master control auto-deploy needs token in DB when panel starts — apiv1
# loads tokens table once during init into memory cache, runtime only trusts cache.
# So token must be generated before systemctl restart. Skip if no REPORT_URL.
INSTALLER_TOKEN=""
if [[ -n "${REPORT_URL_RAW}" && -n "${REPORT_KEY_RAW}" ]]; then
    step "Generating admin scope API token for master control…"
    INSTALLER_TOKEN="$("${INSTALL_DIR}/sui" token -add -desc "installer-bootstrap" 2>/dev/null | tail -1)"
    if [[ -z "${INSTALLER_TOKEN}" ]]; then
        warn "API token generation failed — api.token field in webhook callback will be empty"
    fi
fi

step "Starting service"
systemctl restart "${SERVICE_NAME}"

step "Waiting for systemd service to activate (max 30s)…"
if ! wait_for_active 30; then
    err "Service did not enter active state within 30s. Recent logs:"
    journalctl -u "${SERVICE_NAME}" -n 60 --no-pager || true
    die "First startup failed — after fixing, run \`systemctl restart ${SERVICE_NAME}\` or rerun this script"
fi
ok "Service activated"

show_credentials

# REPORT_KEY passed via CLI is unsafe (goes in /proc/<pid>/cmdline → ps can see),
# arg-parse stage doesn't have warn() yet, warning issued here.
# Still accepts fallback, just reminds operator "don't do this next time".
if [[ "${REPORT_KEY_VIA_CLI}" = "1" ]]; then
    warn "--report-key= passed via command line gets written to /proc/<pid>/cmdline, ${red}KEY from this task already exposed to other users on this machine${plain}"
    warn "Next time, use ${cyan}REPORT_KEY=xxx bash <(curl ...)${plain} ENV form instead"
fi

# Master control auto-deploy — POST newly installed panel URL / port / password / API token
# to webhook with HMAC signature. Failure warns not dies, credentials still in terminal + journal,
# operator can add manually. See cmd/report.go top comment for detailed security model.
if [[ -n "${REPORT_URL_RAW}" ]]; then
    if [[ -z "${REPORT_KEY_RAW}" ]]; then
        warn "Provided ${cyan}--report-url${plain} but no ${cyan}REPORT_KEY${plain} — refusing to POST plaintext credentials without HMAC signature"
        warn "Correct usage: ${cyan}REPORT_KEY=secret bash <(curl ... install.sh) --report-url=https://...${plain}"
    else
        echo
        step "Pushing install info to callback address (HMAC-SHA256 signed)…"

        _allow_http_flag=""
        [[ -n "${REPORT_ALLOW_HTTP}" ]] && _allow_http_flag="-allow-http"

        # Call binary subcommand for actual POST — let Go calculate HMAC, build payload in one go,
        #   more reliable than bash + openssl concatenation. FRESH_PASS / token passed via ENV,
        #   `KEY=val cmd` syntax only affects that one command, doesn't pollute shell environment.
        # token pre-generated before systemctl restart (see above), ensures panel's memory cache
        #   has this token when master receives it, can use immediately.
        if REPORT_KEY="${REPORT_KEY_RAW}" \
           NEXCORE_REPORT_PASSWORD="${FRESH_PASS}" \
           NEXCORE_REPORT_API_TOKEN="${INSTALLER_TOKEN}" \
           "${INSTALL_DIR}/sui" report -url "${REPORT_URL_RAW}" ${_allow_http_flag}; then
            ok "Credentials received by callback address"
        else
            warn "Callback POST failed — install itself succeeded, credentials still in terminal / journal: ${cyan}journalctl -u ${SERVICE_NAME} -n 80${plain}"
            warn "Or query locally: ${cyan}${INSTALL_DIR}/sui admin -show${plain}"
        fi
        unset _allow_http_flag
    fi
fi
