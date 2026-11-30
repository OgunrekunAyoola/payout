#!/bin/sh
# Try to forge the provider webhook four ways, next to one genuine delivery.
#
#   sh scripts/try-webhook-attacks.sh                                          # against runserver
#   SECRET=compose-demo-webhook-secret sh scripts/try-webhook-attacks.sh       # against Docker
#
# The secret must match the backend you are hitting, or *every* case is a 401 and the
# run proves nothing. `manage.py runserver` falls back to dev-webhook-secret-change-me;
# docker-compose.yml sets compose-demo-webhook-secret.
#
# Needs curl, openssl and python3 (for reading JSON).

SECRET="${SECRET:-dev-webhook-secret-change-me}"
API="${API:-http://localhost:8000/api/transfers/}"
WH="${WH:-http://localhost:8000/api/webhooks/provider/}"

json() { python3 -c "import sys,json; print(json.load(sys.stdin)['$1'])"; }

# A fresh transfer, submitted, so it is genuinely waiting on the provider.
REF=$(curl -s -X POST "$API" -H "Content-Type: application/json" \
  -H "Idempotency-Key: forge-demo-$(date +%s)" \
  -d '{"amount":"99.00","currency":"USD","recipient_ref":"FORGE-DEMO"}' | json reference)
curl -s -X POST "$API$REF/submit/" > /dev/null
PROV=$(curl -s "$API$REF/" | json provider_transfer_id)
status() { curl -s "$API$REF/" | json status; }

# The payload a forger would need. Nothing in it is secret.
BODY="{\"event_id\":\"evt_forge_$(date +%s)\",\"provider_transfer_id\":\"$PROV\",\"status\":\"completed\",\"occurred_at\":\"2026-08-14T12:00:00Z\"}"
SIG=$(printf '%s' "$BODY" | openssl dgst -sha256 -hmac "$SECRET" | awk '{print $NF}')

echo "transfer:  $REF  ($(status))"
echo "provider:  $PROV"
echo "payload:   $BODY"
echo "valid sig: sha256=$SIG"
echo

post() { curl -s -X POST "$WH" -H "Content-Type: application/json" $1 -d "$2" -w "  <- HTTP %{http_code}\n"; }

echo "1. FORGER — perfect payload, guessed signature"
post '-H X-Provider-Signature:sha256=aaaa1111bbbb2222cccc3333dddd4444eeee5555ffff6666aaaa7777bbbb8888' "$BODY"
echo "   status: $(status)      <- unchanged"
echo
echo "2. FORGER — no signature header at all"
post '' "$BODY"
echo "   status: $(status)      <- unchanged"
echo
echo "3. PROVIDER — same bytes, signed with the shared secret"
post "-H X-Provider-Signature:sha256=$SIG" "$BODY"
echo "   status: $(status)      <- moved"
echo
echo "4. FORGER — copies that valid signature, flips completed -> failed"
post "-H X-Provider-Signature:sha256=$SIG" "$(printf '%s' "$BODY" | sed 's/completed/failed/')"
echo "   status: $(status)      <- unchanged; the signature covers the bytes"
echo
echo "5. FORGER — replays case 3 byte for byte (the signature IS valid)"
post "-H X-Provider-Signature:sha256=$SIG" "$BODY"
echo "   status: $(status)      <- authentic, but deduped to a no-op"
