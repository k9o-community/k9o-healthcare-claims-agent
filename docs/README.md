# Healthcare Claims Agent

The Healthcare Claims Agent runs on your project's operator API: you send it a claim or a case, it asks a platform-hosted model to score the claim for fraud, waste and abuse (FWA), suggest codes, classify a denial or draft an appeal, and it queues each result as a proposal that an admin approves in the platform approval queue before it becomes a record. It adds routes for FWA scoring, payer-eligibility adjudication, per-claim case files, ICD-10-CM and CPT/HCPCS coding suggestions, denial classification, appeal drafting and erasure of one claim's records. It connects to no system outside the platform.

This page is for the evaluator and the integrator. The task-by-task path is in [usage-guide.md](usage-guide.md). Every route, record, setting and error is in [api-reference.md](api-reference.md).

## Contents

1. [Quick start](#1-quick-start)
2. [What it does and does not do](#2-what-it-does-and-does-not-do)
3. [Requirements](#3-requirements)
4. [Install and configure](#4-install-and-configure)
5. [Troubleshooting](#5-troubleshooting)
6. [What it stores and where it sends data](#6-what-it-stores-and-where-it-sends-data)
7. [Limits](#7-limits)
8. [Placeholders](#8-placeholders)
9. [Where to go next](#9-where-to-go-next)

## 1. Quick start

The first call is `POST /claims/<claim-id>/fwa`. It needs the following in place.

- **The extension is installed and enabled** in the project (section 3). The routes answer only in that project.
- **An operator token with `PROJECT_EDITOR`**, sent as `Authorization: Bearer`. Export it as `K9O_OPERATOR_TOKEN`.
- **An admin** of the same project, who approves each proposal in the platform approval queue (the Approvals page of the Console).
- **The collection the agent proposes into**: `_ext_healthcare_claims_agent.claims` (section 6). The manifest grants the extension `documents` propose, read and delete on it. It holds no records until a proposal is approved, and reads return approved records only.
- **The environment variables set:** `K9O_GATEWAY_URL`, `K9O_PROJECT_SLUG` and `K9O_OPERATOR_TOKEN` ([section 8](#8-placeholders)).

`POST /claims/<claim-id>/fwa` requires the claim id in the path and, in the body, `form_type`, `billing_provider_npi`, `payer_id`, `primary_diagnosis_code` and `line_items` (at least one line, each with `line_number`, `procedure_code`, `diagnosis_codes`, `units`, `charge_amount`, `service_date` and `rendering_provider_npi`). The fields, the answer and the errors are in [api-reference.md](api-reference.md#post-claimsclaim-idfwa). The usage guide walks the first task step by step: [Score a claim and read the proposal](usage-guide.md#1-score-a-claim-and-read-the-proposal).

Make the first call:

Illustrative: shows the shape of the call. Replace the placeholders for your project.

```sh
#!/bin/sh
# Fill <gateway-url> and <project-slug>; export K9O_OPERATOR_TOKEN with an operator token.
set -eu
BASE="<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api"
curl -sS -X POST "$BASE/claims/clm-2001/fwa" \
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
  ]
}'
```

The [usage guide](usage-guide.md) walks through each task, and [snippets/illustrative/score-a-claim.sh](snippets/illustrative/score-a-claim.sh) is the complete script for this call.

## 2. What it does and does not do

**It does**

- Takes one claim in the request body (`POST /claims/<claim-id>/fwa`), checks the NPI, ICD-10-CM and CPT/HCPCS codes for format, asks the model for an FWA score and queues a claim record proposal. The answer is `clean`, `suspect` or `high_risk`.
- Takes one claim and the payer eligibility acknowledgements in the request body (`POST /claims/<claim-id>/adjudicate`) and queues a decision proposal: `approve` or `refer_human`.
- Opens a case file for a claim, and queues proposals that move it through coding, denial, appeal and closure.
- Suggests ICD-10-CM and CPT/HCPCS codes for a case from the clinical document references you give it, and refuses a suggestion that cites no source reference.
- Classifies a payer denial into one of eight reasons and recommends `appeal`, `resubmit`, `accept` or `escalate`.
- Drafts an appeal letter that cites clinical document references and payer rule references, and refuses a draft that cites none of either.
- Reads approved claims and cases back, and lists the legal next claim stages.
- Removes every approved record of one claim (`DELETE /claims/<claim-id>/records`, project admin).
- Answers the platform's subject-erasure call (`POST /erasure`, platform only). The agent holds no email address and no platform user id in the claims collection it declares, so it cannot match an erased subject to a record and erases nothing there. The answer says so: `deleted` 0 and `not_found` 1, the claims collection `_ext_healthcare_claims_agent.claims`. Erase a claim's records with the `DELETE` route above.
- Once a day, when an admin has turned it on, proposes an alert for each case that is not closed and has had no new record for a set number of days (`POST /schedules/stale-case-check`, platform scheduler only). The alert holds the case id, its state, two times and a day count, and nothing else. The check reads approved case records, calls no model, sends no message and calls no outside host. It is off by default.
- Shows a Console page at `/extensions/healthcare-claims-agent/*`. It lists the approved claims (filter by stage) and the approved case records (filter by state), newest first, 50 at a time with a Show more button, and looks up one claim or one case by id. It reads only the four `GET` routes above, as the signed-in operator, and needs the project viewer role. It has buttons to open Approvals and the Audit log in the Console. It writes nothing: coding, FWA scoring, adjudication, denial and appeal calls stay API calls, and their proposals are decided in Approvals.

**It does not**

- Write anything on its own authority. Every route that creates or changes something queues a proposal and answers `queued`. Nothing is stored until an admin approves it in the platform approval queue. "Approved" means an admin approved the proposal there. It does not mean a person in a named role such as certified coder.
- Pull claims, EHR documents or eligibility responses from a source. It takes them from the request body. It has no clearinghouse, payer or EHR connection and no webhook route.
- Submit anything to a payer. `appeal/submit` records the submission as a proposal and transmits nothing.
- Hold the claim itself. It stores codes, ids, scores and enums. It does not store line items, a member id, the payer's denial text or the model's reasoning text. `member_id` is required when you open a case and is checked, then discarded.
- Read clinical documents. A document reference is an opaque string you choose. The model sees the reference text, not the document.
- Validate codes against a payer rule set, fee schedule or code table. It checks the format of an NPI (10 digits), an ICD-10-CM code and a CPT/HCPCS code only. It does not check an NPI check digit.
- Return `deny` as an adjudication decision. The decision rules produce `approve` or `refer_human`.
- Accept a model or a setting in the request. The model is the `default_inference_model` install setting (`phi-3-mini` until changed). A `model` field in a body is ignored.
- Let you change the prompts, thresholds or decision rules. They are fixed in the extension.
- Encrypt records itself. The daily check tries to emit one audit event a day with counts only; the platform does not accept extension audit events yet, so no event is written until it does.
- Keep any SQL table. Version 1.6.1 drops the seven tables earlier versions created, which no route read or wrote.

## 3. Requirements

| Need | Detail |
|---|---|
| Project | A project with the extension installed. The extension runs as one sandbox function, `bff`, on the Bun runtime. Version 1.8.0. |
| Caller | An operator token: the access token from a Console sign-in or from CLI device login. A personal access token is refused. Reads need `PROJECT_VIEWER`. Routes that run the model or propose a record need `PROJECT_EDITOR`. Erasure needs `PROJECT_ADMIN`. |
| Approver | An admin of the same project, working in the platform approval queue (the Approvals page of the Console). Under permissive governance one admin can approve alone. |
| Model | `phi-3-mini`, hosted by the platform, until an admin sets `default_inference_model` to `mistral-7b` (also platform-hosted) and adds it to `inference_models_allowlist`. |
| Vault, external accounts | None. |
| Permissions it holds | `documents` propose, read and delete on `_ext_healthcare_claims_agent.claims`; `ai` generate. It holds no table permission and no write, file, user or webhook permission. |
| To run the snippets | `curl`. |

## 4. Install and configure

Install the extension from the catalogue into the project. It has six project settings, all protected (a change needs a fresh step-up). Two belong to the daily stale-case check: `scheduled_stale_case_check_enabled` (off by default) and `stale_case_days` (whole days, 1 to 365, 30 when not set). Four govern the claim, case and model routes and are read fresh on every request: `enabled_claim_types` (CMS-1500 only until you add more), `inference_models_allowlist` and `default_inference_model` (`phi-3-mini` until changed) and `audit_inference_execution_enabled` (off). If they cannot be read, or one is not valid, those routes answer 503 and send nothing to the model. See [api-reference.md](api-reference.md#5-settings).

| Fixed behaviour | Value |
|---|---|
| Model | `default_inference_model` (`phi-3-mini` until changed) for every route that calls a model. |
| Model output cap | 2048 tokens (FWA, adjudication, coding), 1024 (denial), 4096 (appeal). |
| FWA band | score 70 or more is `high_risk`; 30 to 69, or any structural anomaly, is `suspect`; below 30 is `clean`. |
| Adjudication | `refer_human` when the score is 70 or more, when a structural anomaly exists, or when the total is above 10,000.00 in the claim currency and the claim has no `prior_auth_ref`; otherwise `approve`. |
| Unparseable model answer | FWA scores 50. Coding returns no suggestions. Denial becomes `other` with action `escalate`. |
| Score on the wire | 0 to 1. The model scores 0 to 100 and the routes divide by 100. |

## 5. Troubleshooting

| You see | Cause | Fix |
|---|---|---|
| `404` `NOT_FOUND` right after a successful call | The proposal is not approved yet. Reads return approved records only. | Have an admin approve it in the approval queue, then repeat the read. |
| `412` `HEALTHCARE_CLAIMS_AGENT_CLAIM_NOT_APPROVED` on coding or denial | The case's claim has no approved record. | Score or adjudicate the claim and approve the proposal. |
| `412` `HEALTHCARE_CLAIMS_AGENT_DENIAL_NOT_CLASSIFIED` on an appeal draft | No approved denial classification for the case. | Classify the denial and approve it. |
| `412` `INVALID_STATE_TRANSITION` | The case is closed, or the appeal draft was already submitted. | Open a new case. |
| `422` `HEALTHCARE_CLAIMS_AGENT_AGENT_PROVENANCE_VIOLATION` | The model's output cited no source reference or no payer rule. Nothing was proposed. | Send the call again. |
| `403` `HEALTHCARE_CLAIMS_AGENT_AUTO_SUBMIT_DENIED` | `mc_approved` was `false`. | Send `true` after the draft is approved. |
| `409` `HEALTHCARE_CLAIMS_AGENT_ERASE_QUEUED` | An approval policy queued a delete. Nothing was deleted. | Approve the queued change or lift the policy, then call again. |
| `503` `HEALTHCARE_CLAIMS_AGENT_SETTINGS_UNAVAILABLE` | The install settings could not be read, or one is not valid. Nothing was sent to the model or proposed. | Send the call again; if it persists, correct the setting. |
| `409` `HEALTHCARE_CLAIMS_AGENT_CLAIM_TYPE_NOT_ENABLED` | The claim or case type is not in `enabled_claim_types` (CMS-1500 only until you add more). | An admin adds the type to the setting. |
| `409` `HEALTHCARE_CLAIMS_AGENT_MODEL_NOT_ENABLED` | `default_inference_model` is not in `inference_models_allowlist`. | An admin puts the model on the list. |
| `502` `..._INFERENCE_FAILED`, `..._WRITE_FAILED`, `..._READ_FAILED`, `..._ERASE_FAILED` | The model call, a proposal, a read or a delete failed. | Send the call again. Erasure is safe to repeat. |
| No alerts although a case is old | The setting is off (the default), `stale_case_days` is set outside 1 to 365, the case is closed, its newest record is more than 30 days past the threshold, or the alert is still waiting for approval. | Check the two settings in section 4; approve pending alerts in the approval queue. |
| `400` `BAD_REQUEST` | A field is missing or out of range. The message names the field. | Fix the field. |

Every code, status and next step is in [api-reference.md](api-reference.md#7-errors).

## 6. What it stores and where it sends data

**One collection.** Every route writes to `_ext_healthcare_claims_agent.claims`, after approval. A record has a `record_type`: `claim` (an FWA or adjudication result), `case` (a case opened, closed or submitted), `coding_suggestion`, `denial_classification` `appeal_draft` or, from the daily check, `stale_case_alert` (a case id, a state, two times and a day count). Each approved proposal is a new record; a case changes state by adding a record, and a read returns the newest. The fields are in [api-reference.md](api-reference.md#3-tables).

**What a record holds:** claim id, form type, stage, payer id, billing NPI, charge total (integer minor units) and currency, the ICD-10-CM and CPT/HCPCS codes, FWA score and band, the count of structural anomalies; for a case, the case id, claim id, provider id, claim type, the clinical document references, state and times; for coding, each code with its type, confidence and source reference; for a denial, the denial code, classification and action; for an appeal, the whole letter and its citations. These are health-related data.

**What it does not hold:** member id, line items, the payer's denial text, the model's reasoning, the explainable-factor text, or any free text you type, except the appeal letter, which is stored whole because the approver ratifies it and `appeal/submit` reads it back. The response of a route can return text that is not stored (the FWA `narrative` and `anomalies`, the coding `explainable_factor`).

**Tables.** None. Migrations 001 and 002 created seven tables in the extension's own schema that no route read or wrote; migration 003 drops them, and the extension holds no table permission.

**Retention.** The extension sets no expiry. Records stay until you erase the claim.

**Erasing a person's data.** Records are keyed by the claim id you chose, not by an email address or a platform user id, so the platform's subject-erasure process cannot find a person's records by itself. When it runs, it calls `POST /erasure`; the agent answers `status: done` with `deleted: 0` and `not_found: 1` (the claims collection `_ext_healthcare_claims_agent.claims`, declared `external`), so the receipt shows that nothing was matched. Erase each claim of that person with `DELETE /claims/<claim-id>/records`.

**Where it sends data.** To the gateway only: reads, deletes, proposals and model calls go to the platform's own services. Prompts go to the platform-hosted model the `default_inference_model` setting names (`phi-3-mini` until changed; `mistral-7b` is also platform-hosted). A prompt carries the payer id, billing NPI, codes, dates, charges and, for coding and appeals, your document references and the denial text you send. The extension calls no external host, so there is nothing to allow-list.

## 7. Limits

| Limit | Value |
|---|---|
| Ids (`case_id`, `claim_id`, `member_id`, `provider_id`, `appeal_draft_id`, path ids) | 1 to 128 characters |
| `line_items` | up to 200 items |
| Line `procedure_code`, `service_date`, `rendering_provider_npi`, `primary_diagnosis_code`, `billing_provider_npi` | 1 to 32 characters |
| `payer_id` | 1 to 64 characters |
| `prior_auth_ref` | 1 to 128 characters |
| Line `diagnosis_codes` | up to 12 codes; `modifiers` up to 4 of 1 to 8 characters |
| `eligibility` and `required_payers` | 1 to 3 entries, no repeated role |
| `clinical_doc_refs` | 1 to 50 references of 1 to 256 characters |
| `payer_rule_refs` | 1 to 20 references of 1 to 256 characters |
| `denial_code` | 1 to 64 characters |
| `denial_text` | up to 2000 characters |
| List page size | `limit` 1 to 500, default 50 |
| Records read to build a claim, case or appeal state | up to 1000 matching records (5 pages of 200) |
| Daily stale-case check | reads up to 1,000 stored case records a day (5 pages of 200, within 20 seconds), re-reads at most 100 cases and proposes at most 50 alerts |
| Erasure | up to 5000 records per call; call again for more |

The extension sets no rate limit and no body-size cap of its own.

## 8. Placeholders

| Placeholder | Meaning |
|---|---|
| `<gateway-url>` | The address of your gateway, with scheme. |
| `<project-slug>` | The slug of the project the extension is installed in. |
| `K9O_OPERATOR_TOKEN` | Environment variable holding an operator token (a JWT). Snippets send it as `Authorization: Bearer`. |
| `<appeal-draft-id>` | The `appeal_draft_id` returned by an appeal draft. |

The snippets read these environment variables:

| Variable | Value |
|---|---|
| `K9O_GATEWAY_URL` | `<gateway-url>` |
| `K9O_PROJECT_SLUG` | `<project-slug>` |
| `K9O_OPERATOR_TOKEN` | The operator token. |

Routes are served under `<gateway-url>/@<project-slug>/extensions/healthcare-claims-agent/api`.

## 9. Where to go next

- [usage-guide.md](usage-guide.md): the tasks an operator does, start to finish.
- [api-reference.md](api-reference.md): every route, record, setting and error.
