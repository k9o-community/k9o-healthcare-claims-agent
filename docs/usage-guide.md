# Healthcare Claims Agent: usage guide

This page is for the integrator and the operator. Each task starts from a project with the extension installed and ends in a result you can see. Tasks 1 and 2 give a working result; the rest are the jobs you do afterwards. The page uses the placeholders listed in [README.md](README.md#8-placeholders). Model text (narratives, suggestions, letters) varies from call to call.

Operators reach this extension only through the extension forwarder, signed in with a Console or CLI session. A personal access token is refused.

## Contents

0. [Create the collections](#create-the-collections)
1. [Score a claim and read the proposal](#1-score-a-claim-and-read-the-proposal)
2. [Approve the proposal and read the claim](#2-approve-the-proposal-and-read-the-claim)
3. [Adjudicate a claim against payer eligibility](#3-adjudicate-a-claim-against-payer-eligibility)
4. [Open a case file](#4-open-a-case-file)
5. [Suggest codes for a case](#5-suggest-codes-for-a-case)
6. [Classify a denial and draft an appeal](#6-classify-a-denial-and-draft-an-appeal)
7. [Submit the appeal and close the case](#7-submit-the-appeal-and-close-the-case)
8. [Erase a claim's records](#8-erase-a-claims-records)
9. [Turn on the daily stale-case check](#9-turn-on-the-daily-stale-case-check)

A concept every task relies on: every route that creates or changes something queues a **proposal** and answers `queued`. The result is not a record until an admin approves it in the platform approval queue (the Approvals page of the Console). Reads return approved records only. A read right after a proposal answers as if the record does not exist.

## Create the collections

The extension does not create its documents collection. An operator creates it in the Console (Data > Collections) before the first use of any route that reads, proposes or erases records. The extension uses one collection, named exactly:

- `_ext_healthcare_claims_agent.claims`

Until it exists, those routes answer 409 `COLLECTION_MISSING` with the collection name in `collection`. Create it, then call again.

## 1. Score a claim and read the proposal

**Goal.** Send one claim for FWA scoring and read the proposed result.

**Before you start.**

- The extension is installed in the project.
- You hold an operator token with `PROJECT_EDITOR` and export it as `K9O_OPERATOR_TOKEN`.
- You know `<gateway-url>` and `<project-slug>`.

**Steps.**

1. Send `POST /claims/<claim-id>/fwa` with your operator token in `Authorization: Bearer`. The claim id is in the path. The body has `form_type`, `billing_provider_npi`, `payer_id`, `primary_diagnosis_code` and `line_items`, each line with `line_number`, `procedure_code`, `diagnosis_codes`, `units`, `charge_amount` (`currency` and `amount` in integer minor units), `service_date` and `rendering_provider_npi`. The fields and limits are in the [API reference](api-reference.md#post-claimsclaim-idfwa). A fresh install accepts `CMS-1500` only: another `form_type` answers 409 `HEALTHCARE_CLAIMS_AGENT_CLAIM_TYPE_NOT_ENABLED` until an admin adds it to the `enabled_claim_types` setting, and the same holds for `claim_type` when you open a case. If the install settings cannot be read the route answers 503 `HEALTHCARE_CLAIMS_AGENT_SETTINGS_UNAVAILABLE` and sends nothing to the model.
2. Read the response. It carries `claim_id`, `score`, `decision`, `anomalies`, `narrative`, `pending_change_id` and `status`.

**Check.** `status` is `queued` and `pending_change_id` is set. `decision` is the FWA band: `clean` below a score of 0.3, `suspect` from 0.3 or when `anomalies` has a format anomaly, `high_risk` from 0.7. A claim with an NPI that is not 10 digits or a procedure code that is not in CPT/HCPCS format comes back `suspect`, and `anomalies` names the code you sent.

**When it goes wrong.**

- `400` `BAD_REQUEST` with `payer_id must be a string of 1 to 64 characters`: the text names the field. Fix it.
- `422` `HEALTHCARE_CLAIMS_AGENT_EMPTY_CLAIM_LINE_ITEMS`: `line_items` is empty. Send at least one line.
- `502` `HEALTHCARE_CLAIMS_AGENT_INFERENCE_FAILED`: the model call failed. Send the call again. Nothing was queued.

**Next.** Task 2.

## 2. Approve the proposal and read the claim

**Goal.** Turn the proposal into a record and read it back.

**Before you start.** Task 1 is done. An admin of the project is available to approve.

**Steps.**

1. The admin opens the Approvals page of the Console, finds the proposal with the `pending_change_id` from task 1 and approves it.
2. Run `snippets/illustrative/read-a-claim.sh` (curl twin: `snippets/illustrative/read-a-claim.sh`).

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X GET "$BASE/claims/clm-2001" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN"
```

3. List claims with `snippets/illustrative/list-claims.sh` (curl twin: `snippets/illustrative/list-claims.sh`). The response has `items` (claim items) and `next_cursor` when more follow. Add `&stage=decision_proposed` to the query to filter by stage.

**Check.** The read answers `200` with the claim item (fields in the [API reference](api-reference.md#get-claimsclaim-id)). `total_amount` is the sum of the line charges in minor units. The line items are not stored, so the record shows codes and totals only.

**When it goes wrong.**

- `404` `NOT_FOUND` with `Nothing approved matches this id. It may still be waiting for its checker.`: the proposal is not approved yet. Approve it and read again.
- `400` `BAD_REQUEST` on `GET /claims?stage=done`: the stage must be one of `claim_received`, `metadata_extracted`, `policy_validated`, `eligibility_verified`, `fwa_scored`, `decision_proposed`.
- `502` `HEALTHCARE_CLAIMS_AGENT_READ_FAILED`: send the call again.

**Next.** Task 3.

## 3. Adjudicate a claim against payer eligibility

**Goal.** Get an `approve` or `refer_human` decision proposal for a claim, given which payers verified eligibility.

**Before you start.** You hold `PROJECT_EDITOR`. You have the eligibility result of each payer on the claim (the agent does not fetch it).

**Steps.**

1. Run `snippets/illustrative/adjudicate-a-claim.sh` (curl twin: `snippets/illustrative/adjudicate-a-claim.sh`). It sends the claim and, in `eligibility`, one acknowledgement per payer. `required_payers` defaults to `["primary"]`.

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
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
```

2. An admin approves the proposal. The claim now has a record at stage `decision_proposed`.
3. To see which stages a claim can still move to, run `snippets/illustrative/list-stage-transitions.sh` (curl twin: `snippets/illustrative/list-stage-transitions.sh`). It answers `from` and `next_stages`.

**Check.** `decision` is `approve` only when every required payer verified eligibility, the model score is below 70, the claim has no format anomaly, and the total is 10,000.00 or less or `prior_auth_ref` is present. Otherwise it is `refer_human` with the rule in `rationale`. If a required payer sends `eligibility_verified: false`, the answer is `refer_human` and the model is not called. `quorum_trace` has one entry per required payer.

**When it goes wrong.**

- `412` `HEALTHCARE_CLAIMS_AGENT_ELIGIBILITY_QUORUM_INCOMPLETE`: a required payer has no entry in `eligibility`. Add it or remove the role from `required_payers`.
- `400` `HEALTHCARE_CLAIMS_AGENT_ILLEGAL_STAGE_TRANSITION`: the claim's `stage` is already `decision_proposed`. Omit `stage`.
- `400` `BAD_REQUEST` with `eligibility must be an array of 1 to 3 payer acknowledgements`: send the `eligibility` array.

**Next.** Task 4.

## 4. Open a case file

**Goal.** Open a case for a claim, so coding, denial and appeal work can attach to it.

**Before you start.** The claim from task 1 or 3 has an approved record. You have document references for the clinical documents (any strings of 1 to 256 characters that name them in your own system).

**Steps.**

1. Run `snippets/illustrative/open-a-case.sh` (curl twin: `snippets/illustrative/open-a-case.sh`). You choose the `case_id`.

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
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
```

2. An admin approves the proposal.
3. Read the case with `snippets/illustrative/read-a-case.sh` (curl twin: `snippets/illustrative/read-a-case.sh`).

**Check.** The open call answers `case_id`, `state` `open` and the proposal fields. After approval the read has `state: open`. `member_id` is required but is not stored, and the case read does not return it.

**When it goes wrong.**

- `412` `HEALTHCARE_CLAIMS_AGENT_CASE_ALREADY_OPEN`: an approved case has this id. Use another.
- `400` `BAD_REQUEST` with `member_id must be a string of 1 to 128 characters`: send every required field.
- `404` `NOT_FOUND` on the read right after the open: the case proposal is not approved yet.

**Next.** Task 5.

## 5. Suggest codes for a case

**Goal.** Get ICD-10-CM and CPT/HCPCS suggestions, each tied to one of your document references, for a coder to ratify.

**Before you start.** Task 4 is done and approved, and the case's claim has an approved record (task 2 or 3).

**Steps.**

1. Run `snippets/illustrative/suggest-codes.sh` (curl twin: `snippets/illustrative/suggest-codes.sh`). The body is empty; the codes and payer come from the approved claim record.

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X POST "$BASE/cases/case-3001/coding/suggest" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{}'
```

2. An admin approves the proposal. The case state becomes `coding_review`.

**Check.** The answer has `suggestions` (each with `code`, `code_type`, `confidence`, `source_doc_ref` and `explainable_factor`), `model_provenance`, `generated_at` and `pending_change_id`. Every suggestion has a `source_doc_ref`. `explainable_factor` is returned but not stored. If the model returns nothing usable, the answer is `200` with `"suggestions": []`, no `pending_change_id`, and nothing is proposed: send the call again or code the case by hand.

**When it goes wrong.**

- `412` `HEALTHCARE_CLAIMS_AGENT_CLAIM_NOT_APPROVED`: the case's claim has no approved record. Do task 1 or 3 and approve it.
- `422` `HEALTHCARE_CLAIMS_AGENT_AGENT_PROVENANCE_VIOLATION`: a suggested code had no source reference, so nothing was proposed. Send the call again.
- `412` `INVALID_STATE_TRANSITION`: the case is closed.

**Next.** Task 6.

## 6. Classify a denial and draft an appeal

**Goal.** Classify a payer denial, then draft an appeal letter that cites your documents and payer rules.

**Before you start.** Task 4 is done and approved, and the claim has an approved record. You have the payer's denial code and text, and at least one payer rule reference (for example a policy number).

**Steps.**

1. Run `snippets/illustrative/classify-a-denial.sh` (curl twin: `snippets/illustrative/classify-a-denial.sh`).

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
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
```

2. An admin approves the classification. The case state becomes `denied`. The denial text is not stored; the code and classification are.
3. Run `snippets/illustrative/draft-an-appeal.sh` (curl twin: `snippets/illustrative/draft-an-appeal.sh`).

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X POST "$BASE/cases/case-3001/appeal/draft" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
  "payer_rule_refs": [
    "LCD-L33999"
  ]
}'
```

4. An admin reads the letter and approves the proposal. The case state becomes `appeal_review`. Keep the `appeal_draft_id`.

**Check.** The draft lists at least one entry in each citation array. The letter is stored whole, so the approver sees the text they ratify.

**When it goes wrong.**

- `412` `HEALTHCARE_CLAIMS_AGENT_DENIAL_NOT_CLASSIFIED` on the draft: the classification is not approved yet, or was never sent. Do steps 1 and 2.
- `422` `HEALTHCARE_CLAIMS_AGENT_AGENT_PROVENANCE_VIOLATION` on the draft: the letter cited no document or no rule. Nothing was proposed. Send the call again.
- `400` `BAD_REQUEST` with `denial_code must be a string of 1 to 64 characters`: send both denial fields.

**Next.** Task 7.

## 7. Submit the appeal and close the case

**Goal.** Record that the approved appeal was submitted, then close the case.

**Before you start.** Task 6 is done and the draft is approved. You have the `appeal_draft_id`. You send `mc_approved: true` only after the draft is approved.

**Steps.**

1. Run `snippets/illustrative/submit-an-appeal.sh` (curl twin: `snippets/illustrative/submit-an-appeal.sh`) with `<appeal-draft-id>` replaced.

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X POST "$BASE/cases/case-3001/appeal/submit" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
  "appeal_draft_id": "<appeal-draft-id>",
  "mc_approved": true
}'
```

2. An admin approves it. The case state becomes `appeal_submitted`. Nothing is sent to a payer: send the letter through your own channel.
3. When the case is settled, run `snippets/illustrative/close-a-case.sh` (curl twin: `snippets/illustrative/close-a-case.sh`) with an `outcome` of `paid`, `denied_final` or `withdrawn`.

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X POST "$BASE/cases/case-3001/close" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
  "outcome": "paid"
}'
```

4. An admin approves the close.

**Check.** After approval, `GET /cases/case-3001` shows `state: closed`, and `GET /cases?state=closed` lists it. `GET /cases` lists one item for every approved record of a case, so a case appears once per state it has been in.

**When it goes wrong.**

- `403` `HEALTHCARE_CLAIMS_AGENT_AUTO_SUBMIT_DENIED`: `mc_approved` was `false`.
- `404` `NOT_FOUND`: no approved draft has this `appeal_draft_id` on this case. Approve the draft or correct the id.
- `412` `INVALID_STATE_TRANSITION`: the draft's submission is already approved, or the case is closed.
- `400` `BAD_REQUEST` with `outcome must be one of paid, denied_final, withdrawn`.

**Next.** Task 8.

## 8. Erase a claim's records

**Goal.** Remove every approved record the agent holds for one claim.

**Before you start.** You hold `PROJECT_ADMIN`. A proposal still waiting for approval is not removed; approve or reject it first.

**Steps.**

1. Run `snippets/illustrative/erase-claim-records.sh` (curl twin: `snippets/illustrative/erase-claim-records.sh`).

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X DELETE "$BASE/claims/clm-2001/records" \
  -H "Authorization: Bearer $K9O_OPERATOR_TOKEN"
```

2. Run it again to confirm.

**Check.** The first call answers `claim_id` and a `deleted` count. The second call answers `deleted: 0`. The records of the case opened for the claim (open, coding, denial, appeal draft, submission, close) are removed with the claim records, because they carry the same claim id.

**When the platform erases a person.** The platform calls `POST /erasure`. The agent keys its records by the claim id you chose, so it cannot match the person to a record and answers `deleted: 0` with `not_found: 7`: the receipt shows nothing was matched, not that the data is gone. Run this task for each claim of that person.

**When it goes wrong.**

- `409` `HEALTHCARE_CLAIMS_AGENT_ERASE_QUEUED`: a project approval policy queued a delete. Nothing was deleted by that step and the erasure is not complete. Approve the queued change or lift the policy, then call again.
- `502` `HEALTHCARE_CLAIMS_AGENT_ERASE_FAILED`: a read or delete failed, or more than 5000 records exist. Call again; records already removed stay removed.

**Next.** Task 9, or [api-reference.md](api-reference.md), which lists every route, record and error.

## 9. Turn on the daily stale-case check

**Goal.** Get an alert in the approval queue for each case that has had no new record for a set number of days.

**Before you start.** You are an admin of the project and can make a protected setting change (it needs a fresh step-up). Open cases exist.

**Steps.**

1. In the extension's settings, set `stale_case_days` to the number of days (a whole number from 1 to 365; 30 when not set).
2. Turn on `scheduled_stale_case_check_enabled`. It is off by default.
3. The platform scheduler calls the check once a day. You do not call it; it is not an operator route.
4. Open the Approvals page of the Console and approve or reject each `stale_case_alert` proposal.

**Check.** An alert holds the case id, the case's state, the time of its newest record, the time of the check and the number of days. It holds no claim, payer, patient or diagnosis text. The check reads up to 1,000 stored case records a day and proposes at most 50 alerts a day; a case is flagged only while its newest record is less than `stale_case_days` plus 30 days old, so turning the check on does not queue every old case at once. A case already alerted for the same newest record is not alerted again once that alert is approved. A closed case is never flagged. The check sends no message and calls no model; it only adds the proposal.

It tries to emit one audit event a day with counts only. The platform does not accept extension audit events yet, so no event is written until it does.

**When it goes wrong.**

- Nothing is proposed: the setting is off, `stale_case_days` is set outside 1 to 365 or is not a whole number (the check then does nothing until it is corrected), or no case is in the window.
- The same alert is proposed on two days: the first one has not been approved yet.

**Next.** [api-reference.md](api-reference.md) lists the route, the alert record and the settings.
