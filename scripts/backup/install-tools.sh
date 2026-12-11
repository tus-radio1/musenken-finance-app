#!/usr/bin/env bash
# Install the tools the backup scripts need: age (from the distribution) and a
# pinned rclone release. Intended for GitHub-hosted Ubuntu runners; it also runs
# locally as long as `age` is already installed (apt needs root).
#
# Usage: install-tools.sh
# Environment (all optional):
#   BACKUP_TOOLS_DIR   install root; rclone goes to $BACKUP_TOOLS_DIR/bin
#                      (default: $RUNNER_TEMP/backup-tools, else $TMPDIR/backup-tools)
#   GITHUB_PATH        when set, the bin directory is appended to it so later
#                      steps find rclone
#
# rclone is verified against a SHA256 pinned below. The values come from the
# official SHA256SUMS of the release
# (https://github.com/rclone/rclone/releases/download/v1.76.1/SHA256SUMS).
# To upgrade: change RCLONE_VERSION and both hashes together.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

RCLONE_VERSION="v1.76.1"
RCLONE_SHA256_LINUX_AMD64="76e009a1d5d9325eeec3f9e0f6140c48f7b06a8cc66cec4d8ce8f1024ffa6c31"
RCLONE_SHA256_LINUX_ARM64="3eef4b7ed3f71f9d8c37ab63939caafb35f61441819bb91c53b4ce5c1181c698"
DOWNLOAD_TIMEOUT_SECONDS=120
RETRY_SLEEP_SECONDS="${BACKUP_RETRY_SLEEP_SECONDS:-15}"

TOOLS_DIR="${BACKUP_TOOLS_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/backup-tools}"
BIN_DIR="$TOOLS_DIR/bin"

# retry_once <label> <command...>: one more attempt after a short pause. apt
# mirrors and release downloads fail transiently on runners.
retry_once() {
  local label="$1"
  shift
  if run_quiet "$label" "$@"; then
    return 0
  fi
  backup_log "$label failed; retrying once in ${RETRY_SLEEP_SECONDS}s"
  sleep "$RETRY_SLEEP_SECONDS"
  run_quiet "$label (retry)" "$@"
}

install_age() {
  if command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1; then
    backup_log "age: already installed"
    return 0
  fi
  local sudo_cmd=()
  if [ "$(id -u)" -ne 0 ]; then
    sudo_cmd=(sudo -n)
  fi
  retry_once "apt-get update" "${sudo_cmd[@]}" apt-get update -qq
  retry_once "apt-get install age" "${sudo_cmd[@]}" apt-get install -y -qq age
}

rclone_asset_and_hash() {
  case "$(uname -m)" in
    x86_64) echo "linux-amd64 $RCLONE_SHA256_LINUX_AMD64" ;;
    aarch64 | arm64) echo "linux-arm64 $RCLONE_SHA256_LINUX_ARM64" ;;
    *) backup_fail "unsupported CPU architecture for the pinned rclone" ;;
  esac
}

# download_and_verify <url> <dest> <sha256>
download_and_verify() {
  local url="$1" dest="$2" sha256="$3"
  rm -f -- "$dest"
  curl -fsSL --max-time "$DOWNLOAD_TIMEOUT_SECONDS" -o "$dest" "$url" || return 1
  printf '%s  %s\n' "$sha256" "$dest" | sha256sum -c --status -
}

install_rclone() {
  # The shortcut trusts the version string only, not the binary's hash. Do not
  # combine it with actions/cache (a poisoned cache would be accepted); on a
  # fresh runner it never applies.
  if [ -x "$BIN_DIR/rclone" ]; then
    local installed
    installed="$("$BIN_DIR/rclone" version 2>/dev/null | head -n 1 || true)"
    if [ "$installed" = "rclone $RCLONE_VERSION" ]; then
      backup_log "rclone $RCLONE_VERSION: already installed"
      return 0
    fi
  fi
  local asset sha256
  read -r asset sha256 < <(rclone_asset_and_hash)
  local url="https://github.com/rclone/rclone/releases/download/$RCLONE_VERSION/rclone-$RCLONE_VERSION-$asset.zip"
  local work
  work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/rclone-install.XXXXXX")"
  backup_register_cleanup "$work"

  retry_once "download rclone $RCLONE_VERSION (sha256 verified)" \
    download_and_verify "$url" "$work/rclone.zip" "$sha256"
  mkdir -p "$BIN_DIR"
  run_quiet "unpack rclone" unzip -j -o "$work/rclone.zip" "rclone-$RCLONE_VERSION-$asset/rclone" -d "$BIN_DIR"
  chmod 755 "$BIN_DIR/rclone"
}

backup_require_commands curl unzip sha256sum
install_age
install_rclone

if [ -n "${GITHUB_PATH:-}" ]; then
  printf '%s\n' "$BIN_DIR" >>"$GITHUB_PATH"
fi

# The versions are public and safe to print.
PATH="$BIN_DIR:$PATH"
backup_log "$("$BIN_DIR/rclone" version | head -n 1)"
backup_log "age $(age --version)"
