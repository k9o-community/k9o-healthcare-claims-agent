#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X POST "$BASE/cases" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
  "case_id": "case-3001",
  "claim_id": "clm-2001",
  "member_id": "member-1",
  "provider_id": "prov-9",
  "claim_type": "CMS-1500",
  "clinical_doc_refs": [
    "file-chart-1",
    "file-note-2"
  ]
}'
