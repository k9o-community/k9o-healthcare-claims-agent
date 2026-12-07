#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X GET "$BASE/stages/fwa_scored/transitions" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN"
