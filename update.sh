#!/bin/bash
# nexcore-s-ui · update
#
# Usage:
#   bash <(curl -Ls https://raw.githubusercontent.com/DoBestone/nexcore-s-ui/main/update.sh)
#   bash <(curl -Ls https://raw.githubusercontent.com/DoBestone/nexcore-s-ui/main/update.sh) v1.0.0
#
# Differences from install.sh:
#   - Does not reinstall system dependencies
#   - ${INSTALL_DIR}/db/ is never touched (database completely preserved)
#   - .service file is refreshed if changed in release + backup old version to .bak.<timestamp>
#   - Only: download tarball → stop → replace sui + ${CMD_NAME}.sh + bin/ → refresh unit (if changed) → migrate → start
#
# Completely independent from upstream alireza0/s-ui, can coexist on same machine (see install.sh header comments).
#
# Overridable environment variables:
#   GH_OWNER  GH_REPO  INSTALL_DIR  PKG_PREFIX  CMD_NAME  SERVICE_NAME

set -eo pipefail

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

CMD_NAME="${CMD_NAME:-nexcore-s-ui}"
SERVICE_NAME="${SERVICE_NAME:-${CMD_NAME}}"
GH_OWNER="${GH_OWNER:-DoBestone}"
GH_REPO="${GH_REPO:-nexcore-s-ui}"
INSTALL_DIR="${INSTALL_DIR:-/usr/local/${CMD_NAME}}"
PKG_PREFIX="${PKG_PREFIX:-nexcore-s-ui}"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"

# ---------- preflight ----------

[[ $EUID -ne 0 ]] && {
    echo -e "${red}Must run this script as root${plain}" >&2
    exit 1
}

if [[ ! -f "${SERVICE_FILE}" ]] || [[ ! -x "${INSTALL_DIR}/sui" ]]; then
    echo -e "${red}${CMD_NAME} is not installed or installation is incomplete. Please run install.sh first${plain}" >&2
    exit 1
fi

if ! command -v systemctl >/dev/null 2>&1; then
    echo -e "${red}This system does not have systemd${plain}" >&2
    exit 1
fi

case $(uname -m) in
    x86_64|x64|amd64)            ARCH=amd64 ;;
    i*86|x86)                    ARCH=386 ;;
    aarch64|arm64|armv8*|armv8)  ARCH=arm64 ;;
    armv7l|armv7*|armv7|arm)     ARCH=armv7 ;;
    armv6*|armv6)                ARCH=armv6 ;;
    armv5*|armv5)                ARCH=armv5 ;;
    s390x)                       ARCH=s390x ;;
    *) echo -e "${red}Unsupported CPU architecture: $(uname -m)${plain}" >&2; exit 1 ;;
esac

# ---------- resolve target version ----------

TARGET="${1:-}"
if [[ -z "${TARGET}" ]]; then
    echo -e "${green}Querying latest version…${plain}"
    # /releases?per_page=1 gets latest entry (includes prerelease); /releases/latest skips
    # prerelease, which is unsuitable for this repo's default release policy.
    # Read complete API response first then grep — avoid grep -m1 early exit causing curl
    # to receive SIGPIPE, which under set -o pipefail causes entire pipeline to fail
    # with curl 23 "Failure writing".
    RAW=$(curl -fsSL "https://api.github.com/repos/${GH_OWNER}/${GH_REPO}/releases?per_page=1" 2>/dev/null || true)
    TARGET=$(printf '%s\n' "$RAW" | grep -m1 -E '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
    if [[ -z "${TARGET}" ]]; then
        echo -e "${red}Cannot get latest version (GitHub API rate limited? or repository has no release yet)${plain}" >&2
        exit 1
    fi
fi

# get-current-version helper — similarly avoid head -n1 triggering SIGPIPE killing sui.
# Let pipefail fail entire pipeline, causing || echo unknown to append "unknown" to variable.
get_sui_version() {
    local out
    out=$("${INSTALL_DIR}/sui" -v 2>/dev/null || true)
    printf '%s\n' "$out" | head -n1 | awk '{print $NF}'
}
CURRENT=$(get_sui_version)
[[ -z "${CURRENT}" ]] && CURRENT="unknown"
echo -e "${green}Current:${plain} ${CURRENT}  ${green}Target:${plain} ${TARGET}  ${green}Architecture:${plain} ${ARCH}"

if [[ "${TARGET}" == "${CURRENT}" || "${TARGET}" == "v${CURRENT}" ]]; then
    echo -e "${yellow}Already at ${CURRENT}, no update needed (for forced reinstall use: ${CMD_NAME} update force / install.sh --force)${plain}"
    exit 0
fi

# ---------- download + verify ----------

PKG_NAME="${PKG_PREFIX}-linux-${ARCH}.tar.gz"
URL="https://github.com/${GH_OWNER}/${GH_REPO}/releases/download/${TARGET}/${PKG_NAME}"
SUM_URL="https://github.com/${GH_OWNER}/${GH_REPO}/releases/download/${TARGET}/checksums.txt"
TMP=$(mktemp -d -t nexcore-s-ui-update.XXXXXX)
trap 'rm -rf "${TMP}"' EXIT

echo -e "${green}Downloading:${plain} ${URL}"
if ! curl -fSL --connect-timeout 10 -o "${TMP}/pkg.tar.gz" "${URL}"; then
    echo -e "${red}Download failed, please check if release ${TARGET} exists${plain}" >&2
    exit 1
fi

# checksums.txt is optional — upstream alireza0/s-ui doesn't include, this repo's release should.
if curl -fsSL --connect-timeout 10 -o "${TMP}/checksums.txt" "${SUM_URL}" 2>/dev/null && command -v sha256sum >/dev/null 2>&1; then
    echo -e "${green}Verifying SHA256…${plain}"
    EXPECTED=$(awk -v want="${PKG_NAME}" '$2 == want || $2 == "*"want {print $1; exit}' "${TMP}/checksums.txt")
    if [[ -z "${EXPECTED}" ]]; then
        echo -e "${yellow}!${plain} No entry for ${PKG_NAME} in checksums.txt, skipping verification" >&2
    else
        ACTUAL=$(sha256sum "${TMP}/pkg.tar.gz" | awk '{print $1}')
        if [[ "${EXPECTED}" != "${ACTUAL}" ]]; then
            echo -e "${red}SHA256 mismatch!${plain}" >&2
            echo -e "${red}  expected: ${EXPECTED}${plain}" >&2
            echo -e "${red}  actual:   ${ACTUAL}${plain}" >&2
            exit 1
        fi
        echo -e "${green}  SHA256 OK: ${ACTUAL}${plain}"
    fi
else
    echo -e "${yellow}!${plain} Release did not provide checksums.txt, skipping SHA256 verification" >&2
fi

# ---------- extract + sanity ----------

tar -xzf "${TMP}/pkg.tar.gz" -C "${TMP}/"
[[ -d "${TMP}/${PKG_PREFIX}" ]]                      || { echo -e "${red}Abnormal archive structure, missing ${PKG_PREFIX}/ directory${plain}" >&2; exit 1; }
[[ -f "${TMP}/${PKG_PREFIX}/sui" ]]                  || { echo -e "${red}Archive missing binary sui${plain}" >&2; exit 1; }

# ---------- swap files ----------

echo -e "${green}Stopping service…${plain}"
systemctl stop "${SERVICE_NAME}" 2>/dev/null || true

echo -e "${green}Replacing binary + scripts…${plain}"
install -m 0755 "${TMP}/${PKG_PREFIX}/sui" "${INSTALL_DIR}/sui"
if [[ -f "${TMP}/${PKG_PREFIX}/${CMD_NAME}.sh" ]]; then
    install -m 0755 "${TMP}/${PKG_PREFIX}/${CMD_NAME}.sh" "${INSTALL_DIR}/${CMD_NAME}.sh"
    install -m 0755 "${INSTALL_DIR}/${CMD_NAME}.sh"       "/usr/bin/${CMD_NAME}"
fi

if [[ -d "${TMP}/${PKG_PREFIX}/bin" ]]; then
    rm -rf "${INSTALL_DIR}/bin"
    cp -a "${TMP}/${PKG_PREFIX}/bin" "${INSTALL_DIR}/bin"
    chown -R root:root "${INSTALL_DIR}" 2>/dev/null || true
    chmod +x "${INSTALL_DIR}/bin/"* 2>/dev/null || true
fi

# Refresh systemd unit if release tarball ships a newer one. We only touch parent
# unit; .service.d/*.conf drop-in is never touched (that is operator's customization).
NEW_UNIT=""
for f in "${TMP}/${PKG_PREFIX}"/*.service; do
    [[ -f "$f" ]] && NEW_UNIT="$f" && break
done
if [[ -n "${NEW_UNIT}" ]] && ! diff -q "${NEW_UNIT}" "${SERVICE_FILE}" >/dev/null 2>&1; then
    echo -e "${green}Updating systemd unit (backing up old version to ${SERVICE_FILE}.bak)…${plain}"
    cp -a "${SERVICE_FILE}" "${SERVICE_FILE}.bak.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    install -m 0644 "${NEW_UNIT}" "${SERVICE_FILE}"
    systemctl daemon-reload
    systemctl reset-failed "${SERVICE_NAME}" 2>/dev/null || true
fi

# ---------- migrate (cross-version schema evolution) ----------

echo -e "${green}Database migration…${plain}"
"${INSTALL_DIR}/sui" migrate || echo -e "${yellow}!${plain} migrate error (can be ignored if no schema changes)" >&2

# ---------- start ----------

echo -e "${green}Starting service…${plain}"
systemctl start "${SERVICE_NAME}"

for i in $(seq 1 30); do
    systemctl is-active --quiet "${SERVICE_NAME}" && break
    sleep 1
done
if ! systemctl is-active --quiet "${SERVICE_NAME}"; then
    echo -e "${red}Service not activated within 30s, recent logs:${plain}" >&2
    journalctl -u "${SERVICE_NAME}" -n 60 --no-pager || true
    exit 1
fi

NEW=$(get_sui_version)
[[ -z "${NEW}" ]] && NEW="unknown"
echo
echo -e "${green}═════════════════════════════════════════════${plain}"
echo -e "${green}  Upgrade complete: ${CURRENT} → ${NEW}${plain}"
echo -e "${green}═════════════════════════════════════════════${plain}"
systemctl status "${SERVICE_NAME}" --no-pager --lines=0 | head -8 || true
