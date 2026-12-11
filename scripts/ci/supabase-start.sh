#!/usr/bin/env bash
# Start the local Supabase stack on a CI runner, tolerating the port race where
# something grabs 54322 (or a neighbour) before Docker binds it.
#
# Ubuntu runners hand out ephemeral ports from 32768-60999, which contains the
# Supabase ports 54320-54329. An outbound connection (typically an image pull)
# can take one of them first. Reserving the range keeps new allocations away
# from it; the retry covers a socket that already holds a port.
set -euo pipefail

SUPABASE_PORTS="54320-54329"
MAX_ATTEMPTS=3
START_TIMEOUT_SECONDS=300
STOP_TIMEOUT_SECONDS=60
RETRY_SLEEP_SECONDS=10
# Keep auth, storage-api, PostgREST, and postgres-meta: migrations need
# auth/storage schemas and type generation needs the metadata API.
EXCLUDED_SERVICES="studio,imgproxy,mailpit,realtime,edge-runtime,logflare,vector,supavisor"

reserve_ports() {
  local current
  current=$(sysctl -n net.ipv4.ip_local_reserved_ports)
  sudo sysctl -w "net.ipv4.ip_local_reserved_ports=${current:+$current,}${SUPABASE_PORTS}"
}

report_port_holders() {
  # Evidence for the next occurrence: who holds 5432x when the start fails.
  sudo ss -tanp | grep -E ':5432[0-9]\b' || true
}

reserve_ports

attempt=1
while true; do
  echo "Starting Supabase (attempt ${attempt}/${MAX_ATTEMPTS})"
  if timeout "$START_TIMEOUT_SECONDS" supabase start -x "$EXCLUDED_SERVICES"; then
    exit 0
  fi
  echo "::warning::supabase start failed (attempt ${attempt}/${MAX_ATTEMPTS})"
  report_port_holders
  if [ "$attempt" -ge "$MAX_ATTEMPTS" ]; then
    echo "::error::supabase start failed after ${MAX_ATTEMPTS} attempts"
    exit 1
  fi
  # The CI database is disposable, so dropping its backup is fine.
  timeout "$STOP_TIMEOUT_SECONDS" supabase stop --no-backup || true
  sleep "$RETRY_SLEEP_SECONDS"
  attempt=$((attempt + 1))
done
