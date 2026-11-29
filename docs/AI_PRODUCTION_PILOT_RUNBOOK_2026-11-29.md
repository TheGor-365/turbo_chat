# AI Production Pilot — release runbook
Date: 2026-11-29. Draft PR #21. Status: release preparation, NOT authorized for deployment.

## Release gates
- All five workflows green on exact release SHA; verify migrations on a disposable database and upgrade drills.
- Review stacked PR #20/#21 dependencies and target branch before merge; no merge/deploy in this checkpoint.
- Confirm Railway service, environment, current release SHA, persistent attachment volume, PostgreSQL/Redis and backup/restore evidence.
- Review production egress, provider data-processing terms and explicit user disclosure; store:false is not a retention guarantee.
- Verify parameter redaction, direct HTTP denial, pilot account IDs, no automatic dispatch and shared budget. No real secrets or message bodies in repository/logs.
- Confirm external provider account spending controls separately; app ledger is not a hard provider cap.

## Phase A — dark release
Deploy only after release gates and operator approval. Preserve existing configuration and data; backup DB and attachment volume, record previous image/commit and verify restoration path. Apply additive migration with AI disabled. Check /up, login, private room, normal chat, attachments, WebSocket, Redis rate limiting. Verify operation_fingerprint column/index. Do not downgrade schema automatically.

## Phase B — restricted pilot (operator approval)
Set XAI_PRODUCTION_ENABLED=0 initially. Configure XAI_API_KEY as secret through hosting secret settings, never print it. Set XAI_PRODUCTION_USER_IDS to explicit verified persisted account IDs (comma-separated digits); no wildcard. Set XAI_DRAFT_GENERATION_ENABLED=1, XAI_CONTEXTUAL_DRAFT_ENABLED=1 and XAI_ANSWER_GENERATION_ENABLED=1 only for selected modes; synthetic/legacy task/reply flags remain off. Enable global flag last, with operator authorization. Verify new revision healthy and only pilot accounts receive paid endpoints. Nonpilot and personal OFF cannot reserve budget or call provider. Do not infer pilot IDs from development fixtures.

## Financial controls
Shared PostgreSQL ledger: reserve USD 0.10/request; user day 0.30, user month 1.00, room month 1.00, global month 2.00. Outstanding reserves persist; actual overage is recorded. Unknown outcomes retain reserve; do not blindly retry or clear uncertain rows. Existing limits are application guardrails, not prices or guaranteed external spend ceiling. Audit charges against provider records without recording raw prompts.

## User-driven live acceptance
Use synthetic business chat only, not real customer confidential material. User initiates each paid call manually; assistant does not initiate inference. Start B01 with a single request, record commit, mode, settings, source count, result status and cost. Verify meaning, negation, unapproved budget/deadline, no invented implementation/deployment. Continue B02/B03/A01/A02/A03/U01/U02/R01 only after reviewing prior results. Preview must cost zero. No message sent until manual Send. Stop at first privacy, financial or semantic failure; avoid repeated unchanged requests.

## Emergency stop / rollback
Disable XAI_PRODUCTION_ENABLED first; disable individual generation flags, restart/redeploy configuration as needed, verify subsequent paid endpoints deny access. Already dispatched calls may incur charges; do not erase ledger records. If normal chat is impaired, restore previous known-good image with AI disabled after checking schema compatibility. Restore DB/attachments only under separate approved recovery plan; do not automatically overwrite live data or delete budget evidence.

## Remaining blockers
Exact latest CI not confirmed at this checkpoint. Production HTTP negative-path tests, provider terms, real hosting configuration, backups, pilot IDs and deployment authorization remain to be verified. No deployment, migration against live DB or paid inference performed.
