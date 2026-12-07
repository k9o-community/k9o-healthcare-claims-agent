#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X POST "$BASE/claims/clm-2001/adjudicate" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
  "form_type": "CMS-1500",
  "billing_provider_npi": "1234567890",
  "payer_id": "payer-a",
  "primary_diagnosis_code": "J06.9",
  "line_items": [
    {
      "line_number": 1,
      "procedure_code": "99213",
      "diagnosis_codes": [
        "J06.9"
      ],
      "units": 1,
      "charge_amount": {
        "currency": "USD",
        "amount": 15000
      },
      "service_date": "2026-02-10",
      "rendering_provider_npi": "1234567890"
    }
  ],
  "eligibility": [
    {
      "payer_role": "primary",
      "eligibility_verified": true
    }
  ],
  "required_payers": [
    "primary"
  ]
}'
