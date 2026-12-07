#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X POST "$BASE/cases/case-3001/denial/classify" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
  "denial_code": "CO-16",
  "denial_text": "Claim lacks information needed for adjudication."
}'
