# CURRENT — Turbo Chat
22.12.2026. One active branch: main. **Next P1-A** — production-authorized bounded AI Dialogue (default OFF). Owner target: paid small-business pilot by 01.01.2027, mandatory real auto-replies. See [LAUNCH_PILOT](LAUNCH_PILOT.md). Full [COMMERCIAL_MVP](COMMERCIAL_MVP.md) remains backlog.

## CLOSED (do not repeat)
- Remote main fast-forward b08ef33 → [e0b8d3a](https://github.com/TheGor-365/turbo_chat/commit/e0b8d3adc1d67ba1cdeae99b426c62f29197064a); 6/6 code CI (Baseline 51102141519, focused 51102141414, security 51102141275, locale 51102141485, Compose 51102141649, image 51102141700). 19 drafts closed, 0 open; refs retained. [Archive decision](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7957999016).
- Railway R0 deployment 5dde5923-237c-4c58-9d6a-10646b3c530d SUCCESS on e0b8d3adc1d67ba1cdeae99b426c62f29197064a; [URL](https://turbo-chat-web-production.up.railway.app/); web/PG/Redis 1/1, /up, /, login 200; signup 404 by policy, 22 migrations. No fresh snapshot on plan, owner explicitly authorized update of reproducible test data; no real-data risk acceptance. Prod authenticated real workflow still open.
- Local owner terminal 22.12: verified Git bundle and patch backup; schema local hash efaca31d = backup commit d23edd34 schema; main schema differs. Unique commit schema-only, not merged. LOCAL_MAIN_SYNC_COMPLETE: e999a846, clean, 0/0, p4 detached 64472823 preserved. No local DB/container changes. Later docs/CI commits use normal ff-only when local code needed; no repeat backup or repo consolidation.
- [e999a846](https://github.com/TheGor-365/turbo_chat/commit/e999a846472b939389dac6dcd731cec2f14ab7db) docs-only vs deployed code; main push Baseline/security/image green. Full old checkpoint: [history](https://github.com/TheGor-365/turbo_chat/blob/e0b8d3adc1d67ba1cdeae99b426c62f29197064a/docs/release_control/CURRENT.md).

## ACTIVE — P1-A
Read relevant AGENTS/EXECUTION then P1-A; implement canonical live bounded ingress/activation/claim, default OFF, not just lift test guards. Inspect DialogueTransactionalEventProducer, DialoguePolicyStore, DialogueProductWorker/Runner, grant/journal/ledger and message creation. Determine smallest additive diff & tests. No paid request/auto Send authorization now. Real provider/Send P1-B follows. Keep prior C2-VIS-01 scoped local proof pending if relevant to changed product UI; historic acceptance not to repeat.
 
## Blocking commercial release (not independent coding)
Production C2 test-only path, actual provider/Send/quote verification, payment/KYC/payout unverified, cohort isolation/access/recovery, real-data backup & privacy/support. Current billing absent. Priority per LAUNCH_PILOT. Do not market unavailable features.

## Owner action
None for Git/local consolidation. External: verify bank/merchant route and identify first qualified pilot business; no secrets in repository. Ask only for decisions/access/approved spend when needed. 
