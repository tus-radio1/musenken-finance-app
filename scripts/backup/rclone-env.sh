#!/usr/bin/env bash
# Build the rclone remotes from environment variables only. Source it, then call
# `backup_configure_rclone`; do not execute it. No rclone config file is ever
# written or read (RCLONE_CONFIG points at /dev/null), so nothing secret lands
# on disk and a developer's own ~/.config/rclone is never picked up.
#
# Remotes defined:
#   SUPA      Supabase Storage over its S3 protocol (source, read only here)
#   RECEIPTS  rclone crypt over <destination>/receipts (names and contents
#             encrypted)
#   DBDUMPS   <destination>/db, plain: the dumps are already age-encrypted
#   B2        the Backblaze B2 backend (only when no local destination is set)
#
# Required environment (names only; values are never printed):
#   BACKUP_S3_ENDPOINT, BACKUP_S3_REGION
#   BACKUP_S3_ACCESS_KEY_ID, BACKUP_S3_SECRET_ACCESS_KEY
#   BACKUP_RCLONE_CRYPT_PASSWORD, BACKUP_RCLONE_CRYPT_PASSWORD2
#       both in the *obscured* form printed by `rclone obscure`
# Destination, one of:
#   BACKUP_B2_KEY_ID, BACKUP_B2_APPLICATION_KEY, BACKUP_B2_BUCKET
#   BACKUP_DEST_LOCAL_DIR   a local directory instead of B2 (CI smoke test and
#                           restore rehearsals; no B2 variables needed)
# Optional:
#   BACKUP_S3_BUCKET        source bucket (default: receipts)
#
# Safety: the backup only ever uses `rclone copy` (`--ignore-existing` for
# receipts, `--immutable` for the run directory), `rclone lsf` and
# `rclone check`; deletion and `sync` are not used anywhere (the CI key has no
# deleteFiles capability either, and no readFiles: never copy a single file to
# B2, which HEADs the destination object).

BACKUP_DEFAULT_S3_BUCKET="receipts"

backup_configure_rclone() {
  backup_require_env \
    BACKUP_S3_ENDPOINT BACKUP_S3_REGION \
    BACKUP_S3_ACCESS_KEY_ID BACKUP_S3_SECRET_ACCESS_KEY \
    BACKUP_RCLONE_CRYPT_PASSWORD BACKUP_RCLONE_CRYPT_PASSWORD2

  local receipts_base db_base
  if [ -n "${BACKUP_DEST_LOCAL_DIR:-}" ]; then
    receipts_base="$BACKUP_DEST_LOCAL_DIR/receipts"
    db_base="$BACKUP_DEST_LOCAL_DIR/db"
  else
    backup_require_env BACKUP_B2_KEY_ID BACKUP_B2_APPLICATION_KEY BACKUP_B2_BUCKET
    # shellcheck disable=SC2153  # BACKUP_B2_BUCKET is a deliberate name, required just above
    receipts_base="B2:$BACKUP_B2_BUCKET/receipts"
    db_base="B2:$BACKUP_B2_BUCKET/db"
    export RCLONE_CONFIG_B2_TYPE="b2"
    export RCLONE_CONFIG_B2_ACCOUNT="$BACKUP_B2_KEY_ID"
    export RCLONE_CONFIG_B2_KEY="$BACKUP_B2_APPLICATION_KEY"
    # The CI key is bucket-restricted and cannot create buckets.
    export RCLONE_CONFIG_B2_NO_CHECK_BUCKET="true"
  fi

  export BACKUP_S3_BUCKET="${BACKUP_S3_BUCKET:-$BACKUP_DEFAULT_S3_BUCKET}"

  export RCLONE_CONFIG="/dev/null"
  export RCLONE_STATS="0"

  export RCLONE_CONFIG_SUPA_TYPE="s3"
  export RCLONE_CONFIG_SUPA_PROVIDER="Other"
  export RCLONE_CONFIG_SUPA_ENV_AUTH="false"
  export RCLONE_CONFIG_SUPA_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY_ID"
  export RCLONE_CONFIG_SUPA_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_ACCESS_KEY"
  export RCLONE_CONFIG_SUPA_ENDPOINT="$BACKUP_S3_ENDPOINT"
  export RCLONE_CONFIG_SUPA_REGION="$BACKUP_S3_REGION"
  export RCLONE_CONFIG_SUPA_FORCE_PATH_STYLE="true"
  # Supabase documents a paging error with the S3 list v1 API and rclone.
  export RCLONE_CONFIG_SUPA_LIST_VERSION="2"

  export RCLONE_CONFIG_RECEIPTS_TYPE="crypt"
  export RCLONE_CONFIG_RECEIPTS_REMOTE="$receipts_base"
  # A name that cannot be decrypted (rotated or wrong passphrase, a placeholder
  # made in the B2 web UI) must fail the run. Without this rclone skips such
  # names, re-uploads everything under the new key and still reports missing=0.
  export RCLONE_CONFIG_RECEIPTS_STRICT_NAMES="true"
  export RCLONE_CONFIG_RECEIPTS_FILENAME_ENCRYPTION="standard"
  export RCLONE_CONFIG_RECEIPTS_DIRECTORY_NAME_ENCRYPTION="true"
  export RCLONE_CONFIG_RECEIPTS_PASSWORD="$BACKUP_RCLONE_CRYPT_PASSWORD"
  export RCLONE_CONFIG_RECEIPTS_PASSWORD2="$BACKUP_RCLONE_CRYPT_PASSWORD2"

  export RCLONE_CONFIG_DBDUMPS_TYPE="alias"
  export RCLONE_CONFIG_DBDUMPS_REMOTE="$db_base"
}
