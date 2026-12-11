#!/usr/bin/env bash
# Shared helpers for the backup scripts. Source it; do not execute it.
#
# Log discipline (Issue #75, risk R1): GitHub Actions logs of this public
# repository are world-readable, and the tools the backup drives (supabase,
# rclone, age) can print decrypted object names or connection details when they
# fail. So every child process writes stdout and stderr to a private file, and
# the public output is limited to fixed messages, counts and exit codes. The
# private files are never printed, not even on failure.
#
# Never enable shell tracing or a debug-logging flag in the backup scripts.

BACKUP_LOG_SEQ=0
BACKUP_CLEANUP_PATHS=()

# Print a fixed, non-sensitive message. Callers must never pass data derived
# from dumps, object names or secrets.
backup_log() {
  printf '%s\n' "$*"
}

backup_fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# Remember a path that is removed when the script exits.
backup_register_cleanup() {
  BACKUP_CLEANUP_PATHS+=("$1")
}

backup_cleanup() {
  local path
  for path in "${BACKUP_CLEANUP_PATHS[@]+"${BACKUP_CLEANUP_PATHS[@]}"}"; do
    rm -rf -- "$path"
  done
}
trap backup_cleanup EXIT

# Make sure BACKUP_PRIVATE_DIR exists and is private (mode 700). A caller may
# pass its own directory to share one across steps; otherwise a fresh one is
# created under $RUNNER_TEMP (CI) or $TMPDIR (local) and removed on exit.
backup_init_private_dir() {
  if [ -n "${BACKUP_PRIVATE_DIR:-}" ]; then
    mkdir -p -- "$BACKUP_PRIVATE_DIR"
  else
    BACKUP_PRIVATE_DIR="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/backup-private.XXXXXX")"
    backup_register_cleanup "$BACKUP_PRIVATE_DIR"
  fi
  chmod 700 -- "$BACKUP_PRIVATE_DIR"
  export BACKUP_PRIVATE_DIR
}

# Log file name: script name, process id and sequence number, so scripts that
# share one BACKUP_PRIVATE_DIR never overwrite each other's logs.
_backup_log_path() {
  printf '%s/%s-%s-%03d.log' "$BACKUP_PRIVATE_DIR" "$(basename "${0:-script}" .sh)" "$$" "$BACKUP_LOG_SEQ"
}

# run_quiet <label> <command> [args...]
#
# Runs the command with stdin closed and stdout/stderr redirected to a private
# log file. Prints only "[label] ok" or "[label] failed (exit N)" and returns
# the command's exit status. The label must be a fixed string.
run_quiet() {
  local label="$1"
  shift
  backup_init_private_dir
  BACKUP_LOG_SEQ=$((BACKUP_LOG_SEQ + 1))
  local log_file
  log_file="$(_backup_log_path)"
  _backup_run_into "$label" "$log_file" "$log_file" "$@"
}

# run_quiet_to <label> <stdout-file> <command> [args...]
#
# Like run_quiet, but the command's stdout goes to <stdout-file> (for commands
# whose output is the product, e.g. `rclone lsf`); stderr still goes to the
# private log. <stdout-file> must be inside the private directory.
run_quiet_to() {
  local label="$1" stdout_file="$2"
  shift 2
  backup_init_private_dir
  BACKUP_LOG_SEQ=$((BACKUP_LOG_SEQ + 1))
  local log_file
  log_file="$(_backup_log_path)"
  _backup_run_into "$label" "$stdout_file" "$log_file" "$@"
}

_backup_run_into() {
  local label="$1" stdout_file="$2" stderr_file="$3"
  shift 3
  local status=0
  if [ "$stdout_file" = "$stderr_file" ]; then
    "$@" </dev/null >"$stdout_file" 2>&1 || status=$?
  else
    "$@" </dev/null >"$stdout_file" 2>"$stderr_file" || status=$?
  fi
  if [ "$status" -eq 0 ]; then
    backup_log "[$label] ok"
  elif [ "$status" = "${BACKUP_ACCEPT_EXIT:-}" ]; then
    # The caller expects this exit code (e.g. rclone's "directory not found").
    backup_log "[$label] ok (exit $status, accepted)"
  else
    backup_log "[$label] failed (exit $status)"
  fi
  return "$status"
}

# Fail with the names (never the values) of unset or empty variables.
backup_require_env() {
  local name missing=()
  for name in "$@"; do
    if [ -z "${!name:-}" ]; then
      missing+=("$name")
    fi
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    backup_fail "required environment variables are not set: ${missing[*]}"
  fi
}

# The age recipient is public, but validate its shape so a typo fails early and
# a value starting with "-" can never be read as an option.
backup_require_age_recipient() {
  backup_require_env BACKUP_AGE_RECIPIENT
  if ! [[ "$BACKUP_AGE_RECIPIENT" =~ ^age1[a-z0-9]+$ ]]; then
    backup_fail "BACKUP_AGE_RECIPIENT is not an age public key (age1...)"
  fi
}

backup_require_commands() {
  local name missing=()
  for name in "$@"; do
    if ! command -v "$name" >/dev/null 2>&1; then
      missing+=("$name")
    fi
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    backup_fail "required commands are not installed: ${missing[*]}"
  fi
}
