# Healthcare Claims Agent: API reference

This page is for the operator and the integrator. It lists every route, record, setting and error the extension exposes. For the order to do things in, see [usage-guide.md](usage-guide.md). For what the extension is, see [README.md](README.md).

## Contents

1. [Functions](#1-functions)
2. [Routes and webhooks](#2-routes-and-webhooks)
3. [Tables](#3-tables)
4. [Schedules](#4-schedules)
5. [Settings](#5-settings)
6. [Events the extension writes](#6-events-the-extension-writes)
7. [Errors](#7-errors)

## 1. Functions

The extension has one function. It is not called directly; the gateway dispatches each route in section 2 to it.

| | |
|---|---|
| Name | `bff` |
| Runtime | Bun, in the sandbox |
| Serves | the sixteen routes in section 2 |

## 2. Routes and webhooks

Base path: `<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api`. Every route but two needs an operator token in `Authorization: Bearer`; the two are called only by the platform (`POST /erasure` and `POST /schedules/stale-case-check`). The extension has no webhook routes.

A failure body is always `{ "ok": false, "error": string, "code": string }`. The `error` text is fixed or names a field; it never repeats a value you sent or text the model produced.

A failure also carries `message` (the same text as `error`) and `context` (the other fields of the failure).

A route that proposes a record answers `pending_change_id` (string) and, except coding and denial, `status` (always `queued`). The proposal waits for an admin to approve it in the platform approval queue. A read does not see it until it is approved.

Scores are 0 to 1 on the wire. Money is an integer count of minor units (cents) with a three-letter currency code.

### `POST /claims/<claim-id>/fwa`

Checks the codes of a claim in the body for format, asks the model for an FWA score and queues a claim record proposal at stage `fwa_scored`.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_EDITOR` in the project |
| Idempotent | no. Each call queues a new record. A claim scored twice has two records. |
| Limits | up to 200 line items; model output capped at 2048 tokens |

Format checks (each failure is an anomaly in the response, not an error): billing and rendering NPI are 10 digits; the primary and line diagnosis codes match ICD-10-CM format (a letter, two digits, an optional dot and 1 to 4 letters or digits); the procedure code is 5 digits or a letter and 4 digits; units are above 0; a charge is 0 or more. Any anomaly makes the band at least `suspect`.

**Input**

| Field | Type | Required | Default | Notes |
|---|---|---|---|---|
| `claim_id` (path) | string | yes | | 1 to 128 characters. |
| `form_type` | string | yes | | `CMS-1500`, `UB-04`, `837P`, `837I` or `837D`. |
| `billing_provider_npi` | string | yes | | 1 to 32 characters. |
| `payer_id` | string | yes | | 1 to 64 characters. |
| `primary_diagnosis_code` | string | yes | | 1 to 32 characters. |
| `line_items` | array of object | yes | | 1 to 200 items for a scored claim. An empty array is a `422`. All charges share one currency. |
| `line_items[].line_number` | integer | yes | | 1 or more. |
| `line_items[].procedure_code` | string | yes | | 1 to 32 characters. |
| `line_items[].diagnosis_codes` | array of string | yes | | 0 to 12 codes of 1 to 32 characters. |
| `line_items[].units` | number | yes | | |
| `line_items[].charge_amount` | object | yes | | `currency` (three upper-case letters) and `amount` (integer minor units). |
| `line_items[].service_date` | string | yes | | 1 to 32 characters. |
| `line_items[].rendering_provider_npi` | string | yes | | 1 to 32 characters. |
| `line_items[].modifiers` | array of string | no | none | 0 to 4 modifiers of 1 to 8 characters. |
| `prior_auth_ref` | string | no | none | 1 to 128 characters. |
| `stage` | string | no | `claim_received` | Must come before `fwa_scored` in the stage order. |

Other keys are ignored.

**Output**

| Field | Type | Notes |
|---|---|---|
| `claim_id` | string | Echo of the path. |
| `score` | number | 0 to 1. |
| `decision` | string | The band: `clean`, `suspect` or `high_risk`. |
| `anomalies` | array of string | Format anomalies, then the model's flags. Not stored. A format anomaly names the code you sent. |
| `narrative` | string | The model's reasoning. Not stored. |
| `pending_change_id` | string | The proposal. |
| `status` | string | `queued`. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | A field is missing, mistyped or out of range. | Fix the named field. |
| `HEALTHCARE_CLAIMS_AGENT_ILLEGAL_STAGE_TRANSITION` | 400 | `stage` is `fwa_scored` or later. | Omit `stage` or send an earlier one. |
| `HEALTHCARE_CLAIMS_AGENT_EMPTY_CLAIM_LINE_ITEMS` | 422 | `line_items` is empty. | Send at least one line item. |
| `HEALTHCARE_CLAIMS_AGENT_INFERENCE_FAILED` | 502 | The model call failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | The proposal was not accepted as `pending`. | Send the call again. |
| `INTERNAL_ERROR` | 500 | An unexpected failure. | Send the call again; report it if it repeats. |

**Example**: `snippets/illustrative/score-a-claim.sh`

### `POST /claims/<claim-id>/adjudicate`

Checks payer eligibility acknowledgements, scores the claim and queues a decision proposal at stage `decision_proposed`.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_EDITOR` in the project |
| Idempotent | no. Each call queues a new record. |
| Limits | up to 200 line items; model output capped at 2048 tokens |

Order of checks: the body is validated; the stage must come before `decision_proposed`; every payer in `required_payers` must have an acknowledgement (else `412`). If a required payer's acknowledgement has `eligibility_verified: false`, the decision is `refer_human` and the model is not called. Otherwise the model scores the claim and the decision is `refer_human` when the score is 70 or more, when the claim has a format anomaly, or when the total is above 10,000.00 (1,000,000 minor units, in the claim currency) and `prior_auth_ref` is absent; else `approve`.

**Input**: every field of `POST /claims/<claim-id>/fwa`, and:

| Field | Type | Required | Default | Notes |
|---|---|---|---|---|
| `eligibility` | array of object | yes | | 1 to 3 entries, no repeated `payer_role`. |
| `eligibility[].payer_role` | string | yes | | `primary`, `secondary` or `tertiary`. |
| `eligibility[].eligibility_verified` | boolean | yes | | Whether that payer verified eligibility. |
| `required_payers` | array of string | no | `["primary"]` | 1 to 3 roles, no repeats. |

**Output**

| Field | Type | Notes |
|---|---|---|
| `claim_id` | string | Echo of the path. |
| `decision` | string | `approve` or `refer_human`. |
| `rationale` | string | The rule that decided. |
| `quorum_trace` | array of object | One entry per required payer: `source` (the role), `vote` (`approve` or `deny`) and `rationale`. |
| `pending_change_id` | string | The proposal. |
| `status` | string | `queued`. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | A field is missing, mistyped or out of range, or a role repeats. | Fix the named field. |
| `HEALTHCARE_CLAIMS_AGENT_ILLEGAL_STAGE_TRANSITION` | 400 | `stage` is `decision_proposed`. | Omit `stage` or send an earlier one. |
| `HEALTHCARE_CLAIMS_AGENT_EMPTY_CLAIM_LINE_ITEMS` | 422 | `line_items` is empty. | Send at least one line item. |
| `HEALTHCARE_CLAIMS_AGENT_ELIGIBILITY_QUORUM_INCOMPLETE` | 412 | A required payer has no acknowledgement in `eligibility`. | Add the acknowledgement, or remove the payer from `required_payers`. |
| `HEALTHCARE_CLAIMS_AGENT_INFERENCE_FAILED` | 502 | The model call failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | The proposal was not accepted as `pending`. | Send the call again. |
| `INTERNAL_ERROR` | 500 | An unexpected failure. | Send the call again. |

**Example**: `snippets/illustrative/adjudicate-a-claim.sh`

### `GET /claims`

Lists approved claim records, newest first within a page. A claim scored and then adjudicated has two records.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_VIEWER` in the project |
| Idempotent | yes (read only) |
| Limits | `limit` 1 to 500; the order across pages is the gateway's |

**Input** (query string)

| Field | Type | Required | Default | Notes |
|---|---|---|---|---|
| `limit` | integer | no | 50 | 1 to 500. |
| `cursor` | string | no | first page | 1 to 2048 characters, the `next_cursor` of a previous call. |
| `stage` | string | no | all | `claim_received`, `metadata_extracted`, `policy_validated`, `eligibility_verified`, `fwa_scored` or `decision_proposed`: the stage the record moved the claim to. |

**Output**

| Field | Type | Notes |
|---|---|---|
| `items` | array of object | Claim items, below. |
| `next_cursor` | string | Present when more items follow. |

A claim item (also the output of `GET /claims/<claim-id>`):

| Field | Type | Notes |
|---|---|---|
| `claim_id`, `form_type`, `payer_id` | string | |
| `current_stage` | string | The stage the record moved the claim to. |
| `npi` | string | Billing NPI. |
| `total_amount` | integer | Minor units. |
| `currency` | string | Three-letter code. |
| `icd10_codes`, `cpt_hcpcs_codes` | array of string | |
| `fwa_score` | number | 0 to 1; 0 on a record where a required payer did not verify eligibility. |
| `decision` | string | Present on an adjudication record: `approve` or `refer_human`. |
| `created_at` | ISO 8601 timestamp | |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | `limit`, `cursor` or `stage` is invalid. | Fix the parameter. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | The read failed. | Send the call again. |

**Example**: `snippets/illustrative/list-claims.sh`

### `GET /claims/<claim-id>`

Returns the newest approved record of one claim.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_VIEWER` in the project |
| Idempotent | yes (read only) |
| Limits | reads up to 1000 records of the claim id |

**Output**: a claim item, as above.

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | `claim_id` is not 1 to 128 characters. | Fix the id. |
| `NOT_FOUND` | 404 | No approved record has this claim id. | Approve the proposal, then retry. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | The read failed. | Send the call again. |

**Example**: `snippets/illustrative/read-a-claim.sh`

### `DELETE /claims/<claim-id>/records`

Removes every approved record that carries this claim id: its claim records, and the case, coding, denial and appeal records of every case opened for it.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_ADMIN` in the project |
| Idempotent | yes. A rerun finds nothing left and answers `deleted: 0`. |
| Limits | up to 5000 records per call (50 rounds of 100) |

A proposal that is still pending is not reachable and is not removed.

**Input**: `claim_id` (path, string, 1 to 128 characters, required).

**Output**

| Field | Type | Notes |
|---|---|---|
| `claim_id` | string | Echo of the path. |
| `deleted` | integer | Records this call removed. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | `claim_id` is not 1 to 128 characters. | Fix the id. |
| `HEALTHCARE_CLAIMS_AGENT_ERASE_QUEUED` | 409 | A project approval policy queued a delete. It was not applied and no `deleted` count is returned. | Approve the queued change or lift the policy, then call again. |
| `HEALTHCARE_CLAIMS_AGENT_ERASE_FAILED` | 502 | A read or delete failed, or more than 5000 records exist. Records already removed stay removed. | Call again; it continues. |

**Example**: `snippets/illustrative/erase-claim-records.sh`

### `POST /erasure`

The platform's subject-erasure call. Only the platform's erasure process reaches this route; an operator or any other caller gets the answer an undeclared path gets, and it takes no role.

| | |
|---|---|
| Called by | the platform's subject-erasure process |
| Needs | nothing from the caller; the platform calls it with the extension's own grant |
| Idempotent | yes: it stores nothing, so a repeat of the same `deliveryId` answers the same |
| Limits | at most 500 entries in `matches`; the answer is far below the 4 KiB the platform accepts |

**Input**

| Field | Type | Required | Notes |
|---|---|---|---|
| `deliveryId` | string | yes | 1 to 128 characters. Stable across retries. |
| `erasureId` | string | yes | 1 to 128 characters. |
| `subjectId` | string | yes | 1 to 128 characters. An opaque id; the call carries no email address or name. |
| `matches` | array | no | Per declared table or collection (a collection's full name carries one dot, `_ext_healthcare_claims_agent.claims`): `kind`, `name` and `count` of rows the platform matched. |

**Output**

| Field | Type | Notes |
|---|---|---|
| `status` | string | Always `done`. |
| `outcome.deleted` | integer | Always 0: the agent holds no email address or platform user id in the claims collection, so it cannot match the subject to a record. |
| `outcome.not_found` | integer | The number of stores keyed by a claim id that could not be matched (1): the collection `_ext_healthcare_claims_agent.claims`. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | An id is missing or not 1 to 128 characters, or `matches` is malformed. | The platform sends a valid call; a hand-made call needs the fields above. |

Erase a claim's approved records with `DELETE /claims/<claim-id>/records`.

### `POST /cases`

Queues a proposal that opens a case file in state `open`.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_EDITOR` in the project |
| Idempotent | by `case_id`: a case id that already has an approved record is refused. A pending proposal is not seen, so two calls before approval queue two proposals. |
| Limits | none set by the extension |

**Input**

| Field | Type | Required | Default | Notes |
|---|---|---|---|---|
| `case_id` | string | yes | | 1 to 128 characters. You choose it. |
| `claim_id` | string | yes | | 1 to 128 characters. |
| `member_id` | string | yes | | 1 to 128 characters. Checked, never stored. |
| `provider_id` | string | yes | | 1 to 128 characters. |
| `claim_type` | string | yes | | `CMS-1500`, `UB-04`, `837P` or `837I`. |
| `clinical_doc_refs` | array of string | yes | | 1 to 50 references of 1 to 256 characters. Opaque; the agent does not read the documents. |

**Output** (HTTP `201`)

| Field | Type | Notes |
|---|---|---|
| `case_id` | string | Echo of the input. |
| `state` | string | `open`. |
| `pending_change_id` | string | The proposal. |
| `status` | string | `queued`. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | A field is missing or out of range. | Fix the named field. |
| `HEALTHCARE_CLAIMS_AGENT_CASE_ALREADY_OPEN` | 412 | An approved case already has this id. | Use another `case_id`. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | The existing-case check failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | The proposal was not accepted as `pending`. | Send the call again. |

**Example**: `snippets/illustrative/open-a-case.sh`

### `GET /cases`

Lists approved case records. Each approved proposal for a case is one item, so a case appears once for every state it has moved to. Newest first within a page.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_VIEWER` in the project |
| Idempotent | yes (read only) |
| Limits | `limit` 1 to 500 |

**Input** (query string): `limit` and `cursor` as for `GET /claims`, and `state` (string, default all): `open`, `coding_pending`, `coding_review`, `claim_submitted`, `denied`, `appeal_pending`, `appeal_review`, `appeal_submitted` or `closed`.

**Output**: `items` (array of case items) and `next_cursor` (string, when more follow). A case item (also the output of `GET /cases/<case-id>`):

| Field | Type | Notes |
|---|---|---|
| `case_id`, `claim_id`, `provider_id` | string | |
| `claim_type` | string | |
| `state` | string | The state this record moved the case to. |
| `clinical_doc_refs` | array of string | |
| `opened_at` | ISO 8601 timestamp | |
| `updated_at` | ISO 8601 timestamp | When this record was proposed. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | `limit`, `cursor` or `state` is invalid. | Fix the parameter. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | The read failed. | Send the call again. |

### `GET /cases/<case-id>`

Returns a case's current state: its newest approved record.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_VIEWER` in the project |
| Idempotent | yes (read only) |
| Limits | reads up to 1000 records of the case |

**Output**: a case item, as above.

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | `case_id` is not 1 to 128 characters. | Fix the id. |
| `NOT_FOUND` | 404 | No approved record has this case id. | Approve the case proposal, then retry. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | The read failed. | Send the call again. |

**Example**: `snippets/illustrative/read-a-case.sh`

### `POST /cases/<case-id>/close`

Queues a proposal that closes an approved, open case.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_EDITOR` in the project |
| Idempotent | no. A pending close is not seen, so a second call queues a second proposal. |
| Limits | none set by the extension |

**Input**

| Field | Type | Required | Default | Notes |
|---|---|---|---|---|
| `case_id` (path) | string | yes | | 1 to 128 characters. |
| `outcome` | string | yes | | `paid`, `denied_final` or `withdrawn`. |

**Output**

| Field | Type | Notes |
|---|---|---|
| `case_id` | string | Echo of the path. |
| `state` | string | `closed`. |
| `pending_change_id` | string | The proposal. |
| `status` | string | `queued`. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | `outcome` is not listed. | Fix the field. |
| `NOT_FOUND` | 404 | No approved record has this case id. | Approve the case proposal, then retry. |
| `INVALID_STATE_TRANSITION` | 412 | The case is already closed. | None. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | The read failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | The proposal was not accepted as `pending`. | Send the call again. |

**Example**: `snippets/illustrative/close-a-case.sh`

### `POST /cases/<case-id>/coding/suggest`

Asks the model for ICD-10-CM and CPT/HCPCS codes supported by the case's document references, and queues them as a proposal in state `coding_review`.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_EDITOR` in the project |
| Idempotent | no. Each call queues a new suggestion. |
| Limits | model output capped at 2048 tokens |

The codes and payer come from the newest approved claim record of the case's claim. The body is ignored. If the model returns nothing usable, the route answers `200` with an empty `suggestions` array, proposes nothing and gives no `pending_change_id`.

**Input**: `case_id` (path, string, 1 to 128 characters, required).

**Output**

| Field | Type | Notes |
|---|---|---|
| `case_id`, `claim_id` | string | |
| `suggestions` | array of object | Each has `code` (string), `code_type` (`ICD-10-CM`, `CPT` or `HCPCS`), `confidence` (number 0 to 1), `source_doc_ref` (string, a reference you supplied) and `explainable_factor` (string, not stored). |
| `model_provenance` | string | The model that answered. |
| `generated_at` | ISO 8601 timestamp | |
| `pending_change_id` | string | Absent when `suggestions` is empty. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | `case_id` is not 1 to 128 characters. | Fix the id. |
| `NOT_FOUND` | 404 | No approved record has this case id. | Approve the case proposal, then retry. |
| `INVALID_STATE_TRANSITION` | 412 | The case is closed. | Open a new case. |
| `HEALTHCARE_CLAIMS_AGENT_CLAIM_NOT_APPROVED` | 412 | The case's claim has no approved record. | Score or adjudicate the claim and approve it. |
| `HEALTHCARE_CLAIMS_AGENT_AGENT_PROVENANCE_VIOLATION` | 422 | A suggested code has no source reference. Nothing was proposed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | A read failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_INFERENCE_FAILED` | 502 | The model call failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | The proposal was not accepted as `pending`. | Send the call again. |

**Example**: `snippets/illustrative/suggest-codes.sh`

### `POST /cases/<case-id>/denial/classify`

Classifies a payer denial and queues the classification in state `denied`.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_EDITOR` in the project |
| Idempotent | no. Each call queues a new classification. |
| Limits | model output capped at 1024 tokens |

**Input**

| Field | Type | Required | Default | Notes |
|---|---|---|---|---|
| `case_id` (path) | string | yes | | 1 to 128 characters. |
| `denial_code` | string | yes | | 1 to 64 characters. Stored. |
| `denial_text` | string | yes | | 0 to 2000 characters. Sent to the model, not stored. |

**Output**

| Field | Type | Notes |
|---|---|---|
| `case_id`, `claim_id`, `denial_code` | string | |
| `classification` | string | `medical_necessity`, `documentation_insufficient`, `coding_error`, `coverage`, `authorization`, `duplicate`, `timely_filing` or `other`. |
| `recommended_action` | string | `appeal`, `resubmit`, `accept` or `escalate`. |
| `model_provenance` | string | |
| `classified_at` | ISO 8601 timestamp | |
| `pending_change_id` | string | The proposal. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | A field is missing or out of range. | Fix the named field. |
| `NOT_FOUND` | 404 | No approved record has this case id. | Approve the case proposal, then retry. |
| `INVALID_STATE_TRANSITION` | 412 | The case is closed. | Open a new case. |
| `HEALTHCARE_CLAIMS_AGENT_CLAIM_NOT_APPROVED` | 412 | The case's claim has no approved record. | Score or adjudicate the claim and approve it. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | A read failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_INFERENCE_FAILED` | 502 | The model call failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | The proposal was not accepted as `pending`. | Send the call again. |

**Example**: `snippets/illustrative/classify-a-denial.sh`

### `POST /cases/<case-id>/appeal/draft`

Drafts an appeal letter for a case with an approved denial classification and queues it in state `appeal_review`.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_EDITOR` in the project |
| Idempotent | no. Each call queues a new draft with a new `appeal_draft_id`. |
| Limits | model output capped at 4096 tokens |

The draft must cite at least one clinical document reference and at least one payer rule reference. A draft with either list empty is not proposed.

**Input**

| Field | Type | Required | Default | Notes |
|---|---|---|---|---|
| `case_id` (path) | string | yes | | 1 to 128 characters. |
| `payer_rule_refs` | array of string | yes | | 1 to 20 references of 1 to 256 characters, for the model to cite. |
| `denial_text` | string | no | empty | 0 to 2000 characters. Sent to the model, not stored. |

**Output**

| Field | Type | Notes |
|---|---|---|
| `case_id`, `claim_id` | string | |
| `appeal_draft_id` | string | Pass it to `appeal/submit`. |
| `appeal_body` | string | The letter. Stored whole. |
| `clinical_doc_citations` | array of string | At least one. |
| `payer_rule_citations` | array of string | At least one. |
| `model_provenance` | string | |
| `drafted_at` | ISO 8601 timestamp | |
| `pending_change_id` | string | The proposal. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | A field is missing or out of range. | Fix the named field. |
| `NOT_FOUND` | 404 | No approved record has this case id. | Approve the case proposal, then retry. |
| `INVALID_STATE_TRANSITION` | 412 | The case is closed. | Open a new case. |
| `HEALTHCARE_CLAIMS_AGENT_CLAIM_NOT_APPROVED` | 412 | The case's claim has no approved record. | Score or adjudicate the claim and approve it. |
| `HEALTHCARE_CLAIMS_AGENT_DENIAL_NOT_CLASSIFIED` | 412 | The case has no approved denial classification. | Classify the denial and approve it. |
| `HEALTHCARE_CLAIMS_AGENT_AGENT_PROVENANCE_VIOLATION` | 422 | The draft cites no clinical document or no payer rule. Nothing was proposed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | A read failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_INFERENCE_FAILED` | 502 | The model call failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | The proposal was not accepted as `pending`. | Send the call again. |

**Example**: `snippets/illustrative/draft-an-appeal.sh`

### `POST /cases/<case-id>/appeal/submit`

Queues a proposal that records the submission of an approved appeal draft, moving the case to `appeal_submitted`.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_EDITOR` in the project |
| Idempotent | by `appeal_draft_id`: a draft whose submission is already approved is refused. A pending submission is not seen. |
| Limits | none set by the extension |

Nothing is transmitted to a payer. The evidence that the draft is ratified is an approved draft record with this id on this case; `mc_approved` is your statement and must be `true`.

**Input**

| Field | Type | Required | Default | Notes |
|---|---|---|---|---|
| `case_id` (path) | string | yes | | 1 to 128 characters. |
| `appeal_draft_id` | string | yes | | 1 to 128 characters. |
| `mc_approved` | boolean | yes | | Must be `true`. |

**Output**

| Field | Type | Notes |
|---|---|---|
| `case_id`, `appeal_draft_id` | string | |
| `submitted` | boolean | `true`: the submission is proposed and takes effect when it is approved. |
| `pending_change_id` | string | The proposal. |
| `status` | string | `queued`. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | A field is missing, or `mc_approved` is not a boolean. | Fix the named field. |
| `HEALTHCARE_CLAIMS_AGENT_SCHEDULE_CALLER_REQUIRED` | 403 | `POST /schedules/stale-case-check` was reached by a caller that is not the platform scheduler for its schedule. | no | Nothing: only the scheduler calls it. |
| `HEALTHCARE_CLAIMS_AGENT_AUTO_SUBMIT_DENIED` | 403 | `mc_approved` is `false`. | Send `true` once the draft is approved. |
| `NOT_FOUND` | 404 | No approved case, or no approved draft with this id on the case. | Approve the draft proposal, or correct the id. |
| `INVALID_STATE_TRANSITION` | 412 | The case is closed, or this draft's submission is already approved. | None. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | A read failed. | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | The proposal was not accepted as `pending`. | Send the call again. |

**Example**: `snippets/illustrative/submit-an-appeal.sh`

### `GET /stages/<stage>/transitions`

Lists the claim stages a claim at `<stage>` may advance to: every later stage in the order `claim_received`, `metadata_extracted`, `policy_validated`, `eligibility_verified`, `fwa_scored`, `decision_proposed`. Reads no records.

| | |
|---|---|
| Called by | operator |
| Needs | `PROJECT_VIEWER` in the project |
| Idempotent | yes |
| Limits | none |

**Output**

| Field | Type | Notes |
|---|---|---|
| `from` | string | Echo of the path. |
| `next_stages` | array of string | Empty for `decision_proposed`. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `BAD_REQUEST` | 400 | `stage` is not one of the six. | Use a listed stage. |

**Example**: `snippets/illustrative/list-stage-transitions.sh`

### `POST /schedules/stale-case-check`

The platform scheduler's daily stale-case check. Only the platform's scheduler reaches this route, once a day (UTC), for the schedule named `stale-case-check`; an operator or any other caller gets the answer an undeclared path gets, and it takes no role. A request that reaches the handler without that schedule as its caller is refused `403` before anything is read. It takes no body: the scheduler sends an empty one and anything sent is ignored.

| | |
|---|---|
| Called by | the platform scheduler |
| Needs | nothing from the caller; the install setting `scheduled_stale_case_check_enabled` must be on |
| Idempotent | yes, once its alerts are approved: a case already alerted for the same newest record is skipped. Until a checker approves an alert, a repeat call can propose it again. |
| Limits | reads up to 1,000 stored case records a call (5 pages of 200) within 20 seconds; re-reads at most 100 cases; proposes at most 50 alerts |

It reads the `scheduled_stale_case_check_enabled` setting first, on every call, together with `stale_case_days` (section 5). While the setting is off (the default) the answer is `{ "skipped": "disabled" }`. If the settings cannot be read, if the enable is not a boolean, or if `stale_case_days` is set but is not a whole number from 1 to 365, the answer is `{ "skipped": "settings_unavailable" }`. In both cases nothing is read and nothing is proposed. An unset `stale_case_days` is 30.

When it is on, it reads approved case records, keeping only each record's case id, state and time. A case is stale when its newest record is not `closed`, is at least `stale_case_days` old and is less than `stale_case_days` plus 30 days old; the 30-day window keeps the first call from queuing every old case at once. For each stale case it reads the case's records and its existing alerts again, decides on that current state, and proposes one alert through Maker-Checker, built from the current newest record. It skips a case that is now closed, no longer old enough, past the window or already alerted for the same newest record (the same case id and record time). If a re-read fails, the run stops with `stopped` `reread_failed` and proposes nothing from the first read.

The alert is the proposal. It sends no message, calls no model and calls no outside host. It writes nothing on its own authority and approves nothing. An alert is a record of type `stale_case_alert` (section 3); it appears in no claim or case route.

It tries to emit one audit event per call, with the schedule name, the outcome and counts only (no case id, no state, no text). The platform does not accept extension audit events yet, so the response carries `audit: "failed"` and no event is written until it does. The failure does not undo the run.

**Output**

| Field | Type | Notes |
|---|---|---|
| `skipped` | string | `disabled` or `settings_unavailable`. Present instead of `ran`. |
| `ran` | boolean | `true` when the check ran. |
| `records_read` | integer | Case records and alert records read, including the re-reads. |
| `proposals` | integer | Alerts proposed, 0 to 50. |
| `alerts` | integer | Equal to `proposals`. |
| `stopped` | string or null | The bound that ended the run early: `page_cap`, `time_budget`, `proposal_cap`, `reread_cap` or `reread_failed`; `null` when it finished. The next day's call continues. |
| `audit` | string | `failed` when the audit event could not be emitted; absent otherwise. |

**Errors**

| Code | Status | When | What to do |
|---|---|---|---|
| `HEALTHCARE_CLAIMS_AGENT_SCHEDULE_CALLER_REQUIRED` | 403 | The caller is not the platform scheduler for the `stale-case-check` schedule. | Nothing: only the scheduler calls this route. |
| `COLLECTION_MISSING` | 409 | The claims collection does not exist in the project. | An operator creates it in the Console (Data > Collections). |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | The page read failed. | The next scheduled call continues. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | A proposal failed. Alerts proposed before it stay proposed. | The next scheduled call continues. |

## 3. Tables

### The collection the routes write

All records are in `_ext_healthcare_claims_agent.claims`. Each approved proposal adds a record with a gateway-assigned `id`. Write: only through an approved proposal. Read: through the routes in section 2, approved records only. Delete: through the erase route. No expiry. The extension defines no index. A read returns at most 500 records on a list and builds a state from up to 1000.

Every record has `record_type`. Every record but a `stale_case_alert` also has `created_at` (ISO 8601 timestamp, not null).

**`record_type` = `claim`**

| Field | Type | Nullable | Meaning |
|---|---|---|---|
| `source` | string | no | `fwa` or `adjudicate`. |
| `claim_id`, `form_type`, `payer_id`, `billing_npi` | string | no | |
| `stage` | string | no | `fwa_scored` or `decision_proposed`. |
| `total_amount` | integer | no | Minor units. |
| `currency` | string | no | |
| `icd10`, `cpt_hcpcs` | array of string | no | |
| `fwa_score` | number | no | 0 to 100. |
| `fwa_decision` | string | yes | `clean`, `suspect` or `high_risk`. `fwa` records only. |
| `recommended_outcome` | string | yes | The model's: `approve`, `deny`, `pend` or `refer_to_reviewer`, floored to `pend` when it was `approve` and an anomaly exists. `fwa` records only. |
| `decision` | string | yes | `approve` or `refer_human`. `adjudicate` records only. |
| `structural_anomaly_count` | integer | no | |

**`record_type` = `stale_case_alert`**

Proposed only by the scheduled stale-case check. It is not case-linked and has no `created_at`: it holds no payer text, claim narrative, patient or diagnosis data, and no claim, provider or document id.

| Field | Type | Nullable | Meaning |
|---|---|---|---|
| `case_id` | string | no | The stale case. |
| `flagged_case_state` | string | no | The case state of the newest record when it was flagged. |
| `flagged_created_at` | ISO 8601 timestamp | no | The `created_at` of that newest record. One alert exists per `case_id` and `flagged_created_at`. |
| `flagged_at` | ISO 8601 timestamp | no | When the check proposed the alert. |
| `days_stale` | integer | no | Whole days between the flagged record and the check. |

The erase route removes records by claim id. An alert carries the claim id of its case, so that route removes the claim's alerts with its other records. A case record that has no claim id gets no alert.

**Case-linked records** (`record_type` `case`, `coding_suggestion`, `denial_classification`, `appeal_draft`) all carry:

| Field | Type | Nullable | Meaning |
|---|---|---|---|
| `case_linked` | boolean | no | `true`. |
| `case_id`, `claim_id`, `provider_id`, `claim_type` | string | no | |
| `clinical_doc_refs` | array of string | no | |
| `opened_at` | ISO 8601 timestamp | no | |
| `case_state` | string | no | The state this record moved the case to. |

and, by type:

| `record_type` | Extra fields |
|---|---|
| `case` | `event` (`opened`, `closed` or `appeal_submitted`); `outcome` (`paid`, `denied_final` or `withdrawn`, on `closed`); `appeal_draft_id` (on `appeal_submitted`). |
| `coding_suggestion` | `suggestions` (array of `code`, `code_type`, `confidence`, `source_doc_ref`), `model_provenance`, `generated_at`. State `coding_review`. |
| `denial_classification` | `denial_code`, `classification`, `recommended_action`, `model_provenance`, `classified_at`. State `denied`. |
| `appeal_draft` | `appeal_draft_id`, `appeal_body`, `clinical_doc_citations`, `payer_rule_citations`, `model_provenance`, `drafted_at`. State `appeal_review`. |

### SQL tables in the extension's own schema

None. Migration `003_drop_unwritten_tables` drops the seven tables that `001_initial` and `002_multi_payer_eligibility` created; no route read or wrote them.

## 4. Schedules

One.

| Name | When | Calls | Does |
|---|---|---|---|
| `stale-case-check` | once a day (UTC) | `POST /schedules/stale-case-check` | Proposes an alert for each case with no new record for `stale_case_days` days. Does nothing until `scheduled_stale_case_check_enabled` is turned on. |

An admin cannot pause, edit or delete the schedule; turning the setting off makes each call do nothing, and disabling or uninstalling the extension stops it.

## 5. Settings

Six project settings, all protected: a change needs a fresh step-up. The first two belong to the daily stale-case check. The other four govern `fwa`, `adjudicate`, the case routes and every route that calls the model; each request reads them fresh, and a request body never changes one. A setting nobody has set reads its default. A value that is not of its declared shape, or a read that fails, is never replaced by a default: those routes answer 503 `HEALTHCARE_CLAIMS_AGENT_SETTINGS_UNAVAILABLE`, and nothing is sent to the model or proposed.

| Key | Type | Default | Range | Meaning |
|---|---|---|---|---|
| `scheduled_stale_case_check_enabled` | boolean | `false` | | When on, the daily check reads up to 1,000 stored case records and proposes at most 50 alerts a day, one per stale case, for a reviewer to approve. It sends no message and calls no model. While off, or while the setting cannot be read, the check does nothing. |
| `stale_case_days` | integer | 30 | 1 to 365 | A case that is not closed is flagged once its newest record is at least this many days old. To keep the first run from flooding the review queue, only a case whose newest record is less than this many days plus 30 days old is flagged. A value outside the range, or not a whole number, stops the check until it is corrected. |

| `enabled_claim_types` | list | `["CMS-1500"]` | any of `CMS-1500`, `UB-04`, `837P`, `837I`, `837D` | The claim types accepted. `fwa` and `adjudicate` refuse a claim, and `POST /cases` refuses a case, whose type is not on the list: 409 `HEALTHCARE_CLAIMS_AGENT_CLAIM_TYPE_NOT_ENABLED`, nothing sent to the model, nothing proposed. A case already open keeps working. `837D` applies to claims only; a case cannot be opened for it. An empty list refuses every type. |
| `inference_models_allowlist` | list | `["phi-3-mini"]` | any of `phi-3-mini`, `mistral-7b` | The models the agent may call. If `default_inference_model` is not on the list, or the list is empty, every route that calls the model answers 409 `HEALTHCARE_CLAIMS_AGENT_MODEL_NOT_ENABLED` and nothing is sent. |
| `default_inference_model` | enum | `phi-3-mini` | `phi-3-mini`, `mistral-7b` | The one model every call uses. Both are hosted by the platform. A request body cannot choose a model. |
| `audit_inference_execution_enabled` | boolean | `false` | | When on, each model call tries to emit one audit event with the model, the outcome and the tokens used, and no claim content. The platform does not store extension audit events yet, so no event is written until it does; a refused emit never changes the result. |

The request body cannot change the model or any setting.

## 6. Events the extension writes

None are written yet. The daily stale-case check tries to emit one audit event per call, named `extension.healthcare-claims-agent.stale_case_check`, with the schedule name, the outcome (`ran`, `skipped` or `failed`), an optional reason, and the counts `records_read`, `proposals` and `alerts`. It carries no case id, state or text. The platform does not accept extension audit events yet, so the call fails, the response carries `audit: "failed"`, and no event is written until the platform accepts them.

## 7. Errors

Every failure the function returns has the body `{ "ok": false, "error": string, "code": string }`; `COLLECTION_MISSING` adds `"collection": string`. No error carries a `reason` field; where a code covers more than one condition, the section 2 entry of the route says which.

| Code | Status | When | A retry can succeed | What to do |
|---|---|---|---|---|
| `BAD_REQUEST` | 400 | A field is missing, mistyped or out of range, or a filter, `limit`, `cursor` or stage path value is invalid. The text names the field. | after the fix | Fix the named field. |
| `HEALTHCARE_CLAIMS_AGENT_ILLEGAL_STAGE_TRANSITION` | 400 | `fwa` or `adjudicate` with a `stage` at or past the stage the route produces. | after the fix | Omit `stage`. |
| `HEALTHCARE_CLAIMS_AGENT_AUTO_SUBMIT_DENIED` | 403 | `appeal/submit` with `mc_approved: false`. | with `true` | Send `true` once the draft is approved. |
| `NOT_FOUND` | 404 | No approved record has the id, or no approved appeal draft has the id on the case. The record may still be a pending proposal. | after approval | Have an admin approve the proposal in the approval queue, then retry. |
| `HEALTHCARE_CLAIMS_AGENT_CLAIM_TYPE_NOT_ENABLED` | 409 | `fwa`, `adjudicate` or `POST /cases` with a type not in `enabled_claim_types`. | after the setting changes | An admin adds the type to the setting. |
| `HEALTHCARE_CLAIMS_AGENT_MODEL_NOT_ENABLED` | 409 | A route that calls the model while `default_inference_model` is not in `inference_models_allowlist`. | after the setting changes | An admin puts the model on the list. |
| `COLLECTION_MISSING` | 409 | The documents collection `_ext_healthcare_claims_agent.claims` does not exist in the project. The body also carries `collection`. | after the fix | An operator creates the collection in the Console (Data > Collections), then call again. |
| `HEALTHCARE_CLAIMS_AGENT_ERASE_QUEUED` | 409 | An approval policy queued a delete during erasure; nothing was applied and the erasure is not complete. | after approval | Approve the queued change or lift the policy, then call again. |
| `INVALID_STATE_TRANSITION` | 412 | The case is closed, or the appeal draft's submission is already approved. | no | Open a new case. |
| `HEALTHCARE_CLAIMS_AGENT_ELIGIBILITY_QUORUM_INCOMPLETE` | 412 | `adjudicate`: a required payer has no acknowledgement. | after the fix | Add the acknowledgement or change `required_payers`. |
| `HEALTHCARE_CLAIMS_AGENT_CASE_ALREADY_OPEN` | 412 | `POST /cases`: an approved case has this id. | no | Use another `case_id`. |
| `HEALTHCARE_CLAIMS_AGENT_CLAIM_NOT_APPROVED` | 412 | The case's claim has no approved record. | after approval | Score or adjudicate the claim and approve it. |
| `HEALTHCARE_CLAIMS_AGENT_DENIAL_NOT_CLASSIFIED` | 412 | `appeal/draft`: the case has no approved denial classification. | after approval | Classify the denial and approve it. |
| `HEALTHCARE_CLAIMS_AGENT_EMPTY_CLAIM_LINE_ITEMS` | 422 | `fwa` or `adjudicate` with no line items. | after the fix | Send at least one line item. |
| `HEALTHCARE_CLAIMS_AGENT_AGENT_PROVENANCE_VIOLATION` | 422 | Coding: a suggested code has no source reference. Appeal draft: no clinical document or no payer rule cited. Nothing was proposed. | yes | Send the call again. |
| `INTERNAL_ERROR` | 500 | An unexpected failure in the function. | maybe | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_SETTINGS_UNAVAILABLE` | 503 | A route that scores, adjudicates, opens a case or calls the model could not read the install settings, or one is not valid. Nothing was sent to the model or proposed. | yes | Send the call again; if it persists, correct the setting. |
| `HEALTHCARE_CLAIMS_AGENT_INFERENCE_FAILED` | 502 | The model call failed. | yes | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_WRITE_FAILED` | 502 | A proposal failed, or its answer was not `pending`. Nothing was queued. | yes | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_READ_FAILED` | 502 | A read of approved records failed. | yes | Send the call again. |
| `HEALTHCARE_CLAIMS_AGENT_ERASE_FAILED` | 502 | A read or delete failed during erasure, or more than 5000 records exist. Records already removed stay removed. | yes | Call again; it continues. |
