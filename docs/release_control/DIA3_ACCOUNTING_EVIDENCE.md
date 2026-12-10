# DIA3c — atomic accounting and trusted execution evidence

## DIA3c.1 — observational attempt identity (implemented candidate)

One unattended attempt per accepted source/policy simulation, not per retry.
`DialogueAttemptReadiness.inspect_attempt` is deliberately non-production,
metadata-only and explicit-scope. It accepts exact journal sequence/revision,
replays the canonical journal and checks current policy, membership, grant,
source version and runtime limits. Only policy_checked automatic modes qualify;
suggest remains manual review. SHA256 over a domain-versioned server-derived
tuple (actor, room, policy row/revision, run, source/version, grant, script, purpose)
is stable for this run, different for different runs. Sequence is an observed CAS
value, not part of the attempt identity. Existing ledger fingerprint is checked
without a time window. Snapshot has paid_authorized? and send_authorized? false.
Synthetic settled zero-cost reservation regression checks that the same attempt remains blocked after the ordinary 60-second cooldown; no new reservation. No actual dispatch, token, provider, facts, write or permit. Global quota and legacy
budget gate are NOT established by this read-only check.

## DIA3c.2a — synthetic atomic claim / durable attribution candidate

2026-12-10 — DIA3c.2a synthetic atomic accounting claim implemented: additive nullable historical dialogue_simulation_id on canonical ai_usage_reservations (unique partial index, purpose/identity constraint, no FK/cascade/backfill); one INSERT is claim + reservation. Test-only explicit scope/confirmed entry, room lock then existing global ledger advisory lock, canonical readiness rederived inside locks, stable server-derived request key, permanent collision refusal, existing legacy/global/daily/room/outstanding limits; no provider handle or paid/Send permit. Two service regressions written for rollback, duplicate, cap, edit; R1 PG18 eleven-version roundtrip extended. New migration/schema dump and exact CI NOT_RUN. Writer audit confirms policy/consent-event/journal, goal/instruction controller and KnowledgeAssets use room lock; PersonalEnablement uses user lock; manual context consent and message update/delete lack common room lock; Participant callbacks are not synchronization. Manual generation uses canonical ledger, no comprehensive inverse-order proof. Thus real dispatch remains BLOCKED. Next DIA3c.2b independent PG18 claim contention/rollback proof and complete dependency writer synchronization; no production/development accounting claim. Previous ecf0c8c7 process proof closed; e6854349 Rails + six drills + five workflows PASS at previous inspection, full Chrome still pending, latest 67ee01da security/locale/Compose PASS, remaining CI pending.

The reservation row itself is the durable claim; the historical run ID is immutable
and unique, not a cascading foreign key. No second accounting table. Migration
20261210230000 is additive and leaves old balances/holds untouched.
The new API is test-only, never callable in development or production, and
returns no settlement/dispatch handle. It does not establish real authorization.

## DIA3c.2b.1 — independent process harness candidate

2026-12-10 — DIA3c.2b.1 independent PG18 claim harness implemented: new auto_limited revision/grant, crash after uncommitted hold and rollback/visibility, two independent contending DB sessions and exactly one reservation, no source/journal/notification changes. NOT_RUN. Remaining DIA3c.2b.2: room-first claim vs ledger-first ordinary reserve INSERT FK lock inversion is a potential hazard, not an observed deadlock. Resolve compatible lock hierarchy and unsynchronized dependency writers before real authorization; mixed manual/automatic concurrency proof required. No provider/Send.

## DIA3c.2b.2a — shared reservation lock order candidate

2026-12-10 — DIA3c.2b.2a shared reservation lock hierarchy implemented: both ordinary reserve! and test-only claim acquire fresh room FOR UPDATE, actor FOR NO KEY UPDATE, then canonical global advisory lock; parent FK checks no longer first acquire room/user while holding global lock. PersonalEnablement canonical user lock conflicts with claim lock. Settlement remains ledger-only, immutable scope. Mixed PG18 drill now requires two claimants and one manual reservation waiting on parent room, parent can still acquire advisory lock, then one attributed hold + one ordinary hold; added ordinary rollback test. NOT_RUN. Potential inversion addressed in these entry points; broader writer/caller and delete-order proof still open. Exact b0828b25 job149070003303 PASS eleven-version migration roundtrip and all seven process markers incl CLAIM_CRASH_ROLLBACK and CLAIM_CONCURRENT_SINGLE_HOLD; Rails step job149070003480 SUCCESS, six migration jobs SUCCESS, security/locale/Compose SUCCESS, full Chrome/image/focused pending at inspection. Close exact claim process proof; schema dump still pending. Next DIA3c.2b.2b consent/source/membership dependency synchronization and pre-dispatch gates; no production claim, provider or Send.

## DIA3c.2b.2b — existing dependency row synchronization candidate

2026-12-10 — DIA3c.2b.2b existing dependency row synchronization candidate: synthetic claim now locks current membership, manual context consent, goal and exact source metadata rows FOR SHARE after room/user and before global ledger, then rederives canonical readiness. This serializes normal row update/delete even without common room lock; no body loaded by lock queries. Extended PG18 drill with independent source edit and manual context revoke races: writer holds row, claimant waits, writer commits, stale claim denied/no hold; regrant requires fresh policy/grant before later claim. NOT_RUN. Remaining: comprehensive caller/delete ordering and instruction/knowledge dependency writer audit, explicit pre-provider/pre-Send revalidation and live ambiguity/reconciliation; production still hard-disabled. No new migration. Next DIA3c.2b.2c finish dependency/order proof and readiness gate design, then DIA3c.3 trusted evidence. Canonical schema from exact completed CI logs still pending (jobs149070003480/149068487103 log API 404 while running).

## DIA3c.2b.2c — post-claim observation candidate

2026-12-10 — DIA3c.2b.2c bounded implementation: selected instruction/knowledge metadata row locks before global ledger; canonical policy dependency check factored without weakening pre-reservation limits. Test-only post-claim observation rederives run/grant/source/policy/fingerprint and matches durable hold, counts existing hold without charging again, rejects uncertain/settled/expired/stale; even observed valid reserved hold returns dispatch_unproven, no fingerprint/permit/retry/release. Two regression tests written NOT_RUN. Remaining live dispatch ambiguity/reconciliation and comprehensive deletion/caller-order proof explicitly blocked, no actual dispatch/Send. Next independent DIA3c.3 trusted evidence/structured output, still offline. Exact b0828b25 6/6 SUCCESS Rails989/18441/0/0/3 Chrome260/6802/0/0/0; schema 2026_12_10_230000 restored verbatim from main job149070003480, only attribution column/index/check and version differ. Exact 51e48904 PG18 job149073099178 all ten markers PASS (mixed ledger, source edit, context revoke), eleven-version roundtrip and six migration jobs PASS, Rails step149073099364 SUCCESS. Focused Chrome job149073098457 FAIL 116/4176/1/0/0: AiCompactResponsiveSystemTest mobile_task_sheets line96 expected #ai-draft-panel[open]; root unknown, separate regression gate. No UI modified.

## Live activation gates (BLOCKED; not an independent offline implementation prerequisite)

A reserved hold is not proof of an unsent call. A crash between external dispatch and durable acknowledgement is ambiguous; preserve the full hold and quarantine, never retry using a new key. A future dispatch record must transition atomically before provider I/O and reconcile provider identity/charge independently; no DB transaction across network I/O. Revalidate exact source/consent/policy/dependency versions before provider and before Send. Room/account deletion and arbitrary nested caller locks still require proof; current synthetic code must not be activated. The post-claim observation is not a live authorization token.


- Reuse PostgreSQL ledger, no parallel balances. Establish one lock hierarchy:
  room row before global ledger advisory lock for dialogue paths; audit every
  other writer first for inverse order and unprotected membership/context/goal/
  knowledge/personal-policy mutations. Room lock alone is insufficient.
- Add a durable unique attempt identity linked to the immutable run and ledger
  reservation (not just a 60-second dedupe). Exact sequence, source, policy,
  consent, current dependency receipts and limits rederived inside transaction.
  Do not accept caller-supplied hashes or a readiness result as permission.
- Atomically persist claim and reservation or neither; test independent processes,
  duplicate delivery, stale scope, global quotas, zero-cost turns, overage and
  rollback. Unknown billing remains reserved/uncertain across revocations,
  periods and retries. No automatic refund, blind retry or new request ID.
- External provider dispatch must not be inside a database transaction. Define
  explicit claim/dispatch ambiguity, reconcile before any repeat, separate
  pre-provider and pre-Send revalidation; no execution until gates accepted.

## DIA3c.3a — canonical evidence observation candidate

2026-12-10 — DIA3c.3a canonical source evidence observation implemented: test-only scoped run/revision/sequence/policy_checked, exact current grant/eligibility/expiry, canonical ConversationCoverageSnapshotV2 + ReplyContextBuilder exact inbound selection, actor's own latest EvidenceReviewRecorderV1 stance only, HMAC binding current source/content versions, coverage/grants, instruction/knowledge receipts and review identity. Two fresh captures must agree; revalidation rebuilds, no text/permit/fact verification, no other participant review, writes or provider. Two regression tests written NOT_RUN: acknowledge/dispute/withdraw, stale version and same-timestamp body mutation, revoked/regranted scope. Prior journal has timestamp only; cannot claim original body at journal creation if direct timestamp-bypassing mutation preceded first observation. Whole-history bounded coverage may conservatively invalidate on unrelated messages; observation is not an atomic live gate. Next DIA3c.3b strict typed structured output / safe handoff; semantic fact mapping and live authorization remain blocked. Exact a2a7c3b3 6/6 SUCCESS, Rails992/18473/0/0/3 Chrome260/6802/0/0/0, focused116/4190/0/0/0 (jobs149078783118/149078781826), prior mobile regression did not reproduce in both suites; root cause unknown, exact gate PASS. PG18 job149078783154 ten process markers and eleven-version roundtrip PASS. Exact 67ee01da 6/6 SUCCESS too; close historical CI checks, retain prior failure history.

## DIA3c.3b — strict structured output candidate

2026-12-10 — DIA3c.3b strict synthetic structured output implemented: bounded JSON v1, duplicate-key/unknown-field rejection, exact script fact IDs, explicit unknown/inferred/source_reported states, typed bool/null, exact canonical M<id> reference, only allowlisted action/risk flags. No verified state, prose or tool/Send action accepted. Revalidates canonical evidence before/after; model booleans and citations never populate trusted facts; canonical script evaluated with empty trusted map, only ask_planned metadata or handoff, conservative risk priority. Two regression tests written NOT_RUN. No actual provider/parser adapter, persistence, semantic fact verification or dispatch. Next DIA3c.3c independently grounded semantic fact binding and versioned reviewer-approved fact map (not a personal stance), or conservative explicit human handoff where mapping absent; review proof and remaining live gate must stay separate. DIA3c.3a exact CI still pending at inspection; no inherited PASS.

## DIA3c.3c — explicit human handoff candidate

2026-12-10 — DIA3c.3c conservative explicit human handoff implemented: no independent semantic verifier for arbitrary user scripts exists, so never populate trusted fact map or falsely approve commitments. Test-only exact scope/confirmed owner, room/user/membership/context/source locks, canonical raw structured output revalidation, one CAS terminal escalation in existing journal (ask_planned also handoff, no question sent), repeat/stale rejected, existing uncertain hold retained. Two regressions written NOT_RUN. No new truth store, migration, UI, provider or Send. Independent semantic verification remains a live activation blocker, not silently completed. Next DIA4a offline pause/stop/human takeover and queue invalidation; real Auto Reply remains blocked. DIA3c.3a Rails step149108487385 SUCCESS and six migration jobs SUCCESS; exact full CI and DIA3c.3b CI pending at inspection.

## Remaining independent semantic verification requirements (BLOCKED)

- Synthetic script booleans, a SHA digest, model assertions, generated prose
  and simulated validation are never factual evidence or Send authority.
- Reuse existing canonical authorized source/compiler/evidence-review paths;
  bind verified evidence to exact source version, actor/room, current
  consent and applied instruction/knowledge receipts. Audit their actual
  synchronization and provenance; do not invent a second truth store.
- Require typed structured result, required facts and explicit unknown/
  inference vs verified fact. Reject stale, foreign, revoked or ungrounded
  evidence; escalate unapproved commitments, payment/refund, missing facts,
  human takeover and exhausted limits. No automatic Send in DIA3c.
- Provider/production/paid/owner acceptance are separate later proof gates.
