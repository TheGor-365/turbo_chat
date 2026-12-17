# C1 — bounded isolated QA activation (owner-run)

## Latest checkpoint — F2.5b2 activation CLOSED / owner acceptance ACTIVE

2026-12-09 — owner terminal evidence F2_5B2_QA_ACTIVATION_PASS exact 64472823a00a6624190759cbf72e15aa8a90383d: six exact workflows success rechecked, QA_DELTA_PASS exact31 paths, QA_PREFLIGHT_PASS same original QA containers/image/mount and clean detached checkout, JS0.27s CSS3.32s QA_ASSETS_PASS, web-only restart /up200 (three transient curl56 errors recovered; cause not established). QA_NEW_SPROCKETS_IDENTITY_PASS CSS application-50c4852be46fbc78affa5ab6dd79733e410be9e4e6e9002a49afcce1999f0635.css pipeline=HTTP SHA256 6fc5128d415ffc4ac3da9b5a167d4ea499bccacc80d9797222ab4a2430c505f9; JS application-59af46cfe3c492554d4885b2ae5a6e1d18e22cc26f4003a2b5d4b6ee9337c7e9.js pipeline=HTTP SHA256 225c454821fec62e386a0004874c299b7ff466eb4ab897914d3db9c45fb5b374. Read-only aggregate parity turbo_chat_p4_clone: 52 messages, settled12 allocated=actual185715000 ticks, uncertain2 allocated2000000000 actual NULL, K1 V6/K2 V1 Private, legacy SHA256 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5 unchanged. Exact CI, activation and served identity CLOSED; no repeat absent drift. Docs-only 735cba13 comparison ahead1/behind0 four docs, runtime identical; its own release CI separate. ACTIVE changed-flow owner visual acceptance (not yet performed): room Header/current-room/grouped directory, compact controls, mobile 400x793 and desktop; existing owned group roster/invite picker without submission; guarded unsent navigation with existing EN QA corpus, no Send/provider/no persisted changes. Full UI01–UI11, production, paid and A4/A6 separate. Last verified local runtime 64472823. F2.5c only after scoped acceptance.

## Historical F2.5b2 activation procedure — EXECUTED / CLOSED — DO NOT RERUN

2026-12-09 — exact runtime 64472823a00a6624190759cbf72e15aa8a90383d 6/6 SUCCESS: [Baseline48371238694/job148543746190](https://github.com/TheGor-365/turbo_chat/actions/runs/48371238694/job/148543746190) Rails940/17813/0/0/3 expected skips, Redis2/6 Cable1/5, all six migration drills PASS; full Chrome256/5797/0/0/0. PrivateGroupJourney PASS 6.89s (native selected user, actual invite, pending denial, acceptance, live membership and leave/ACL); QA_PRIVATE_INVITE_GEOMETRY viewport1400x857, roster open/topLayer true, panel x551/y130/w320/h305.5, submit x812/y376.5/w44/h44 display:grid visibility:visible. Guarded switcher Cancel/discard/Back/no-write PASS 4.93s, active-Send/revoke PASS 2.68s, late-room stream replay PASS 4.42s, home group mutual dismissal PASS 2.14s. [Focused48371239005/job148543747828](https://github.com/TheGor-365/turbo_chat/actions/runs/48371239005/job/148543747828) 112/3185/0/0/0; Locale48371239014, Security48371238560, Compose48371238784, image48371238754 SUCCESS. All three prior regressions CLOSED; no re-diagnosis absent regression. Successful geometry/interaction confirms correction; precise prior failure mechanism not independently reproduced. Scoped automated evidence only; full UI01–UI11 matrix/owner visual/production/paid remain separate. Activation delta review CLOSED [PR checkpoint](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7561235751): local 64f73278..64472823 ahead9/behind0, exact31 paths; no schema/migrations/dependency/container changes. ACTIVE owner-run bounded activation on exact green 64472823, then changed-flow scoped acceptance. Last verified local 64f73278; no local activation, Send, provider, merge, deployment or spend performed. Documentation-only descendant may inherit runtime CI only with exact non-doc diff equality; release CI on new SHA remains separate.

Historical executed command below — DO NOT RERUN. Exact 31-path diff and served asset identity verified by owner terminal. Proceed only to scoped browser acceptance in C1_LOCAL_BROWSER_ACCEPTANCE.

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=64f73278991b9c74555fcf3f4727f1eefb5822d1
candidate=64472823a00a6624190759cbf72e15aa8a90383d
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test -z "$(git symbolic-ref -q HEAD || true)"
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
# Fail closed before any fetch/checkout/restart if exact CI is not green.
# No credentials are passed to the public read-only Actions API.
curl -fsS --connect-timeout 10 --max-time 30 \
  "https://api.github.com/repos/TheGor-365/turbo_chat/actions/runs?head_sha=$candidate&per_page=30" |
python3 -c 'import json,sys
expected = {"Baseline Rails CI", "AI Answer / Quiet Depth focused Chrome CI", "Locale YAML integrity", "Security audit", "Local Docker Compose smoke", "Production image build (no deploy)"}
runs = json.load(sys.stdin)["workflow_runs"]
sha = sys.argv[1]
latest = {}
for run in runs:
    if run["head_sha"] == sha and run["name"] in expected:
        if run["name"] not in latest or run["id"] > latest[run["name"]]["id"]:
            latest[run["name"]] = run
for name in sorted(expected):
    run = latest.get(name, {})
    print(name, run.get("status", "missing"), run.get("conclusion"), run.get("id", ""))
if set(latest) != expected or any(r["status"] != "completed" or r["conclusion"] != "success" for r in latest.values()):
    sys.exit("STOP: exact candidate CI is not 6/6 green")
' "$candidate"
echo F2_EXACT_CI_GATE_PASS
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
diff -u <(cat <<'ALLOWLIST'
app/assets/stylesheets/chat_g1_owner_b19.scss
app/controllers/messages_controller.rb
app/controllers/rooms_controller.rb
app/javascript/controllers/ai_context_studio_controller.js
app/javascript/controllers/index.js
app/javascript/controllers/private_group_details_controller.js
app/javascript/controllers/realtime_health_controller.js
app/javascript/controllers/room_switcher_controller.js
app/models/message.rb
app/models/room.rb
app/views/layouts/application.html.erb
app/views/messages/_pager.html.erb
app/views/rooms/index.html+turbo_frame.erb
app/views/rooms/index.html.erb
config/locales/ui.en.yml
config/locales/ui.es.yml
config/locales/ui.hy.yml
config/locales/ui.ru.yml
config/routes.rb
docs/AI_MVP_LIVE_STATUS.md
docs/qa/C1_LOCAL_ACTIVATION.md
docs/qa/C1_LOCAL_BROWSER_ACCEPTANCE.md
docs/release_control/CURRENT.md
test/controllers/messages_controller_test.rb
test/controllers/rooms_controller_test.rb
test/controllers/rooms_pagination_test.rb
test/integration/localized_message_bubble_contract_test.rb
test/models/message_test.rb
test/system/chat_realtime_system_test.rb
test/system/home_signal_deck_system_test.rb
test/system/private_group_journey_system_test.rb
ALLOWLIST
) <(git diff --name-only "$old" "$candidate" | LC_ALL=C sort)
echo QA_DELTA_PASS
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 52 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f' '2|1|f')
printf 'DB_BEFORE\n%s\n' "$before"
test "$before" = "$expected"
legacy_before=$(legacy_hash)
printf 'LEGACY_BEFORE=%s\n' "$legacy_before"
test "$legacy_before" = 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build && yarn build:css'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null http://127.0.0.1:3001/up
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
legacy_after=$(legacy_hash)
printf 'DB_AFTER\n%s\nLEGACY_AFTER=%s\n' "$after" "$legacy_after"
test "$after" = "$before"
test "$legacy_after" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
# Compare the live HTTP bytes to the new Rails/Sprockets pipeline.
assets=$(docker exec -w /app -e XAI_API_KEY= -e XAI_PRODUCTION_ENABLED=0 "$web" bin/rails runner 'require "digest"; %w[application.css application.js].each { |name| a = Rails.application.assets.find_asset(name) or abort("missing asset"); puts "QA_ASSET #{a.digest_path} #{Digest::SHA256.hexdigest(a.source)}" }')
mapfile -t asset_rows < <(printf '%s\n' "$assets" | grep '^QA_ASSET ')
test "${#asset_rows[@]}" = 2
for row in "${asset_rows[@]}"; do
  read -r tag path expected_sha <<< "$row"
  case "$path" in
    application-*.css) test "$path" != application-38b10b508473c804f17d395582b5bc69537ad9e975d972d593c4c246f7bd176f.css ;;
    application-*.js) test "$path" != application-28f682cd8df05542d13e67d952570a9dc1adbdc3be3035c6944ad660a02aaa44.js ;;
    *) echo "STOP: unexpected asset $path"; exit 1 ;;
  esac
  actual_sha=$(curl -fsS --max-time 30 "http://127.0.0.1:3001/assets/$path" | sha256sum | awk '{print $1}')
  test "$actual_sha" = "$expected_sha"
  printf 'QA_SPROCKETS_IDENTITY %s %s\n' "$path" "$actual_sha"
done
echo QA_NEW_SPROCKETS_IDENTITY_PASS
echo F2_5B2_QA_ACTIVATION_PASS
BASH
```

## Historical checkpoint — F2.5b1 scoped owner acceptance CLOSED

2026-12-09 — owner terminal F2_5B1_VISUAL_CORRECTION_ACTIVATION_PASS on exact 64f73278991b9c74555fcf3f4727f1eefb5822d1: exact hosted CI6/6 rechecked, twelve-file allowlist, original QA containers/mount, clean detached checkout, JS0.20s CSS3.06s, web-only restart, /up200 after three transient curl56 startup errors (cause not proved). QA_NEW_SPROCKETS_IDENTITY_PASS: CSS application-38b10b508473c804f17d395582b5bc69537ad9e975d972d593c4c246f7bd176f.css pipeline=HTTP SHA256 f4d3d55f5d95254ed419bd4e12af1451a418816dac4c8a805f2eadd7422a908e; JS application-28f682cd8df05542d13e67d952570a9dc1adbdc3be3035c6944ad660a02aaa44.js pipeline=HTTP SHA256 fc531f6d03dc0ca2fa2d9f10705be4fbaba17a6cbcb5fe3fc2baf611d56ece27. Read-only clone turbo_chat_p4_clone pre/post aggregate parity: 52 messages; settled12 allocated=actual185715000 ticks; uncertain2 allocated2000000000 actual NULL; K1 V6/K2 V1 Private. Legacy SHA256 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5 unchanged. Activation/served identity CLOSED, do not rerun. Owner terminal evidence, not independent browser inspection.

2026-12-09 — owner explicitly reports F2.5b1 scoped changed visual/confirmation acceptance 8/8 PASS on exact activated 64f73278991b9c74555fcf3f4727f1eefb5822d1 (400x793 EN dark): fixed Context title/close during scroll, full saved cards, red icon-only trash, quiet Knowledge disclosure, styled Share confirmation opens, Cancel/reopen and Escape preserve Private. Owner report, not independent screenshot or complete UI matrix. Prior functional checks and exact CI/activation/served identity CLOSED; no repeat absent regression. No new text, Send, provider or destructive acceptance requested. History intermittent cause still unproved, retain A4/A6; full theme/locale/zoom/motion/deployed/paid gates separate. ACTIVE F2.5b2 — room header / authorized switcher (Private/Public grouped, dynamic Turbo navigation, framed controls, unsent draft/attachment/review and subscription isolation); source audit already CLOSED in PR comment 7552345008. Next UI00 preflight, minimal implementation and regression tests, then exact CI. Local verified runtime remains 64f73278; no activation/deploy yet.

## Historical checkpoint — F2.5b1 History reopen diagnostic candidate (superseded)

See CURRENT and LIVE_STATUS. 57377895 Focused112/3176 PASS; Full Chrome253/5716 one History reopen failure after consent revoke. Roster/Saved Library/confirmation/A4 targeted tests PASS in both. Passive diagnostic added to existing test only, no application change; exact CI and assessment pending. Runtime c4350e0b unchanged. Do not activate or repeat prior probes. F2.5a CLOSED.

## Historical checkpoint — F2.5b1 confirmation lifecycle correction (superseded)

See CURRENT and LIVE_STATUS. d26586ea Full Chrome253/5717 PASS, Saved Library PASS in both suites; Focused Knowledge confirmation error. New shared native close lifecycle guard requires exact 6/6 before activation. Runtime c4350e0b unchanged. Then roster, Saved Library and existing confirmation open/cancel/reopen scoped local checks (no accept/share or new input required); F2.5a CLOSED. F2.5b2 next.

## Historical checkpoint — F2.5b1 Saved Library correction (superseded)

See CURRENT and LIVE_STATUS. Exact 8adb48e3 Full Chrome PASS including roster; Focused Chrome recurrent Saved Library close failure. Correction candidate in current branch; no activation until corrected exact 6/6. Runtime c4350e0b remains accepted. After guarded activation, scope owner checks to roster and Saved Library opening/closing/reopening and focus, no new text/Save/Apply/Send/provider needed. F2.5a CLOSED; no repeat. F2.5b2 next.

## Historical checkpoint — F2.5a scoped acceptance CLOSED / F2.5b1 roster candidate (superseded)

See CURRENT and LIVE_STATUS. Owner 9/9 PASS on exact c4350e0b; activation and scoped Room/Status visuals CLOSED, do not repeat. ACTIVE F2.5b1 roster exact CI then guarded activation and changed roster visual only; F2.5b2 header/switcher next. No Send/provider/production. Full matrix remains separate.

## Historical checkpoint — F2.5a activation CLOSED / scoped owner visuals (superseded)

See [CURRENT](../release_control/CURRENT.md) and [LIVE_STATUS](../AI_MVP_LIVE_STATUS.md). Exact c4350e0b89b83c4aa4e0dd4f634ad7fcf04b1efc hosted 6/6 and owner F2_5A_QA_ACTIVATION_PASS; original containers, /up200, new Sprockets identity and data/legacy parity. Do not repeat activation. ACTIVE Room defaults / Status at room5 400x793 EN dark, horizontal equal tiles and footer, no Save/Send/provider or shared preference change. Then F2.5b; previous source audit CLOSED. Historical commands below superseded.

## Historical checkpoint — F2.4b activation and served identity CLOSED

See [CURRENT](../release_control/CURRENT.md) and [LIVE_STATUS](../AI_MVP_LIVE_STATUS.md). Owner F2_4B_QA_ACTIVATION_PASS exact `59dec79179623813998d811750f9d4892c898aa6`; data/legacy parity, same containers, /up200, new Sprockets identity PASS. Historical activation commands below are superseded; do not rerun. ACTIVE scoped Message/Finalizer visual acceptance, then residual Plan/Manual free Reset/Preview/working-copy. A4 hosted consent readiness visibility regression on docs-only 74a665162 remains separate release blocker. No paid/Send/deploy/merge.

## Historical checkpoint — F2.4a activation CLOSED / F2.4b candidate
2026-12-09 — exact f453ea6ddb01e76c29064e8f18291fb292dbb710 hosted 6/6, Full Chrome251/5615, Focused111/3142 zero failures/errors/skips; [7545868470](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7545868470). Owner activation PASS, clean detached, same containers, JS0.28s CSS2.73s /up200, 52 messages, reservation/Knowledge/legacy hash parity. Built JS d0d6d4cec869b2542ebb243402ed618dca29cc873664422b1f5c56919e2dd7f7 CSS 30833a229f5a237798db0093127b058e08122226a881e089d3fa00dfa235aa8b. Owner approved upper Writing style rail; Translation and Manual paired geometry observed 400x793 EN dark. [7546224674](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7546224674). F2.4a engineering/activation and these scoped visuals CLOSED; do not repeat. Plan expanded grid, manual expanded dropdowns/free Reset/Preview, distinct working copy and served-byte identity not attested; preserve as residual gates.

Historical F2.4b owner Message polish IMPLEMENTED candidate (UI00 [7546297884](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7546297884)): inherited reset icon-only right aligned with breathing room, two aligned dropdown tiles, equal full-width Finish rail, full-width narrow Suggest reply and Work with conversation picker. Localized Finalizer AI Context entry opens existing finalize scope, ordinary entry restores preceding ordinary scope; independent local draft config/explicit inheritance already exists, not live execution. C3 separate product wiring recorded. Added mobile geometry and scope isolation tests, actual execution NOT_RUN. Existing accepted upper cards and Translation/Manual pair preserved; no provider/Send/migration/dependency/backend changes. Next exact CI, bounded activation from f453ea6d and actual changed-flow/served asset acceptance. Full UI matrix/paid/deployed gates separate.

Older activation commands superseded; current QA f453ea6d. Do not activate new candidate before exact CI.

## Latest checkpoint 2026-12-09 — F2.4a
2026-12-08 exact 81b16f2f9a1cde2c7c04dcc2f97db8ebdec87b13 hosted 6/6 SUCCESS, Focused111/3132, Full Chrome251/5605 zero failures/errors/skips; B17 corrected PASS both. Owner local activation PASS, JS0.29s CSS2.67s, /up200, same QA containers, old aggregate/legacy hash parity. [7530262239](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7530262239). F2.4 engineering/activation CLOSED; no repeat. 2026-12-09 owner screenshots: F2.4 free own-draft Plan and Friendly→Concise effective temporary Apply observed; saved Friendly visible in Message, Context opens, K1/K2 Private. Narrow visual FAIL: Plan long labels/no icons, selectors stacked, Manual action pair stacked, Message style cards leave orphan cell and translation buttons stacked. Reset/Manual free preview and distinct-copy isolation NOT_RUN/NOT_CONFIRMED. Original synthetic text appears newly sent by human; old 51-message baseline stale, exact new count/ledger NOT independently read; do not delete or restore data, rebaseline read-only before new activation. Screenshot/source discrepancy (existing F2.4 DOM has glyphs/captions) means actual served asset identity unresolved, browser read HTTP401. [7531816104](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7531816104).

ACTIVE F2.4a owner visual correction IMPLEMENTED candidate: Plan three aligned request-local selectors, Message manual three aligned selectors, equal five-card writing style/profile rails with local scrolling, full-width translation selector + paired free/AI actions, equal mobile action rails including Finish, localized short captions and original full accessible names. Existing sd_icon/native-backed picker/handlers preserved, no request, provider, consent, Send, persistence or backend changes. New regression geometry checks actual Beautify route and Manual/translation/preset reachability; prior assertions retained or explicitly adapt containment to owner-approved local scroll. No claim CI/browser PASS yet. Before local activation verify exact CI, fresh DB baseline and actual served authenticated HTML/JS/CSS; do not infer cache root cause. No paid/deploy/merge. Strict QA input rule reinforced in AGENTS/EXECUTION. Next scoped visual/behavior acceptance only, then residual A4/A5.

Older activation commands superseded; current QA 81b16f2f, read-only current baseline before any next activation.

## Latest checkpoint — F2.3b CLOSED; F2.4 candidate
2026-12-08 — F2.3b exact ec47b3989f2de4cee5dccdc922b96c83ba8be590 hosted 6/6 SUCCESS, Rails 936/17603/0/0/3 expected skips; focused 110/3042/0/0/0, full Chrome 250/5515/0/0/0, Redis/Cable and six migration drills PASS. [7528500097](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7528500097). Local activation PASS on same SHA, clean detached runtime, same containers, /up200, aggregate and legacy hash parity. Owner screenshot room5 400x793 EN dark confirms requested normal-state rail layout, no separators, purple icon-only Settings/Tools at right. [7528623434](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7528623434). Scoped engineering/activation/normal visual CLOSED, no repeat. Manual owner opening/closing and draft retention not attested, exact automated B19 PASS; full matrix remains open. Prior hosted startup failure on 80cecba1 historical; root cause unknown, latest hosted-green is ec47b398. New candidate requires its own exact CI. No paid/deploy/merge authorization.

F2.4 original one-shot action pairs IMPLEMENTED — [UI00](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7528683134), retain triage 7492504268. Plan Apply/Reset (Answer and Beautify) and Manual Reset/Preview reuse canonical handlers, registered check/refresh-cw/play, four localized short captions and full accessible names, single nonwrapping mobile rail with local scroll and >=44px targets, desktop full captions. No change to request state, saved preferences, ACL/consent, provider, paid confirmation or Send. Existing Answer test extended for six widths, new Manual free preview/reset regression; test execution NOT_RUN. ACTIVE exact CI on new HEAD, then bounded activation and narrow owner acceptance. Do not rerun V1–V11, F2.3 or F2.3b activation/visual. Other gates remain separate.


## Latest checkpoint 2026-12-08 — previous activation instructions superseded
2026-12-08: V1–V11 exact local engineering acceptance CLOSED at 80cecba1 (250/250 distinct system tests across partitions, not monolithic Chrome; Rails 936/17603/0/0/3 expected skips covered separately; migrations 6/6; security 3/3; both images and production smoke/plain+age restores PASS). [Consolidated checkpoint](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7525278232). Owner-confirmed QA-only activation on exact 80cecba1 PASS, aggregate/legacy hash parity, same containers, /up200: [7526250523](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7526250523). Owner reported all three remaining Cancel/dirty-confirmation/Templates/Rename-Escape scenarios PASS at room5 400x793 EN dark: [7527571703](https://github.com/TheGor-365/turbo_chat/pull/22#issuecomment-7527571703). F2.3 scoped acceptance CLOSED; do not repeat. Hosted CI for 80cecba1 was 0/6; last hosted-green 1a930454. Local pass not hosted pass. Public release, merge, paid and broader UI gates remain separate. New HEAD contains F2.3b only; no activation until changed-flow evidence and scoped QA authorization.

Do not rerun earlier pinned activation commands. Current QA is 80cecba1. New F2.3b candidate requires bounded changed-flow evidence and fresh local activation procedure; hosted release gate unchanged.

**COMPLETED 2026-12-06. Historical executed block below — DO NOT RERUN.** Owner terminal confirmed C1_LOCAL_ACTIVATION_COMPLETE_PAID_BLOCKED, exact aa4f161, full parity, private dump list/checksum, migration 20261205150000, JS/CSS, final HTTP 200, same containers, clean source, unchanged 51 messages/14 reservations and legacy checksum. Three transient startup curl 56 recovered; root cause unknown. Aggregate readiness exit 2 with nonempty legacy one settled entry and two uncertain PG holds; no financial reconciliation. Next [A1 browser acceptance](C1_LOCAL_BROWSER_ACCEPTANCE.md). See LIVE_STATUS for exact evidence.

2026-12-06. Exact CI green code `aa4f161d4bbfef6213ad381a1a75698c97c5b613`; previous local `4e9af35425abd43a3d8c969b3dc5e83782521b7d`. [CURRENT](../release_control/CURRENT.md) and completed [preflight](C1_LOCAL_PREFLIGHT.md). Inventory complete; only QA web/db/redis observed. This block is an explicit owner decision to stop/start only QA web, fetch/switch the existing detached QA source, create a private database dump, run the single additive Knowledge migration and rebuild assets using the existing image and exact private Compose config. No provider calls or Send, no new image/dependency installation, no production, no main, no data deletion. Legacy file is nonempty and all paid requests remain blocked. Close local browser tabs before executing. If any guard fails, stop and return output; if web was stopped, leave it stopped until reviewed; do not auto-rollback migrations or restart unknown services.

## Retry correction — 2026-12-06
Owner attempt failed in `docker compose config --format json` before the Web stop, checkout, dump or migration: required `QA_REVIEW` not exported. Restore it inside this block from the verified canonical checkout and compare against the existing `/app` bind mount. No private configuration changes or weakened parity guards. Retry the corrected block only; do not use the old revision. Attempt 2 confirmed QA_REVIEW_BIND_VERIFIED, then failed because XAI_API_KEY is required for interpolation. For config resolution only use an intentionally invalid nonsecret placeholder; compare every other resolved environment variable to existing web, and explicitly blank the key and verify all seven AI flags are zero in the disposable migration/build process. Existing web env stays unchanged. First run read-only config-only mode (set QA_CONFIG_ONLY=1 in the outer environment, e.g. `QA_CONFIG_ONLY=1 bash <<'BASH'`); after PASS use the same full block without that variable. Do not print resolved config, request a real key, or modify private Compose files. Owner subsequently confirmed C1_COMPOSE_INTERPOLATION_PASS from config --quiet with these two variables and five files. Both interpolation errors CLOSED, full resolved config parity not yet checked. Proceed with full block only if owner approves the bounded QA activation; parity checks run before any mutation. Optional QA_CONFIG_ONLY=1 stops after parity. Do not repeat standalone interpolation.

```bash
bash <<'BASH'
set -euo pipefail
umask 077
old=4e9af35425abd43a3d8c969b3dc5e83782521b7d
candidate=aa4f161d4bbfef6213ad381a1a75698c97c5b613
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
qa="$HOME/.local/share/turbo_chat_p4_qa"
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test "$(docker ps --format '{{.ID}}' | sort)" = "$(printf '%s\n' "$web" "$db" "$redis" | sort)"
# Private Compose uses ${QA_REVIEW:?required} for its /app bind mount.
# Reconstruct the nonsecret variable from the already verified QA checkout.
export QA_REVIEW="$(pwd -P)"
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$QA_REVIEW"
echo QA_REVIEW_BIND_VERIFIED
# Only satisfy required Compose interpolation with a deliberately invalid
# nonsecret value. Never read or export the live provider credential.
export XAI_API_KEY=qa-no-provider-placeholder
compose=(docker compose --project-directory "$qa" -p turbo-chat-p4-qa)
for file in compose.yaml compose.clone.yaml compose.ai-live.yaml compose.security.yaml compose.sec02.yaml; do
  test -f "$qa/$file"
  compose+=(-f "$qa/$file")
done
# Inspect resolved config privately in memory; never print it or environment values.
python3 - "$web" "$db" "$redis" "$(pwd -P)" "${compose[@]}" <<'PY'
import json, os, subprocess, sys
web, db, redis, source, *cmd = sys.argv[1:]
def require(ok, label):
    if not ok: raise SystemExit('STOP: ' + label)
def inspect(i):
    return json.loads(subprocess.check_output(['docker','inspect',i]))[0]
containers = {role: inspect(i) for role,i in [('web',web),('db',db),('redis',redis)]}
for role, item in containers.items():
    labels = item['Config']['Labels']
    require(item['State']['Running'] and labels.get('com.docker.compose.project') == 'turbo-chat-p4-qa' and labels.get('com.docker.compose.service') == role, 'QA container identity '+role)
w=containers['web']
require(w['Config']['Image']=='turbo-chat-p4-qa-web:sec02-044becf', 'QA image')
try:
    config=json.loads(subprocess.check_output(cmd+['config','--format','json']))
except subprocess.CalledProcessError:
    raise SystemExit('STOP: QA Compose interpolation/config failed before any stop or migration')
require(config.get('name')=='turbo-chat-p4-qa', 'resolved project')
s=config['services']['web']
require(s.get('image')==w['Config']['Image'], 'resolved image')
actual={m['Destination']: m for m in w['Mounts']}
require(os.path.realpath(actual['/app']['Source'])==source, 'source mount')
require(set(actual)=={v['target'] for v in s.get('volumes',[])}, 'mount targets')
for v in s['volumes']:
    m=actual[v['target']]
    require(v['type']==m['Type'] and bool(m['RW'])== (not v.get('read_only',False)), 'mount type/access '+v['target'])
    if v['type']=='bind': require(os.path.realpath(v['source'])==os.path.realpath(m['Source']), 'bind source')
    elif v['type']=='volume': require(config['volumes'][v['source']]['name']==m.get('Name'), 'named volume '+v['target'])
    else: require(False, 'unsupported mount')
actual_env=dict(e.split('=',1) for e in w['Config']['Env'] if '=' in e)
# Only provider-key equality is deliberately excluded: this one-off must
# receive an empty key, not the running service's real credential.
require(s.get('environment',{}).get('XAI_API_KEY')=='qa-no-provider-placeholder', 'nonsecret interpolation placeholder')
require(all(value is not None and actual_env.get(key)==str(value) for key,value in s.get('environment',{}).items() if key!='XAI_API_KEY'), 'resolved environment parity (except intentionally disabled key)')
networks={config['networks'][n]['name'] for n in s.get('networks',{})}
require(networks==set(w['NetworkSettings']['Networks']), 'network parity')
startup=' '.join((w['Config'].get('Entrypoint') or [])+(w['Config'].get('Cmd') or []))
require(not any(x in startup for x in ('db:prepare','db:migrate','db:reset','db:seed','db:setup','db:schema')), 'unexpected startup DB operation')
print('QA_CONFIG_PARITY=PASS')
PY
# Read-only diagnostic option: stop here before Git fetch or Docker mutation.
if [[ "${QA_CONFIG_ONLY:-0}" == 1 ]]; then
  echo C1_CONFIG_ONLY_COMPLETE
  exit 0
fi
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git merge-base --is-ancestor "$old" "$candidate"
test "$(git diff --name-only "$old" "$candidate" -- db/migrate)" = db/migrate/20261205150000_create_ai_knowledge_assets.rb
git diff --quiet "$old" "$candidate" -- Gemfile Gemfile.lock package.json yarn.lock .ruby-version Dockerfile Dockerfile.dev compose.yaml config/database.yml config/cable.yml config/importmap.rb Procfile.docker
legacy_sha=$(docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}')
test "${#legacy_sha}" -eq 64
echo QA_SOURCE_AND_LEGACY_CHECK=PASS
docker stop -t 30 "$web" >/dev/null
test "$(docker inspect -f '{{.State.Running}}' "$web")" = false
test "$(docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND backend_type='client backend' AND pid<>pg_backend_pid()")" = 0
echo QA_WEB_STOPPED_NO_OTHER_DB_CLIENTS
backup=$(mktemp -d "$qa/c1-pre-migration.XXXXXX")
docker exec "$db" pg_dump -U postgres -d turbo_chat_p4_clone -Fc > "$backup/database.dump"
test -s "$backup/database.dump"
docker exec -i "$db" pg_restore --list < "$backup/database.dump" >/dev/null
(cd "$backup" && sha256sum database.dump > SHA256SUMS && sha256sum -c SHA256SUMS)
echo PRIVATE_DB_DUMP_LIST_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
# Disposable one-off; same verified mount/network/image. No provider key in this process.
"${compose[@]}" run --rm --no-deps --pull never -T --entrypoint bash \
  -e RAILS_ENV=development -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 \
  -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 \
  -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 \
  -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 \
  -e QA_LEGACY_SHA="$legacy_sha" web -s <<'QA'
set -euo pipefail
cd /app
test "$(sha256sum storage/ai_h3_local_budget.json | awk '{print $1}')" = "$QA_LEGACY_SHA"
test -z "${XAI_API_KEY:-}"
for flag in XAI_DRAFT_GENERATION_ENABLED XAI_CONTEXTUAL_DRAFT_ENABLED XAI_ANSWER_GENERATION_ENABLED XAI_CONTEXT_REPLIES_ENABLED XAI_CONTEXT_TASKS_ENABLED TURBO_CHAT_AI_ANSWER_SYNTHETIC XAI_PRODUCTION_ENABLED; do
  test "${!flag}" = 0
done
echo QA_ONE_OFF_PROVIDER_DISABLED
bundle check
bin/rails runner - <<'RUBY'
raise 'wrong Rails environment' unless Rails.env.development?
connection = ActiveRecord::Base.connection
raise 'wrong clone' unless connection.select_value('SELECT current_database()') == 'turbo_chat_p4_clone'
raise 'message count drift' unless Message.count == 51
raise 'reservation count drift' unless AiUsageReservation.count == 14
raise 'reservation states drift' unless AiUsageReservation.group(:state).count == {'settled'=>12, 'uncertain'=>2}
ctx = ActiveRecord::Base.connection_pool.migration_context
pending = ctx.migrations.map(&:version) - ctx.get_all_versions
raise 'unexpected migration set' unless pending == [20261205150000] && !connection.table_exists?(:ai_knowledge_assets)
ctx.migrate
raise 'migration incomplete' unless ctx.get_all_versions.include?(20261205150000) && connection.table_exists?(:ai_knowledge_assets)
raise 'data count drift' unless Message.count == 51 && AiUsageReservation.group(:state).count == {'settled'=>12, 'uncertain'=>2}
puts 'C1_KNOWLEDGE_MIGRATION_PASS'
RUBY
yarn build
yarn build:css
test "$(sha256sum storage/ai_h3_local_budget.json | awk '{print $1}')" = "$QA_LEGACY_SHA"
echo QA_ASSETS_AND_LEGACY_PASS
QA
test -z "$(git status --porcelain)"
docker start "$web" >/dev/null
for i in $(seq 1 30); do
  if curl -fsS --max-time 3 -o /dev/null http://127.0.0.1:3001/up
  then
    break
  fi
  sleep 2
done
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
test "$(docker ps --format '{{.ID}}' | sort)" = "$(printf '%s\n' "$web" "$db" "$redis" | sort)"
test "$(docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}')" = "$legacy_sha"
docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN READ ONLY; SELECT 'knowledge=' || EXISTS(SELECT 1 FROM schema_migrations WHERE version='20261205150000'); SELECT 'messages=' || count(*) FROM messages; SELECT 'state=' || state || ' count=' || count(*) || ' allocated_ticks=' || sum(allocated_ticks) FROM ai_usage_reservations GROUP BY state ORDER BY state; ROLLBACK;"
set +e
docker exec -e RAILS_ENV=development "$web" bin/rails runner script/ai_usage_readiness.rb
readiness_exit=$?
set -e
test "$readiness_exit" = 2
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
echo C1_LOCAL_ACTIVATION_COMPLETE_PAID_BLOCKED
BASH
```

Expected: same three original container IDs, migration applied, messages 51, settled 12 allocated 185715000 ticks, uncertain 2 allocated 2000000000 ticks, legacy unchanged with one entry and readiness JSON with `legacy_gate_clear_at_inspection:false`, `reconciliation_performed:false`, `paid_authorization:false`, exit 2. Exit 2 alone is not sufficient: inspect aggregate JSON and actual counts before accepting. Private dump is list/checksum-verified, not a full restore drill; keep private, never upload. On error report exact stage; no automatic rollback, no schema downgrade or financial mutation. If code rollback separately approved, old SHA and rebuilt old assets can be restored without dropping the additive table; do not overwrite newer data. This is NOT local browser acceptance or paid authorization.

## 2026-12-06 — bounded Knowledge UI delta (not full activation)
Exact 7e5d9071087bad07562df0cb69259ae9e5325109 Actions 6/6 SUCCESS: baseline 47636823211, focused Chrome 47636823137, locale 47636823176, security 47636823131, Compose 47636823206, image no deploy 47636823184. Compare aa4f161..7e5d907 ahead 23 behind 0, 20 files; runtime changes only Knowledge partial/controller/CSS, shared confirmation partial/lib/CSS, application layout and locale. No DB schema/migration, dependency, Docker/Compose/entrypoint changes. Old runtime still aa4f161 as shown by native browser prompt. Update only existing detached QA source and assets/restart same web, preserve DB/Redis, K1 and ledger; no full activation/migration. See C1_LOCAL_ACTIVATION.md delta. New modal local visual acceptance pending; remaining direct JS/Turbo confirmations migration remains R1 blocker.
Owner action only, close local browser tabs; in existing QA worktree verify clean exact aa4f161 and original web/db/redis IDs and /app bind; fetch active branch and check candidate 7e5d907 ancestor of FETCH_HEAD, unchanged db/config/dependency/entrypoint paths. Record legacy checksum and read-only clone aggregate/K1 metadata before. Checkout exact tested candidate detached; build assets via existing web container with provider key blank and seven AI flags zero for build process only (`yarn build`, `yarn build:css`); restart same web only, check /up 200, same IDs, clean HEAD, unchanged aggregate/K1/legacy. Do not rerun migrations, Compose recreation or full activation. Stop on failed guard/build, no automatic rollback or unknown container restart. Actual delta CLOSED by owner terminal (see below). Browser accept changed Knowledge editor and shared modal next; previously accepted functional M+K remains historical evidence on aa4f161. Paid gate remains blocked.

**Completed owner evidence 2026-12-06:** Owner terminal 2026-12-06 KNOWLEDGE_UI_UPDATE_COMPLETE: clean detached exact 7e5d9071087bad07562df0cb69259ae9e5325109; guarded source fetch/checkout, JS build 0.31s, CSS 2.74s, same original QA web restarted and all three container IDs running, /up PASS; before/after clone snapshot unchanged: 51 messages, 12 settled allocated 185715000 ticks, 2 uncertain allocated 2000000000 ticks, K1 revision 3 shared=true; legacy checksum unchanged. No migrations, dependencies, Compose recreation or flag changes. Bounded local delta CLOSED; do not repeat. Exact candidate CI 6/6 previously verified. This is not visual acceptance or final A6 readiness/reconciliation. Existing K1 revision 3 only, local room 5: Edit knowledge; replace with distinct synthetic multiline EN staging/orders scope consistent with B02-A01-orders-en; inspect compact initial height and growth; open Cancel confirmation (do not approve discard yet), verify branded dialog and parent preservation, then dismiss confirmation and save edited text in next step. Expect revision 4 Private/no automatic K selection, old review invalidated; fresh explicit re-share/select/apply current revision and peer withdrawal afterward. No duplicate creation, no generation/Send/consent changes. UI02–UI11 applicable matrix and global browser-popup migration remain open; contextual I blocked.


## 2026-12-06 — V2.2 bounded local activation CLOSED
Owner terminal 2026-12-06 SIGNAL_DECK_V22_UPDATE_COMPLETE: guarded checkout exact 62a875e4e2bc09a2cab31f59efaf2b4c3967273b from 7e5d9071; clean detached HEAD, JS build 0.19s, CSS 2.95s, same web restarted, original web/DB/Redis running, /up PASS. Before/after read-only aggregate unchanged: 51 messages, 12 settled allocated=actual 185715000 ticks, 2 uncertain allocated 2000000000 actual null, K1 revision 4 Private (1|4|f), legacy checksum unchanged. No migrations, container recreation, dependency or permanent flag changes. Bounded V2.2 local activation CLOSED; do not repeat. Exact code candidate Actions 6/6 SUCCESS previously verified (Baseline 47644389552, focused Chrome 47644389521, locale 47644389528, security 47644389518, Compose 47644389551, image 47644389513). Not full browser acceptance or final A6.
Open fresh authenticated room 5, hard reload to ensure current assets; AI context → Knowledge. Inspect V2.2 card/button icons, action spacing, absence of routine loaded/description text and collapsed-library strip; existing K1 Private/0 chosen/0 applied. Open Share knowledge on existing synthetic K1, capture styled modal, explicitly confirm share if proceeding; no duplicate creation, no deletion. Next explicit current version selection, renew retained M43/M52 receipt in AI Answer scope (not Shared), verify free Plan exact M+K and version; then peer invalidation, same-session stale applied counter regression and autosize/cancel UI matrix. Do not repeat accepted historical edit solely to prove persistence. No provider/Send/consent/paid flags. Contextual I blocked.


## 2026-12-06 — Compact conversation bounded QA delta — CLOSED (do not rerun)
Owner terminal 2026-12-06 POST_RESTART_CHECK_COMPLETE: exact clean detached eb4a0886e1aadad0613f8bc08d99a8ab522e3ae1, original web 545cbb26aa89 (started 12:28:12.913418924Z), DB 0ecd089cde5c and Redis 79ae9cedf1b2 healthy/running, same image/source mount, /up HTTP 200. Read-only clone snapshot matches pre-update output: messages 51, settled 12 allocated=actual 185715000 ticks, uncertain 2 allocated 2000000000 actual NULL, K1 id=1 lock_version=5 shared=true (1|5|t). Readiness exit 2 expected, legacy nonempty_blocked one settled entry 6893500 ticks, zero reserved/invalid; PG reserved/unknown zero, legacy_gate_clear_at_inspection=false, reconciliation_performed=false, paid_authorization=false. Legacy aggregate matches historical baseline; exact pre/post checksum equality unavailable due to interrupted first shell. No claim of byte identity, provider billing reconciliation or final A6. Bounded QA delta and recovery verification CLOSED; do not rerun checkout/build/restart/migrations or interim readiness absent regression. Prior docs-only HEAD 11ba410c exact Actions 6/6 SUCCESS (Baseline 47649583829, focused 47649583836, locale 47649583886, security 47649583885, Compose 47649583839, image 47649583851).
Historical execution details below are superseded by this completed verification. Next: [browser acceptance A3](C1_LOCAL_BROWSER_ACCEPTANCE.md).
Exact eb4a0886e1aadad0613f8bc08d99a8ab522e3ae1 Actions 6/6 SUCCESS: Baseline 47647787334 job 146076621507 Rails 933/17428/0 failures/0 errors/3 skips, Redis 2/6, Cable 1/5, full Chrome 238/4690/0/0/0; six migration drills PASS. Focused 47647787294 job 146076621012 Chrome 98/2244/0/0/0. Locale 47647787238, security 47647787284, Compose 47647787258, image/no deploy 47647787286 SUCCESS. Previous panel/switch/Knowledge-empty-state failures did not recur; exact failed geometry and intermittent Knowledge root cause remain unverified. Engineering CLOSED, do not rerun absent regression.
Compare 62a875e4..eb4a0886 ahead 6 behind 0, 14 paths: CSS/JS/ERB/four locales/tests/docs only. No DB/migrations/dependency/container/config changes. Owner local still last verified 62a875e4. Next bounded QA delta per C1_LOCAL_ACTIVATION (no full activation/migration); then hard reload room 5, verify Conversation collapsed by default/open/close retains manual 2 and Apply; Knowledge bottom no blank card; existing shared K1 explicitly select/apply, free Plan exact M43/M52, reply target M52 and actual K1 revision (expected 5, not yet verified). Renew only retained AI Answer M receipt if expired. Do not recreate/re-share K1 or repeat historical accepted M/K flows. Peer withdrawal, same-session invalidation, autosize/cancel and remaining A4/A5/A6 pending. No provider/Send/production.
Close authenticated local tabs before updating. Guard clean exact old detached QA SHA, same original containers and source mount, fetch branch and verify candidate ancestry and allowlisted diff. Capture read-only aggregate/K1 metadata and legacy checksum before/after. Checkout exact tested eb4a0886 (not docs-only descendant), build JS/CSS in existing web with blank key and seven AI flags zero for build processes only, restart same web, require /up 200, same IDs, clean HEAD and unchanged snapshots. No migrations, Compose recreation, backup ceremony, paid flag changes or production. Stop on guard/build failure, report stage, no automatic rollback. Prior activation steps remain CLOSED.

**Partial owner execution — do not rerun completed steps:** Owner terminal 2026-12-06: preflight and fetch PASS; pre-update clone snapshot messages=51, settled 12 allocated=actual 185715000 ticks, uncertain 2 allocated 2000000000 actual NULL, K1 id=1 lock_version=5 shared=true (1|5|t). Exact detached checkout eb4a0886 PASS; JS build 0.17s and CSS build 2.51s PASS. Output reaches RESTART QA WEB, then Bash syntax error near fi (copied curl condition ends in escaped semicolon up\; then). Restart completion not independently evidenced; final health, source cleanliness, container identities and post-update aggregate comparison NOT_RUN. Do not repeat fetch/checkout/build, migration or blind restart. Prior before/legacy shell variables lost when subshell exited; compare current read-only DB aggregates and K1 with printed baseline, verify current legacy readiness summary against last verified aggregate; exact pre/post legacy hash equality cannot be reconstructed from printed evidence. No paid/provider/Send/production action.
**Recovery verification CLOSED:** see owner evidence above. Open fresh authenticated room 5 on verified local eb4a0886; hard reload, open AI context → AI Answer scope. Verify Conversation collapsed by default, expand and collapse with manual selection preserved; inspect lower edge after Knowledge (no blank card). Next explicit existing K1 Version 5 Select for Answer → Apply Answer knowledge → free Plan exact M43/M52, reply target M52, K1 Version 5, Prepared locally/no provider/cost/Send. Renew retained Answer receipt only if expired; if selection missing inspect before broadening. Do not recreate/re-share/edit K1 just to prove persistence. Peer withdrawal, same-session stale applied regression, autosize/cancel and A4–A6 remain pending; contextual flag off and paid gate BLOCKED.


## 2026-12-06 — COMPLETED combined bounded QA delta (DO NOT RERUN)

Owner terminal 2026-12-06 20:08 displayed conversation time: POST_ACTIVATION_DIAGNOSTICS_COMPLETE, exact clean detached 0bc9c9ef00ded32527bfc96eacb5133c28a6773b, original web/db/redis identities, labels/image/mount verified; web started 16:52:06.233438128Z, DB/Redis original Dec 2 start times, /up HTTP 200. Read-only clone snapshot identical to preflight: messages 51, settled 12 allocated=actual 185715000 ticks, uncertain 2 allocated 2000000000 actual NULL, K1 1|6|f. Legacy SHA256 now 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5; readiness exit 2, legacy nonempty_blocked one settled 6893500 ticks, reserved/invalid zero; PG reserved/unknown zero, outstanding 2000000000, reconciliation_performed=false, paid_authorization=false. Operational bounded activation CLOSED; previous pre-hash lost on shell syntax failure, cross-activation byte equality NOT PROVEN, aggregate equality PASS. No rerun checkout/build/restart or interim financial check solely for historical evidence. Not final A6 or paid authorization.

ACTIVE A3/D6 changed-flow local browser acceptance on 0bc9c9ef: Jack existing local QA session, open Profile settings and inspect compact profile and current Personal AI switch without changing it or saving/deleting anything. Owner screenshot first; then targeted pending/ON/OFF/error and confirmed M/K Apply, History navigation, safe Plan visibility return and Knowledge mutation UX only where changed and not accepted; capacity UX, autosize/cancel, A4–A6 afterwards. No repeat accepted CRUD/share/revoke or peer baseline solely for history; if needed changed-flow tests explicitly scoped. No provider/Send/production, paid gate BLOCKED. Inline executable instructions in chat, durable repo checkpoint.

Owner terminal 2026-12-06: QA_PREFLIGHT_PASS (source/container guards, fetch ancestry and allowlisted diff, clone snapshot 51 messages, settled 12/185715000/185715000, uncertain 2/2000000000/NULL, K1 1|6|f); detached checkout exact 0bc9c9ef; JS build 0.28s and CSS 2.67s, QA_ASSETS_PASS and clean worktree guard. Restart command returned without error before Bash parser failed at fi: pasted `up\; then` instead of command separator. Source/build stages CLOSED, do not rerun checkout/build/restart. Runtime /up, post-checks pending. Pre-restart legacy hash was captured but not printed/persisted; shell exited, so cross-activation byte equality cannot be claimed.

ACTIVE A3/A4 post-restart read-only verification ONLY: exact clean detached 0bc9c9ef, original running web/db/redis identity and /app mount, /up 200, compare clone aggregate/K1 metadata against recorded preflight, inspect aggregate legacy readiness (one settled entry 6893500 ticks, two uncertain PG holds, no paid authorization/reconciliation); use a simple single curl check, no shell if/fi polling, no restart or rebuild. Record lost pre-hash limitation permanently; no repeat activation merely to recreate evidence. If checks pass close bounded activation operationally with explicit checksum evidence gap, proceed changed-flow browser acceptance, capacity UX, autosize/cancel, A4–A6. Paid gate remains BLOCKED. Owner requests executable commands inline in chat; repo is durable checkpoint, not a substitute for inline commands.

Historical command below, superseded for execution.
ACTIVE A3/A4 combined bounded activation: exact green runtime 0bc9c9ef00ded32527bfc96eacb5133c28a6773b (6/6); original clean detached eb4a0886e1aadad0613f8bc08d99a8ab522e3ae1, existing QA web/DB/Redis, K1 V6 Private. Use the new combined-delta section of C1_LOCAL_ACTIVATION.md, not historical full activation. Verify allowlisted diff, build JS/CSS with provider disabled in build process, restart same QA web only, compare read-only aggregates and legacy checksum, /up and clean exact HEAD. Owner terminal result pending. Then changed-flow UI acceptance (profile/Apply, History, safe visibility recovery, Knowledge mutation), capacity UX, autosize/cancel, A4–A6. No migrations, container recreation, flags, provider, Send or production. Paid gate remains BLOCKED.
Exact diff 17 commits / 19 paths; CI evidence in CURRENT/LIVE_STATUS. Close local QA tabs before running. This block is not yet executed; requires owner terminal evidence. Snapshot is aggregate plus K1 metadata, not a full database identity proof. Build flags are process-scoped only; no persistent settings change. On any failure report output; do not repeat partially completed stages or auto-rollback. Run once:

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP: activation guard/build failed at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=eb4a0886e1aadad0613f8bc08d99a8ab522e3ae1
candidate=0bc9c9ef00ded32527bfc96eacb5133c28a6773b
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
if git symbolic-ref -q HEAD >/dev/null; then echo 'STOP: expected detached QA'; exit 1; fi
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
while IFS= read -r path; do
  case "$path" in app/assets/stylesheets/*|app/javascript/*|app/views/*|test/*|docs/*) ;; *) echo "STOP: unexpected delta $path"; exit 1;; esac
done < <(git diff --name-only "$old" "$candidate")
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 51 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f')
test "$before" = "$expected"
legacy_before=$(legacy_hash)
test "${#legacy_before}" -eq 64
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build && yarn build:css'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
for i in $(seq 1 30); do
  if curl -fsS --max-time 3 -o /dev/null http://127.0.0.1:3001/up; then break; fi
  sleep 2
done
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
test "$after" = "$before"
test "$(legacy_hash)" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
printf '%s\n' "$after"
echo QA_LEGACY_CHECKSUM_UNCHANGED
echo COMBINED_QA_ACTIVATION_PASS
BASH
```

Expected marker COMBINED_QA_ACTIVATION_PASS. No new migrations or full activation; changed-flow browser acceptance remains open.


## 2026-12-06 — COMPLETED bounded combined visual delta (DO NOT RERUN)

Owner terminal 2026-12-06: COMBINED_VISUAL_ACTIVATION_PASS, exact clean detached 90dcb8166ee1f44132ca149885f936f96930e32f. DIFF_GUARD_PASS, QA_PREFLIGHT_PASS, QA_ASSETS_PASS (esbuild 0.26s; Sass 2.70s), existing web 545cbb26aa89 restarted, three transient curl 56 startup errors recovered by retry; final /up HTTP 200. Original web/db/redis running identity, project/service/image/mount guards passed before and after. Read-only clone snapshots identical: messages 51, settled 12 allocated=actual 185715000 ticks, uncertain 2 allocated 2000000000 actual NULL, K1 1|6|f. LEGACY_BEFORE=LEGACY_AFTER=1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5. DB_AGGREGATE_INTEGRITY_PASS and QA_LEGACY_CHECKSUM_UNCHANGED. This activation CLOSED; no repeat checkout/build/restart. Aggregate equality is not whole-DB identity; older eb4a0886→0bc9c9ef interval checksum gap remains historical, not retroactively proven. No migration, dependency or container recreation in command; no new paid authorization. Local browser acceptance of changed visuals remains pending.

ACTIVE A3/D5/D6 targeted owner visual acceptance on verified local 90dcb816: first Jack /users/edit, inspect top inset, right-aligned icon Save changes and separation, Refresh styling/hover and right-aligned tonal Save defaults with removed requested descriptions. Capture top and AI settings area; no save/password change or repeat OFF/ON. Clarify whether previous 'shared' request refers to Saved status (shown in profile) or Shared scope/Share Knowledge, without speculative mutation. Then room 5 AI context uniform scope edges, compact local-save feedback and Knowledge separated toolbar/text/footer with visible disabled private Apply; no re-share K1. Remaining Knowledge dynamic states, capacity UX, autosize/cancel, A4 residuals, A5 matrix, A6. Paid gate BLOCKED, no provider/Send/production.

Historical preparation below, no longer active.
Exact 90dcb8166ee1f44132ca149885f936f96930e32f CI 6/6 SUCCESS: Locale YAML integrity 47683459942; Security audit 47683459922; Local Docker Compose smoke 47683459915; Production image build (no deploy) 47683459885; AI Answer / Quiet Depth focused Chrome CI 47683459889; Baseline Rails CI 47683459920. Diff 0bc9c9ef..90dcb816 9 commits/21 paths (JS/CSS/ERB, four ai_context_studio locale YAML, tests/docs), no dependencies/migrations/container config. Documentation-only dcdaa075 compared to candidate; no runtime drift.
ACTIVE A3/D5/D6 bounded combined visual activation: exact green 90dcb8166ee1f44132ca149885f936f96930e32f from local clean detached 0bc9c9ef00ded32527bfc96eacb5133c28a6773b. Existing QA web 545cbb26aa89, db 0ecd089cde5c, redis 79ae9cedf1b2; exact source/ancestor/mount/container/allowlisted diff guard, read-only clone aggregate and K1 V6 Private, print pre/post legacy SHA256 (previous verified 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5), build assets in existing web with process-only AI disabled, restart same web, /up 200 and clean HEAD, compare pre/post. Use curl retry without if/fi; command inline in chat, no migrations/dependency install/recreate/production/provider/Send. Owner terminal result pending. Then targeted visual acceptance of Profile/Refresh, local save, uniform scope edge and Knowledge layout; clarify Shared target, capacity UX/autosize/cancel/A4–A6. Prior accepted OFF/ON, Plan visibility, Share/Revoke, K1 inventory, M Apply functional gates not repeated. Paid gate BLOCKED.
Previous activation commands are historical; do not rerun. Snapshot is aggregate plus K1 metadata, not full database identity. Pre-hash must be printed before checkout so shell interruption cannot lose evidence. On failure report exact output and stop; no blind restart/rollback. Command is supplied inline in conversation.


## 2026-12-06 — COMPLETED compact Knowledge bounded QA delta (DO NOT RERUN)
Owner terminal COMPACT_KNOWLEDGE_QA_ACTIVATION_PASS 2026-12-06: exact clean detached 06545d559bb1c874b24f616f9e318d0a16e1c8a1 from 90dcb816; QA_PREFLIGHT_PASS, JS 0.25s, CSS 4.04s, QA_ASSETS_PASS; existing QA web restarted, three transient curl 56 startup errors then /up HTTP 200. Container identity/project/service/image/mount checks before/after passed. DB_BEFORE=DB_AFTER aggregate: turbo_chat_p4_clone, 51 messages, settled 12/185715000/185715000, uncertain 2/2000000000/NULL, K1 1|6|f, K2 2|0|f. LEGACY_BEFORE=LEGACY_AFTER=1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5. No migrations, dependency changes, recreation or persistent flag changes in executed block. Aggregate equality is not full database identity; transient curl cause unproven; no paid or production authorization. Bounded activation CLOSED; do not rerun.
ACTIVE A3/D5 compact Knowledge scoped browser acceptance on local 06545d55: reopen Jack room 5 > AI context > Knowledge. Inspect both existing private rows without creating/editing/sharing/deleting: long/multiline rows collapse with preview, exact full original on explicit title click, independently collapse/reopen, footer actions remain outside text, short single-line rows retain normal layout. Owner screenshot collapsed and one expanded; if only one qualifies, do not fabricate a second long asset. No Apply, provider or Send. Then remaining Knowledge mutation feedback, capacity UX, A4/A5/A6. Existing Saved feedback, Autosize/Cancel and activation are CLOSED; no repeats. Paid gate BLOCKED.
Historical command below, superseded for execution.
Close local QA browser tabs before running. Previous command blocks are historical. Exact green candidate 06545d55, same runtime as e938ee35; intermittent full Chrome failures retained in CURRENT. Stop on any guard failure and report stage. Aggregate snapshot is not full database identity; hash is legacy ledger byte comparison. No automatic rollback. Expected marker COMPACT_KNOWLEDGE_QA_ACTIVATION_PASS.

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=90dcb8166ee1f44132ca149885f936f96930e32f
candidate=06545d559bb1c874b24f616f9e318d0a16e1c8a1
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test -z "$(git symbolic-ref -q HEAD || true)"
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
while IFS= read -r path; do
  case "$path" in app/assets/stylesheets/chat_ai_context_studio.scss|app/javascript/controllers/ai_knowledge_manager_controller.js|app/views/layouts/_ai_knowledge_manager.html.erb|test/system/ai_answer_entry_quiet_depth_system_test.rb|docs/*) ;; *) echo "STOP: unexpected delta $path"; exit 1;; esac
done < <(git diff --name-only "$old" "$candidate")
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 51 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f' '2|0|f')
printf 'DB_BEFORE\n%s\n' "$before"
test "$before" = "$expected"
legacy_before=$(legacy_hash)
printf 'LEGACY_BEFORE=%s\n' "$legacy_before"
test "$legacy_before" = 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build && yarn build:css'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null http://127.0.0.1:3001/up
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
legacy_after=$(legacy_hash)
printf 'DB_AFTER\n%s\nLEGACY_AFTER=%s\n' "$after" "$legacy_after"
test "$after" = "$before"
test "$legacy_after" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
echo COMPACT_KNOWLEDGE_QA_ACTIVATION_PASS
BASH
```


## 2026-12-07 — COMPLETED Context capacity bounded QA activation (DO NOT RERUN)
Owner terminal CONTEXT_CAPACITY_QA_ACTIVATION_PASS: exact clean detached fc9ce6b58357524ae3901ae2a465483bc221a2f3 from 06545d55; QA_PREFLIGHT_PASS, JS 0.22s, CSS 3.10s, QA_ASSETS_PASS, same QA web restart, three transient curl 56 errors followed by /up HTTP 200. Container checks and post-source/clean guards passed. DB_BEFORE=DB_AFTER turbo_chat_p4_clone, 51 messages, settled 12/185715000/185715000, uncertain 2/2000000000/NULL, K1 1|6|f, K2 2|1|f; LEGACY_BEFORE=LEGACY_AFTER 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5. No migrations, recreation, dependency or persistent flag changes in executed command. Aggregate and metadata equality not full DB identity; transient curl cause unproven. Activation CLOSED; no repeat.
Historical scoped acceptance instruction superseded: Settings > AI plan (never AI Answer for inspection). ACTIVE A3 capacity discoverability correction — move existing capacity block before Approved sources in both Answer and contextual Beautify Plan, after bounded-history warning; Quick Beautify review already correct. Added order regression to default free settings Plan and explicit M+K Plan (same data/stale assertions). UI00 recorded, exact CI PENDING. Local fc9ce6b5 still valid and unchanged. Next exact green bounded JS-only runtime delta activation, then only verify placement via Settings > AI plan > History coverage; do not click AI Answer, Generate, Send, or repeat accepted metrics/CRUD. A4/A5 remaining reliability/ack/matrix and contextual flag-off retained. Paid gate BLOCKED.
Historical command below, superseded for execution.
Close local QA tabs. Exact green candidate verified above in CURRENT. Previous activation commands historical. Stop on guard failure, report output; no automatic rollback. Aggregate equality and legacy byte hash, not full DB identity. Provider flags below scoped to build process only; no persistent settings changed.

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=06545d559bb1c874b24f616f9e318d0a16e1c8a1
candidate=fc9ce6b58357524ae3901ae2a465483bc221a2f3
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test -z "$(git symbolic-ref -q HEAD || true)"
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
while IFS= read -r path; do
  case "$path" in app/controllers/room_ai_generation_input_previews_controller.rb|app/javascript/controllers/ai_answer_entry_controller.js|app/javascript/controllers/ai_context_studio_controller.js|app/javascript/controllers/ai_knowledge_manager_controller.js|app/javascript/controllers/quick_beautify_controller.js|app/services/ai_workspace/errors.rb|app/services/ai_workspace/knowledge_assets.rb|app/services/ai_workspace/knowledge_input_v1.rb|config/locales/ai_generation_preview.en.yml|config/locales/ai_generation_preview.es.yml|config/locales/ai_generation_preview.hy.yml|config/locales/ai_generation_preview.ru.yml|test/controllers/room_ai_generation_input_previews_controller_test.rb|test/system/ai_answer_entry_quiet_depth_system_test.rb|docs/*) ;; *) echo "STOP: unexpected delta $path"; exit 1;; esac
done < <(git diff --name-only "$old" "$candidate")
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 51 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f' '2|1|f')
printf 'DB_BEFORE\n%s\n' "$before"
test "$before" = "$expected"
legacy_before=$(legacy_hash)
printf 'LEGACY_BEFORE=%s\n' "$legacy_before"
test "$legacy_before" = 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build && yarn build:css'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null http://127.0.0.1:3001/up
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
legacy_after=$(legacy_hash)
printf 'DB_AFTER\n%s\nLEGACY_AFTER=%s\n' "$after" "$legacy_after"
test "$after" = "$before"
test "$legacy_after" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
echo CONTEXT_CAPACITY_QA_ACTIVATION_PASS
BASH
```


## 2026-12-07 — Historical placement activation command (DO NOT RERUN; read-only reconciliation pending)
Owner screenshot 2026-12-07 14:37 displayed time, Jack room 5 desktop EN dark: Prepared locally. Provider not called; no cost and no Send. History coverage M52, included/scanned 9/15, omitted 6, truncated 3; Local context capacity immediately after bounded-history warning and before Approved sources, all five rows: 9/16 sources, 2400/2400 chars, M 9·2400, K 0·0, available 7·0. Scoped placement OWNER ACCEPTED, no repeat screenshot, metrics, CRUD or Plan opening. Terminal prompt already at 188d1de6 before duplicate guarded command; STOP line 14, consistent with initial old-SHA guard. No PASS marker or original successful activation transcript supplied. Corrected UI observed running, exact full local SHA/clean/container and post-activation metadata/hash attestation pending; do not rerun checkout/build/restart or roll back. Prior fc9ce6b5 full activation evidence remains historical. Exact afd3d130 docs-only 6/6 SUCCESS independently of 188d1de6 (Baseline 47799475424); runtime unchanged.
ACTIVE A3 placement activation reconciliation (read-only only) — confirm local exact 188d1de60bd0a9bd4ffc7f2a67502a2bc58674b5 clean detached, existing QA web/db/redis project/service/image/mount, /up 200, current aggregate and metadata 51 messages, settled 12/185715000/185715000, uncertain 2/2000000000/NULL, K1 1|6|f K2 2|1|f, legacy SHA256 same as last verified fc9ce6b5. No fetch/checkout/build/restart or writes; compare with previous verified baseline, not claim missing original pre/post transcript. Owner visual placement CLOSED. Then A4 targeted realtime/confirmation lifecycle: investigate stale account-scoped invalidation during Knowledge Share confirmation and History summary reopen; use deterministic controlled-event regression before any behavioral change, preserve immediate revoked-text purge, no automatic confirmation/write retry. Previous simple Plan tab-return, CRUD, capacity data/placement and mutation save/motion CLOSED. Green acknowledgement residual, broader recovery/theme/mobile/locale/a11y and contextual flag-off remain open. Paid gate BLOCKED.
**Current checkpoint 2026-12-07:** A3 capacity placement and exact local read-only attestation CLOSED on 188d1de6 (CONTEXT_CAPACITY_FINAL_ATTESTATION_PASS); no checkout/build/restart/retest. See CURRENT and latest LIVE_STATUS. A4 active: controlled confirmation/late History tests PASS on 26327477; real Knowledge consent revoke test isolation candidate, exact CI pending. No owner action or runtime activation for tests-only change.

Historical command below, no longer an execution instruction.
Close local QA tabs. Exact green candidate in CURRENT; previous commands historical. Stop on guard failure and report output, no automatic rollback. Aggregate and metadata equality plus legacy hash, not full DB identity. Flags below scoped to build process only.

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=fc9ce6b58357524ae3901ae2a465483bc221a2f3
candidate=188d1de60bd0a9bd4ffc7f2a67502a2bc58674b5
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test -z "$(git symbolic-ref -q HEAD || true)"
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
while IFS= read -r path; do
  case "$path" in app/javascript/controllers/ai_answer_entry_controller.js|test/system/ai_answer_entry_quiet_depth_system_test.rb|docs/*) ;; *) echo "STOP: unexpected delta $path"; exit 1;; esac
done < <(git diff --name-only "$old" "$candidate")
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 51 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f' '2|1|f')
printf 'DB_BEFORE\n%s\n' "$before"
test "$before" = "$expected"
legacy_before=$(legacy_hash)
printf 'LEGACY_BEFORE=%s\n' "$legacy_before"
test "$legacy_before" = 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null http://127.0.0.1:3001/up
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
legacy_after=$(legacy_hash)
printf 'DB_AFTER\n%s\nLEGACY_AFTER=%s\n' "$after" "$legacy_after"
test "$after" = "$before"
test "$legacy_after" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
echo CONTEXT_CAPACITY_PLACEMENT_ACTIVATION_PASS
BASH
```

## 2026-12-07 — F2 mobile action rail activation (EXECUTED / CLOSED — DO NOT RERUN)
Owner terminal 2026-12-07: F2_MOBILE_RAIL_QA_ACTIVATION_PASS, exact clean detached 8a9918bfb1848f5fc8fa6dd79f3306742af3fff6 from 188d1de6; exact six CI workflows SUCCESS, source/allowlist/mount/container guards and QA_PREFLIGHT_PASS; esbuild 0.29s, Sass 2.69s, QA_ASSETS_PASS; same QA web restarted, three transient curl 56 startup failures recovered, final /up HTTP 200 and original container checks passed. DB_BEFORE=DB_AFTER: turbo_chat_p4_clone, 51 messages, settled 12/185715000/185715000, uncertain 2/2000000000/NULL, K1 1|6|f and K2 2|1|f. Legacy pre/post SHA256 identical 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5. No migration, recreation, provider call or Send in executed command. Aggregate equality is not whole-DB identity; external reconciliation NOT_RUN, paid gate BLOCKED. Activation CLOSED; do not repeat checkout/build/restart.
First-slice narrow owner visual CLOSED; see CURRENT/LIVE_STATUS for owner checklist 6/6 and next F2 second-slice audit. Do not rerun activation or visual procedure.

Historical procedure and prior CI evidence below; retained for audit only.
Exact 8a9918bfb1848f5fc8fa6dd79f3306742af3fff6 CI 6/6 SUCCESS. Baseline 47842114311 job 146708192469 Rails 936/17603/0/0/3 skips, Redis 2/6, Cable 1/5, six migration drills PASS, full Chrome 247/5140/0/0/0. F2 five-width geometry PASS full 5.03s/focused 4.71s, Knowledge CRUD full 14.16s, desktop disclosure full 4.15s. Focused 47842114321 job 146708196000 107/2667/0/0/0; security 47842114415, locale 47842114315, Compose 47842114381, production image 47842114329 SUCCESS. Engineering F2 first slice CLOSED, no repeat. Compare 8a9918bf..59007b35 confirms docs-only descendants. Local activation now CLOSED; visual acceptance pending as above.
A5 activation preparation CLOSED (procedure only): GitHub compare 188d1de6..8a9918bf ahead 12, 21 changed paths; runtime delta 3 SCSS + 1 Knowledge Stimulus controller + 2 ERB + 4 locale files, remainder tests/docs/AGENTS; no migrations, dependencies, backend/model/ledger, config or deployment changes. Reused already attested QA checkout/container and read-only aggregate/hash procedure, added exact six-workflow success gate (public Actions API) before fetch/checkout, explicit path allowlist, remote runtime drift guard, both assets rebuild, restart only verified QA web, /up and before/after metadata/legacy hash. New guarded block in C1_LOCAL_ACTIVATION.md was prepared and subsequently executed successfully; do not rerun. No repeated prior activation or full data reset.
Historical executed command below. Do not execute again. This command refuses pending/failed/missing CI or changed non-doc HEAD, and stops on any local guard failure. It does not install dependencies, migrate, touch private config, recreate containers, delete data, send messages, call providers or change production. Build-only env flags do not change existing container environment. Aggregate/hash equality is not full DB identity. Do not use older historical commands. On success marker, inspect 400×793 EN dark Plan and Knowledge on room 5, compare one horizontal nav/action group per row, local scroll, icons larger than labels, visible main content and disabled/destructive semantics; no Generate/Apply/Send or data edit. Record new screenshots and scoped UI gates, not overall matrix PASS.

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=188d1de60bd0a9bd4ffc7f2a67502a2bc58674b5
candidate=8a9918bfb1848f5fc8fa6dd79f3306742af3fff6
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test -z "$(git symbolic-ref -q HEAD || true)"
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
# Fail closed before any fetch/checkout/restart if exact CI is not green.
# No credentials are passed to the public read-only Actions API.
curl -fsS --connect-timeout 10 --max-time 30 \
  "https://api.github.com/repos/TheGor-365/turbo_chat/actions/runs?head_sha=$candidate&per_page=30" |
python3 -c 'import json,sys
expected = {"Baseline Rails CI", "AI Answer / Quiet Depth focused Chrome CI", "Locale YAML integrity", "Security audit", "Local Docker Compose smoke", "Production image build (no deploy)"}
runs = json.load(sys.stdin)["workflow_runs"]
sha = sys.argv[1]
latest = {}
for run in runs:
    if run["head_sha"] == sha and run["name"] in expected:
        if run["name"] not in latest or run["id"] > latest[run["name"]]["id"]:
            latest[run["name"]] = run
for name in sorted(expected):
    run = latest.get(name, {})
    print(name, run.get("status", "missing"), run.get("conclusion"), run.get("id", ""))
if set(latest) != expected or any(r["status"] != "completed" or r["conclusion"] != "success" for r in latest.values()):
    sys.exit("STOP: exact candidate CI is not 6/6 green")
' "$candidate"
echo F2_EXACT_CI_GATE_PASS
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
while IFS= read -r path; do
  case "$path" in AGENTS.md|app/assets/stylesheets/chat_ai_context_studio.scss|app/assets/stylesheets/chat_composer_status_hub.scss|app/assets/stylesheets/chat_g1_owner_b16.scss|app/javascript/controllers/ai_knowledge_manager_controller.js|app/views/layouts/_ai_knowledge_manager.html.erb|app/views/layouts/_new_message_form.html.erb|config/locales/ai_knowledge.en.yml|config/locales/ai_knowledge.es.yml|config/locales/ai_knowledge.hy.yml|config/locales/ai_knowledge.ru.yml|test/system/ai_answer_entry_quiet_depth_system_test.rb|test/system/ai_compact_responsive_system_test.rb|test/system/ai_quick_beautify_system_test.rb|docs/*) ;; *) echo "STOP: unexpected delta $path"; exit 1;; esac
done < <(git diff --name-only "$old" "$candidate")
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 51 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f' '2|1|f')
printf 'DB_BEFORE\n%s\n' "$before"
test "$before" = "$expected"
legacy_before=$(legacy_hash)
printf 'LEGACY_BEFORE=%s\n' "$legacy_before"
test "$legacy_before" = 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build && yarn build:css'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null http://127.0.0.1:3001/up
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
legacy_after=$(legacy_hash)
printf 'DB_AFTER\n%s\nLEGACY_AFTER=%s\n' "$after" "$legacy_after"
test "$after" = "$before"
test "$legacy_after" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
echo F2_MOBILE_RAIL_QA_ACTIVATION_PASS
BASH
```

## 2026-12-07 — F2 History / saved-instruction activation (EXECUTED / CLOSED — DO NOT RERUN)
Owner terminal 2026-12-07: F2_HISTORY_INSTRUCTION_QA_ACTIVATION_PASS. Exact clean detached runtime c9665e278d5d7b987abde6bf03b56f0ada69dc7d from 8a9918bf; exact CI 6/6, source/mount/container/allowlist guards and QA_PREFLIGHT_PASS. esbuild 0.36s, Sass 3.91s, QA_ASSETS_PASS. Restarted existing QA web only; three transient curl 56 startup errors recovered, final /up HTTP 200 and same container guards PASS. DB_BEFORE=DB_AFTER: turbo_chat_p4_clone, 51 messages, settled 12/185715000/185715000, uncertain 2/2000000000/NULL, K1 1|6|f, K2 2|1|f. Legacy pre/post SHA256 identical 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5. Aggregate equality is not full DB identity. No migration, container recreation, provider or Send in command. Second-slice activation CLOSED; do not rerun. External reconciliation NOT_RUN, paid gate BLOCKED.
Owner explicit checklist 2026-12-07, attested runtime c9665e27: 6/6 PASS — History one horizontal row, saved instructions one horizontal row, icons larger than captions, no wrap or whole-page horizontal scroll, content priority, visually distinct disabled buttons and Retry hidden in normal state. Scope requested 400x793 EN dark room 5. Owner report only; no screenshots or independent viewport/geometry verification supplied. Scoped second-slice owner visual CLOSED; no repeat activation or visual unless regression. No failure injection, other themes/locales/zoom or wider UI acceptance claimed. Paid/deployed gates unchanged. ACTIVE A5 F2 third slice Room instructions UI00/implementation — continue recorded source audit (PR #22 comment 7489611929), existing canonical editor footer, conflict actions, template history dynamic actions. Preserve explicit version activation, ACL, rename input and state, hidden/inert, desktop and no provider/Send. Complete UI00 reuse and references before code; new exact CI required, local c9665e27 remains unchanged. A4 local residual and full A5/A6 remain OPEN.
Exact c9665e278d5d7b987abde6bf03b56f0ada69dc7d CI 6/6 SUCCESS verified 2026-12-07: Baseline 47870967931 job 146810003033 Rails 936/17603/0 failures/0 errors/3 skips; Redis 2/6/0/0/0; Cable 1/5/0/0/0; six migration drills PASS; full Chrome 248/5303/0/0/0. New F2 History/saved-instruction six-width regression full 8.98s PASS, previous Knowledge/workspace regression 6.28s PASS. Focused 47870967588 job 146809997370 108/2830/0/0/0, new F2 5.41s PASS, prior 4.65s PASS. Locale 47870967770, security 47870967402, Compose 47870967633, image 47870967553 SUCCESS. Compare c9665e27..ed3f9c88 only four documentation paths; same runtime. Engineering scoped second slice CLOSED; no repeat CI on same code absent regression. Local verified runtime 8a9918bf unchanged; second activation and owner visual NOT_RUN; broader UI matrix, paid and deployed gates remain open/blocked.
Historical activation instruction superseded by PASS above; do not rerun.
Historical preparation evidence below.
Exact c9665e278d5d7b987abde6bf03b56f0ada69dc7d CI 5/6 SUCCESS at inspection 2026-12-07: focused 47870967588 job 146809997370 SUCCESS 108/2830/0 failures/0 errors/0 skips, new History/saved-instruction F2 six-width test PASS 5.41s, prior Knowledge/workspace F2 PASS 4.65s. Locale 47870967770, security 47870967402, Compose 47870967633, production image 47870967553 SUCCESS; all six migration drills SUCCESS. Baseline 47870967931 job 146810003033 in progress (assets/DB setup PASS, Rails tests running). Exact full gate OPEN, no repeat focused regression absent defect. Prior checkpoint 6892d326 exact CI 6/6 SUCCESS. Local runtime remains 8a9918bf; no new activation or owner visual.
Second-slice bounded activation preparation CLOSED (procedure only; NOT EXECUTED). Compare 8a9918bf..c9665e27 ahead6 behind0, 12 paths: 1 SCSS + 1 ERB + 4 locales, 1 existing test, AGENTS and 4 docs; no JS/backend/schema/migration/dependency/config/image changes. Reuse original QA container/mount, clean detached SHA, exact six-workflow guard, narrower allowlist, same read-only DB aggregate and legacy hash checks, both asset builds and only verified web restart. Prepared exact command in C1_LOCAL_ACTIVATION.md, no owner action before independent full exact CI green. If failed or runtime drift, do not run; revise pin as required. After F2_HISTORY_INSTRUCTION_QA_ACTIVATION_PASS, 400x793 EN dark room5 Context Studio History blocks and Room instructions for Beautify only, verify rails and disabled/hidden semantics without Apply/Generate/Send or writes. No repeat first-slice acceptance.
Historical executed command below; do not run again.

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=8a9918bfb1848f5fc8fa6dd79f3306742af3fff6
candidate=c9665e278d5d7b987abde6bf03b56f0ada69dc7d
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test -z "$(git symbolic-ref -q HEAD || true)"
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
# Fail closed before any fetch/checkout/restart if exact CI is not green.
# No credentials are passed to the public read-only Actions API.
curl -fsS --connect-timeout 10 --max-time 30 \
  "https://api.github.com/repos/TheGor-365/turbo_chat/actions/runs?head_sha=$candidate&per_page=30" |
python3 -c 'import json,sys
expected = {"Baseline Rails CI", "AI Answer / Quiet Depth focused Chrome CI", "Locale YAML integrity", "Security audit", "Local Docker Compose smoke", "Production image build (no deploy)"}
runs = json.load(sys.stdin)["workflow_runs"]
sha = sys.argv[1]
latest = {}
for run in runs:
    if run["head_sha"] == sha and run["name"] in expected:
        if run["name"] not in latest or run["id"] > latest[run["name"]]["id"]:
            latest[run["name"]] = run
for name in sorted(expected):
    run = latest.get(name, {})
    print(name, run.get("status", "missing"), run.get("conclusion"), run.get("id", ""))
if set(latest) != expected or any(r["status"] != "completed" or r["conclusion"] != "success" for r in latest.values()):
    sys.exit("STOP: exact candidate CI is not 6/6 green")
' "$candidate"
echo F2_EXACT_CI_GATE_PASS
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
while IFS= read -r path; do
  case "$path" in AGENTS.md|app/assets/stylesheets/chat_ai_context_studio.scss|app/views/layouts/_new_message_form.html.erb|config/locales/ai_knowledge.en.yml|config/locales/ai_knowledge.es.yml|config/locales/ai_knowledge.hy.yml|config/locales/ai_knowledge.ru.yml|test/system/ai_answer_entry_quiet_depth_system_test.rb|docs/*) ;; *) echo "STOP: unexpected delta $path"; exit 1;; esac
done < <(git diff --name-only "$old" "$candidate")
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 51 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f' '2|1|f')
printf 'DB_BEFORE\n%s\n' "$before"
test "$before" = "$expected"
legacy_before=$(legacy_hash)
printf 'LEGACY_BEFORE=%s\n' "$legacy_before"
test "$legacy_before" = 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build && yarn build:css'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null http://127.0.0.1:3001/up
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
legacy_after=$(legacy_hash)
printf 'DB_AFTER\n%s\nLEGACY_AFTER=%s\n' "$after" "$legacy_after"
test "$after" = "$before"
test "$legacy_after" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
echo F2_HISTORY_INSTRUCTION_QA_ACTIVATION_PASS
BASH
```

## 2026-12-07 — F2 Room instructions activation (SUPERSEDED; FAILED CI; DO NOT EXECUTE)
Exact 5cac4f010d9de9099e57371c6510e56a56df9bad CI 4/6 SUCCESS: locale 47884312086, security 47884312098, Compose 47884311870, image 47884312001 PASS. Focused 47884312134 job 146857133357 FAIL 109/2941/1 failure/0 errors/0 skips; full Baseline 47884312240 job 146857135022 FAIL Chrome 249/5414/1/0/0; Rails 936/17603/0/0/3 skips, Redis 2/6, Cable 1/5, all six drills PASS. Both new F2 tests pass six-width loop and fail at line 810 after Escape, visible rename button missing although selector matches hidden element. Previous regex error gone. Source room_ai_instructions_controller.js local Escape hides input/restores controls without preventDefault or stopPropagation; ai_draft_controller.js document sheetKeydown closes parent on Escape. Source-supported cause, fix exact CI pending. Do not activate failed SHA or blindly rerun.
Same-slice UI00 reuse retained (R03/R05, existing F2 geometry unchanged); bounded keyboard behavior correction: template rename Escape prevents native/default and bubbling sheet close, discards uncommitted input, hides input before blur commit guard, restores rename button and focus without a write. Other actions unchanged. Regression retains all six-width assertions and adds actual unsaved rename text, same sheet/open entry, focus return, hidden save-name, unchanged title and browser storage, existing DB count guards. New exact CI required; local c9665e27 remains accepted. Prior activation procedure pinned to failed SHA 5cac4f01 is superseded, do not execute; prepare fresh pin after exact green.
Third-slice bounded activation preparation CLOSED (procedure only, NOT EXECUTED). Compare c9665e27..5cac4f01 ahead6 behind0, 12 paths: B19 SCSS, room instruction controller JS, canonical ERB, four room instruction locale files, existing system test, four docs. No migrations, dependency, backend or deployment changes. Reuse same verified QA containers/mount, exact six-workflow success gate, narrowed allowlist, read-only DB aggregate and legacy checksum, JS/CSS builds and web-only restart. Prepared pinned command in C1_LOCAL_ACTIVATION.md; do not issue or execute before exact 6/6, revise pin if candidate fails or non-doc drift. After F2_ROOM_INSTRUCTIONS_QA_ACTIVATION_PASS narrow owner visual of editor footer and template actions at 400x793 EN dark; no save, apply, rename commit or data writes. Conflict visual not forced; separate applicable evidence. No repeat earlier slices.
Close QA tabs before authorized activation. On STOP report full output, no blind retry. Do not execute until exact candidate CI is confirmed 6/6.

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=c9665e278d5d7b987abde6bf03b56f0ada69dc7d
candidate=5cac4f010d9de9099e57371c6510e56a56df9bad
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test -z "$(git symbolic-ref -q HEAD || true)"
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
# Fail closed before any fetch/checkout/restart if exact CI is not green.
# No credentials are passed to the public read-only Actions API.
curl -fsS --connect-timeout 10 --max-time 30 \
  "https://api.github.com/repos/TheGor-365/turbo_chat/actions/runs?head_sha=$candidate&per_page=30" |
python3 -c 'import json,sys
expected = {"Baseline Rails CI", "AI Answer / Quiet Depth focused Chrome CI", "Locale YAML integrity", "Security audit", "Local Docker Compose smoke", "Production image build (no deploy)"}
runs = json.load(sys.stdin)["workflow_runs"]
sha = sys.argv[1]
latest = {}
for run in runs:
    if run["head_sha"] == sha and run["name"] in expected:
        if run["name"] not in latest or run["id"] > latest[run["name"]]["id"]:
            latest[run["name"]] = run
for name in sorted(expected):
    run = latest.get(name, {})
    print(name, run.get("status", "missing"), run.get("conclusion"), run.get("id", ""))
if set(latest) != expected or any(r["status"] != "completed" or r["conclusion"] != "success" for r in latest.values()):
    sys.exit("STOP: exact candidate CI is not 6/6 green")
' "$candidate"
echo F2_EXACT_CI_GATE_PASS
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
while IFS= read -r path; do
  case "$path" in app/assets/stylesheets/chat_g1_owner_b19.scss|app/javascript/controllers/room_ai_instructions_controller.js|app/views/layouts/_new_message_form.html.erb|config/locales/room_ai_instructions.en.yml|config/locales/room_ai_instructions.es.yml|config/locales/room_ai_instructions.hy.yml|config/locales/room_ai_instructions.ru.yml|test/system/ai_answer_entry_quiet_depth_system_test.rb|docs/*) ;; *) echo "STOP: unexpected delta $path"; exit 1;; esac
done < <(git diff --name-only "$old" "$candidate")
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 51 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f' '2|1|f')
printf 'DB_BEFORE\n%s\n' "$before"
test "$before" = "$expected"
legacy_before=$(legacy_hash)
printf 'LEGACY_BEFORE=%s\n' "$legacy_before"
test "$legacy_before" = 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build && yarn build:css'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null http://127.0.0.1:3001/up
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
legacy_after=$(legacy_hash)
printf 'DB_AFTER\n%s\nLEGACY_AFTER=%s\n' "$after" "$legacy_after"
test "$after" = "$before"
test "$legacy_after" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
echo F2_ROOM_INSTRUCTIONS_QA_ACTIVATION_PASS
BASH
```

## 2026-12-07 — F2 corrected Room instructions activation (EXECUTED / CLOSED — DO NOT RERUN)
Owner terminal 2026-12-07: F2_ROOM_INSTRUCTIONS_QA_ACTIVATION_PASS. Exact clean detached runtime 1a930454deda0d94d13966da25ee7f3a1e61b1ea from c9665e27; exact CI 6/6, source/mount/container/allowlist guards and QA_PREFLIGHT_PASS. esbuild 0.32s, Sass 2.85s, QA_ASSETS_PASS. Restarted existing QA web only; three transient curl 56 startup errors recovered, final /up HTTP 200 and same container guards PASS. DB_BEFORE=DB_AFTER: turbo_chat_p4_clone, 51 messages, settled 12/185715000/185715000, uncertain 2/2000000000/NULL, K1 1|6|f, K2 2|1|f. Legacy pre/post SHA256 identical 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5. Aggregate equality is not full DB identity; revision table not separately attested by this command. No migration, container recreation, provider or Send in command. Third-slice activation CLOSED; do not rerun. External reconciliation NOT_RUN, paid gate BLOCKED.
ACTIVE A5 F2 third-slice narrow owner acceptance: existing authenticated room 5 http://localhost:3001/rooms/5, hard reload, responsive 400x793 EN dark. Workspace → Instructions; inspect Save version/Templates footer, open Templates and existing revision entry, inspect To draft/Apply to room/Rename. Confirm single horizontal icon-first rails, no wrapping/page overflow, content and semantic state priority. Click Rename on existing template, without changing the text or committing, press Escape while input focused: expect input hidden, original title unchanged, Rename restored and focused, panel and entry stay open. Automated CI already verifies changed unsaved text and browser storage parity; owner need not type. No Save version, Apply to room, Load into draft, Save name, Generate or Send. If template unavailable report NOT_RUN rather than create data. Conflict visual not forced; full matrix remains OPEN. Owner report actual scope, screenshots optional. After acceptance continue fourth-slice UI00/implementation from recorded triage. Do not repeat first/second slices.
Exact 1a930454deda0d94d13966da25ee7f3a1e61b1ea CI 6/6 SUCCESS verified 2026-12-07: Baseline 47893148140 job 146888493724 Rails 936/17603/0 failures/0 errors/3 skips; Redis 2/6/0/0/0; Cable 1/5/0/0/0; all six migration drills PASS; full Chrome 249/5424/0/0/0. Full F2 Room instructions geometry and Escape cancellation PASS 5.44s, History 7.59s, Knowledge 5.56s. Focused 47893148112 job 146888493678 109/2951/0/0/0, third F2 6.07s, second 7.84s, first 6.07s PASS. Locale 47893147886, security 47893148149, Compose 47893147993, image 47893147895 SUCCESS. Compare 1a930454..1419b3f9 only four documentation paths. Scoped engineering third slice CLOSED; previous failed candidates superseded. Local c9665e27 remains accepted; third activation/owner visual NOT_RUN. Full UI matrix, paid and deployed gates remain open/blocked.
Historical activation instruction superseded by PASS above; do not rerun.
Historical preparation evidence below.
Exact 1a930454deda0d94d13966da25ee7f3a1e61b1ea CI 5/6 SUCCESS at inspection 2026-12-07: focused 47893148112 job 146888493678 PASS 109/2951/0 failures/0 errors/0 skips. Third F2 six-width and Escape/rename cancellation regression PASS 6.07s; first Knowledge/workspace 6.07s and second History/saved-instruction 7.84s PASS. Locale 47893147886, security 47893148149, Compose 47893147993, image 47893147895 SUCCESS. Baseline 47893148140 job 146888493724 Rails/Redis/Cable steps SUCCESS and all six migration drills SUCCESS; full Chrome still running. Focused Escape correction verified, full exact gate OPEN. No repeat earlier accepted slices. Local c9665e27 unchanged.
Third-slice corrected activation preparation CLOSED (procedure only; NOT EXECUTED). Compare c9665e27..1a930454 ahead8 behind0, same 12 allowed paths as earlier preparation: B19 SCSS, room instructions controller JS, canonical ERB, four locale files, existing test and four docs. No migration/dependency/backend/config/deployment changes. Fresh pin 1a930454 in C1_LOCAL_ACTIVATION.md, previous 5cac4f01 remains superseded. Existing container/mount/source guards, exact six-workflow check, read-only aggregate/hash, asset builds and verified web restart unchanged. Only issue command in chat after exact 6/6; on drift/STOP do not retry blindly. Then owner narrow editor/footer/template rail visual and Escape cancellation, no save/activate/Send or persisted rename. Paid and production unchanged.
Historical executed command below; do not rerun.

```bash
bash <<'BASH'
set -euo pipefail
trap 'echo "STOP at line $LINENO; report output, do not rerun blindly" >&2' ERR
old=c9665e278d5d7b987abde6bf03b56f0ada69dc7d
candidate=1a930454deda0d94d13966da25ee7f3a1e61b1ea
branch=feat/ai-server-custom-2026-12-03
web=545cbb26aa89; db=0ecd089cde5c; redis=79ae9cedf1b2
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = "$old"
test -z "$(git status --porcelain)"
test -z "$(git symbolic-ref -q HEAD || true)"
check_containers() {
  for pair in "web:$web" "db:$db" "redis:$redis"; do
    role=${pair%%:*}; id=${pair#*:}
    test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
    test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$role"
  done
  test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
  test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
}
check_containers
# Fail closed before any fetch/checkout/restart if exact CI is not green.
# No credentials are passed to the public read-only Actions API.
curl -fsS --connect-timeout 10 --max-time 30 \
  "https://api.github.com/repos/TheGor-365/turbo_chat/actions/runs?head_sha=$candidate&per_page=30" |
python3 -c 'import json,sys
expected = {"Baseline Rails CI", "AI Answer / Quiet Depth focused Chrome CI", "Locale YAML integrity", "Security audit", "Local Docker Compose smoke", "Production image build (no deploy)"}
runs = json.load(sys.stdin)["workflow_runs"]
sha = sys.argv[1]
latest = {}
for run in runs:
    if run["head_sha"] == sha and run["name"] in expected:
        if run["name"] not in latest or run["id"] > latest[run["name"]]["id"]:
            latest[run["name"]] = run
for name in sorted(expected):
    run = latest.get(name, {})
    print(name, run.get("status", "missing"), run.get("conclusion"), run.get("id", ""))
if set(latest) != expected or any(r["status"] != "completed" or r["conclusion"] != "success" for r in latest.values()):
    sys.exit("STOP: exact candidate CI is not 6/6 green")
' "$candidate"
echo F2_EXACT_CI_GATE_PASS
git fetch --no-tags origin "$branch"
git merge-base --is-ancestor "$old" "$candidate"
git merge-base --is-ancestor "$candidate" FETCH_HEAD
git diff --quiet "$candidate" FETCH_HEAD -- . ':!docs/**'
while IFS= read -r path; do
  case "$path" in app/assets/stylesheets/chat_g1_owner_b19.scss|app/javascript/controllers/room_ai_instructions_controller.js|app/views/layouts/_new_message_form.html.erb|config/locales/room_ai_instructions.en.yml|config/locales/room_ai_instructions.es.yml|config/locales/room_ai_instructions.hy.yml|config/locales/room_ai_instructions.ru.yml|test/system/ai_answer_entry_quiet_depth_system_test.rb|docs/*) ;; *) echo "STOP: unexpected delta $path"; exit 1;; esac
done < <(git diff --name-only "$old" "$candidate")
snapshot() {
  docker exec "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT current_database(); SELECT count(*) FROM messages; SELECT state,count(*),sum(allocated_ticks),coalesce(sum(actual_ticks)::text,'NULL') FROM ai_usage_reservations GROUP BY state ORDER BY state; SELECT id,lock_version,shared_membership_id IS NOT NULL FROM ai_knowledge_assets ORDER BY id; ROLLBACK;"
}
legacy_hash() {
  docker exec "$web" sha256sum /app/storage/ai_h3_local_budget.json | awk '{print $1}'
}
before=$(snapshot)
expected=$(printf '%s\n' turbo_chat_p4_clone 51 'settled|12|185715000|185715000' 'uncertain|2|2000000000|NULL' '1|6|f' '2|1|f')
printf 'DB_BEFORE\n%s\n' "$before"
test "$before" = "$expected"
legacy_before=$(legacy_hash)
printf 'LEGACY_BEFORE=%s\n' "$legacy_before"
test "$legacy_before" = 1042e26557d863c6807fdd4b49d0186ed9597adba99e5689c0bbace645c072c5
echo QA_PREFLIGHT_PASS
git switch --detach "$candidate"
test "$(git rev-parse HEAD)" = "$candidate"
docker exec -w /app -e XAI_API_KEY= -e XAI_DRAFT_GENERATION_ENABLED=0 -e XAI_CONTEXTUAL_DRAFT_ENABLED=0 -e XAI_ANSWER_GENERATION_ENABLED=0 -e XAI_CONTEXT_REPLIES_ENABLED=0 -e XAI_CONTEXT_TASKS_ENABLED=0 -e TURBO_CHAT_AI_ANSWER_SYNTHETIC=0 -e XAI_PRODUCTION_ENABLED=0 "$web" bash -ec 'yarn build && yarn build:css'
test -z "$(git status --porcelain)"
echo QA_ASSETS_PASS
docker restart -t 30 "$web" >/dev/null
curl -fsS --retry 20 --retry-all-errors --retry-delay 2 --max-time 4 -o /dev/null http://127.0.0.1:3001/up
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
check_containers
after=$(snapshot)
legacy_after=$(legacy_hash)
printf 'DB_AFTER\n%s\nLEGACY_AFTER=%s\n' "$after" "$legacy_after"
test "$after" = "$before"
test "$legacy_after" = "$legacy_before"
test "$(git rev-parse HEAD)" = "$candidate"
test -z "$(git status --porcelain)"
echo F2_ROOM_INSTRUCTIONS_QA_ACTIVATION_PASS
BASH
```
