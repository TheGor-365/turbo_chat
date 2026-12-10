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

## DIA3c.2 — pending atomic claim / durable attribution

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

## DIA3c.3 — pending trusted evidence / output contract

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
