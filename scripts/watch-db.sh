#!/bin/sh
# Live view of the PayOut database: the newest transfers, and every authenticated webhook
# event with the verdict it got, rejections included. Forged deliveries fail the signature
# check before anything is stored, and a duplicate of a stored event gets no second row.
#
#   sh scripts/watch-db.sh   (Ctrl+C to stop; needs the sqlite3 command-line tool)
DB="$(dirname "$0")/../backend/db.sqlite3"
while true; do
  clear
  echo "=== TRANSFERS ================================================= $(date '+%H:%M:%S')"
  sqlite3 -header -column "$DB" "
    SELECT reference, status, amount, currency,
           COALESCE(provider_transfer_id,'-') AS provider_id,
           substr(idempotency_key,1,20)       AS idem_key,
           strftime('%H:%M:%S', updated_at)   AS updated
    FROM transfers_transfer ORDER BY id DESC LIMIT 15;"
  echo ""
  echo "=== WEBHOOK EVENTS (every authenticated event, with its verdict) ==="
  sqlite3 -header -column "$DB" "
    SELECT event_id, provider_transfer_id AS provider_id, outcome,
           strftime('%H:%M:%S', received_at) AS received
    FROM transfers_webhookevent ORDER BY id DESC LIMIT 15;"
  sleep 2
done
