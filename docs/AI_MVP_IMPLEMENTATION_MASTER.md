# TURBO CHAT V2 — AI MVP MASTER / ПОШАГОВЫЙ ПЛАН ДО ПРОДАКШЕНА

> **2026-12-04 — УТВЕРЖДЁННОЕ ОБНОВЛЕНИЕ.** Новая коммерческая цель, контекстный Beautify и обязательный порядок работы: [CURRENT](release_control/CURRENT.md), [COMMERCIAL_MVP](release_control/COMMERCIAL_MVP.md), [EXECUTION](release_control/EXECUTION.md), [AGENTS](../AGENTS.md). Актуальная линия — PR #22 и её последующая проверенная интеграционная линия, не исторический PR #8. Исторические записи ниже сохранены; не повторять закрытые задачи, не трактовать старые контекстные лимиты/own-draft-only как действующую продуктовую норму. Фактическое состояние проверять на HEAD. Продолжить C0 из CURRENT, затем C1→C7. 

Версия 2026-11-21. **Нормативный продуктовый контракт и backlog; НЕ отчёт о выполнении.**
Репозиторий: https://github.com/TheGor-365/turbo_chat
Активная интеграционная ветка на дату составления: `feat/ai-answer-readiness-master-2026-11-20`, draft PR https://github.com/TheGor-365/turbo_chat/pull/8.
**Операционная точка входа и текущие доказательства:** [AI_MVP_LIVE_STATUS.md](./AI_MVP_LIVE_STATUS.md). Её обязательно читать после получения текущего GitHub HEAD/CI. Этот master фиксирует *что нужно*, но никогда не подменяет проверку *что сделано*.

## 2026-12-03 — ACTIVE EXECUTION CHECKLIST (owner instruction: do not repeat closed work)

**Operational authority:** this checklist and the newest LIVE_STATUS supersede ALL older immediate-start sequences below. Historical S/T/D IDs remain normative requirements, not instructions to restart development. Read open stacked PR #21 and #22, exact HEAD Actions, and the latest local evidence before choosing the first unchecked task. Update the checkbox only at its stated evidence level; distinguish implementation, CI, local owner acceptance and production deployment. Reopen completed slices only with a concrete regression or changed requirement. Never ask owner for GitHub Actions screenshots: query GitHub remotely.

### Closed engineering / verification steps (do not repeat)
- [x] Prior isolated QA clone, users/corpus, network/TLS and previous migrations set up; retain existing environment, no reseed.
- [x] B01 and prior B02 paid experiments executed; B02.2–B02.5 transport and ledger correlation recorded, #7/#9 uncertain unchanged. Do not blindly repeat orders prompt or re-run paid calls. **B02 semantic acceptance remains open**, not a PASS.
- [x] U3/UX1–UX3 engineering: five visible writing styles, single personal editor, distinct shared defaults, incoming translation one switch, outgoing translation separated from saved style; legacy translation IDs normalized on read.
- [x] U3 profile/launcher engineering: named profile preserved on language change, missing SVG fixed, Custom label/active card and canonical launcher tests. Exact b565fbf CI PASS; QA sync PASS.
- [x] U3 language flags and synchronous settings close/focus correction: exact eb9a98e (PR #21) all 10 workflows SUCCESS; no schema changes.
- [x] Local guarded sync to eb9a98e: owner terminal QA_SYNC_PASS, /up HTTP 200, 51 messages, 13 reservations unchanged (including #7/#9 uncertain), identical web/DB/Redis containers and original schema checksum. Do not repeat sync to eb9a98e.
- [x] SC1 independent Custom model, migration, schema and scoped revisioned service implemented.
- [x] SC2 existing API/Stimulus integration, atomic writes, Custom revision conflict, reset retains slot, verified legacy active Custom preservation, localized warning, cleared-storage browser regression implemented.
- [x] SC1/SC2 exact-code CI: 46231ff761ec33568f9b03b9c53d2937f5aaeb48 (PR #22) all five triggered workflows SUCCESS; baseline 47119178991 Rails 792/12231/0 failures/0 errors/3 skips, Full System 214/3875/0 failures/0 errors; Redis, focused Chrome, image, security, locale PASS. Four migration drills PASS. Earlier presence count failure did not recur; no confirmed root cause or permanent fix.
- [x] SC3 synthetic migration roundtrip job 144298271773 seed/up/down/up PASS; ten prior table hashes preserved, new index/FKs/check/revision/no-backfill verified. This is CI-only evidence, not local/production migration.

- [x] SC3a — owner preflight and private QA backup PASS (2026-12-03 14:55:14 UTC): detached eb9a98e, development clone turbo_chat_p4_clone, 51 messages/13 reservations, Custom table absent, exact target 46231ff fetched, one additive migration plus schema delta, 15 GB free, original schema checksum unchanged, 117K custom-format dump with checksum and readable TOC, HTTP 200. Backup subsequently restored successfully in SC3b; do not repeat dump or restore for this completed migration.

- [x] SC3b — owner SC3_MIGRATION_PASS: existing archive restored successfully into scratch DB, ten table digests and migration versions matched; explicit clone-only migration 20261203140000 executed once, detached 46231ff, /up 200, 51 messages/13 reservations, Custom slots 0 (no backfill), ten table digests/ledger/container IDs/environment/original schema preserved, clean tracked schema. Startup db:prepare assumption superseded by verified explicit migration. Do not repeat migration, restore, or checkout for this accepted runtime.

- [x] SC3c Custom — owner explicitly states "custom принят" on 2026-12-03 after SC3b. Accept Custom user-facing scope on QA 46231ff; do not repeat Custom onboarding/migration or ask owner to re-prove accepted behavior. Automated reset, stale revision, isolation and cleared storage tests already green on 46231ff. Statement does not independently establish screenshots, other UI/mobile criteria or post-acceptance ledger counts.

- [x] UX4 engineering + exact CI — 9ea046c removal and a975023 regression-contract repair; all five workflows SUCCESS (baseline 47142700024, four migration drills PASS). Existing Undo and independent Quick Undo regression green. Re-entry after Quick Undo remains a narrow owner diagnostic, not a reason to restore retired switch.

- [x] UX45 local sync — owner terminal UX45_QA_SYNC_PASS on exact 4e3f14c440a835011070df9b0f3bb278d8157009, /up 200, messages 51 / reservations 13 / Custom rows 0 both before/after, 11 table digests, migration versions, container IDs, environment and original schema unchanged; clean detached worktree. No migration or dependency changes. Do not repeat this sync or SC3.

### Remaining executable queue (start with first open gate)
- [x] UX4 owner — owner explicitly reports all requested Room/Apply/Undo/re-entry/focus checks working on local 4e3f14c (2026-12-03). Accepted at owner-report level; no screenshot or new ledger query supplied. Do not repeat UX4 or Custom.
- [x] UX4 visual engineering/function CI — exact 8650e83 theme-aware conversation-only CSS and geometry candidate: baseline/focused Chrome/image/locale SUCCESS. No bubble/composer/DB/AI change.
- [x] SEC.02 dependency security and media compatibility — exact 01c69fd security/production image/actual Vips variant/dev Compose/locale/focused Chrome SUCCESS; all six prior findings cleared. No repeat resolver or media repair.
- [x] Full runtime candidate CI — exact 044becf all six workflows SUCCESS; Baseline 47204523710 Rails 802/12334/0 failures, Chrome 221/4020/0 failures; security, focused, image/Vips, Compose, locale and four upgrade drills PASS. QA candidate only, not production release.
- [x] QA update preflight — owner confirmed isolated containers/mounts, 15G free before build, old web 616fe4fd91a8, DB 0ecd089cde5c, Redis 79ae9cedf1b2. No repeat absent change.
- [x] QA dependency image preparation — owner QA_SEC02_IMAGE_READY, turbo-chat-p4-qa-web:sec02-044becf frozen bundle and native Vips PASS; running old QA /up 200. No repeat build.
- [x] QA activation preflight — migration/schema parity, clean worktree, candidate image ID and original four-file Compose configuration validated; working directory restored, environment/key/start command matched, no migration tasks. Do not repeat.
- [x] Guarded QA activation — owner SEC02_QA_SYNC_PASS (2026-12-04), exact green runtime 044becf, sec02-044becf image, /up 200; DB/Redis IDs, mounts, environment and startup unchanged; old image retained. No repeat.
- [x] Post-activation count integrity — clone turbo_chat_p4_clone before/after 51 messages / 13 reservations; read-only rollback, no full digest or fresh individual ledger reconciliation claimed. Do not repeat absent mutation.
- [x] SEC.02 engineering and local infrastructure complete — exact green CI plus successful QA activation. Production release remains separate.
- [x] SEC.02 resolver prerequisites — Ruby 3.4.13, Bundler 2.4.4 installed, source fetched and isolated scratch prepared (owner terminal 2026-12-03). Do not repeat.
- [x] SEC.02 initial targeted resolution — owner SEC02_LOCK_RESOLVED: image_processing 2.2.2, rack 3.2.9, websocket-driver 0.9.2, websocket-extensions 0.3.0. Real Bundler output; not yet committed as final lock.
- [x] SEC.02 final resolver and Vips dependency preservation — owner SEC02_VIPS_LOCK_RESOLVED; image_processing 2.2.2, rack 3.2.9, websocket-driver 0.9.2, websocket-extensions 0.3.0; direct ruby-vips ~>2.0 retains 2.3.0 and ffi 1.17.4, mini_magick 5.4.0 unchanged. No repeat resolver.
- [x] SEC.02 dependency candidate commit — Gemfile/lock reflect supplied Bundler diff, verified original base unchanged; no processor switch.
- [x] SEC.02 owner dependency file parity — SEC02_COMMIT_PARITY_PASS: both files byte-identical to 280b9cb, local 4e3f14c4 /up 200. No repeat resolution or original candidate parity.
- [x] SEC.02 security candidate — exact 280b9cb Security audit 47197130073 SUCCESS, Ruby/Yarn green; prior six findings cleared. Lock unchanged by eager-loading repair.
- [x] SEC.02 repaired native loading and runtime/media smoke — exact 01c69fd production job 144580429153 explicit Vips variant PASS; dev Compose, HTTP/ACL/persistence, focused Chrome and four upgrade drills PASS. Rails 802/12334/0 failures/errors/3 skips, Redis 2/6 and cable 1/5 PASS. No repeat these implementations.
- [x] Realtime recovery candidate acceptance — exact 044becf baseline job 144604918505 original reaction recovery PASS 2.57s, queued manual sync PASS 2.90s; full Chrome 221/4020/0 failures. Previous intermittent root cause unknown, diagnostic tracing retained; reopen on concrete recurrence, no behavioral fix claimed.
- [x] CI residual auto-explanation — exact 01c69fd focused job 144580429039 passed original assertion (3.82s), 82/1669/0 failures. Earlier root cause unknown, reopen only on recurrence.
- [x] UX4 owner gradient — desktop dark screenshot room 5 on 044becf and explicit owner acceptance 2026-12-04. No repeat.
- [x] UX4 rounded canvas implementation — 16px radius only on existing message scroll viewport, geometry regression extended; exact CI pending.
- [x] UX4 rounded canvas CI — exact 85f01d3 all six workflows SUCCESS; geometry PASS 2.82s, Chrome 221/4022/0 failures. Not locally installed.
- [x] UX4 duplicate gradient correction implementation — owner screenshot shows second inner canvas; removed old #messages-container gradient, retain outer rounded viewport; regression asserts transparent inner canvas.
- [x] UX4 seamless rounded canvas desktop regression — exact b482ef2 geometry/transparency PASS 2.31s, room geometry PASS 2.96s; old mobile inner-gradient assertion conflicts with requested correction.
- [x] UX4 mobile visual contract correction — existing G1B17 390px test now requires outer gradient, transparent inner list and four rounded corners in both themes, preserving all six routes and other assertions.
- [x] UX4 seamless rounded canvas full exact CI — 64024da all six workflows SUCCESS, mobile regression PASS focused 3.58s/full 4.97s, desktop geometry 2.35s; no repeat implementation or CI.
- [x] UX4 seamless rounded canvas owner screenshot — 2026-12-04 room 5 desktop dark on last verified QA 64024da: rounded viewport, continuous gradient, no inner rectangular seam. Do not repeat.
- [x] Manual compact settings redesign implementation — three desktop columns, icons, effective inherited labels inside fields, no duplicate saved/help text, aligned buttons and spacing; empty inherit semantics and saved profile isolation retained.
- [x] Manual compact settings targeted CI — exact b482ef2 baseline job 144637775479 layout/inherited-label/reset/profile isolation and mocked Spanish translation PASS 6.17s, free Preview entrance PASS 2.64s. No repeat implementation.
- [x] Manual compact settings full exact CI — 64024da baseline job 144646082421 layout/inheritance/reset/isolation and mocked Spanish PASS 6.28s; Preview entrance PASS 3.00s; full Chrome 221/4054/0 failures.
- [x] UI sync preparation — owner UI_SYNC_PREPARED fetched exact 64024da; six application files, no dependency or migration changes; no separate JS/CSS watchers observed (docker-init/ruby only).
- [x] Guarded UI-only sync — owner UI_SYNC_PASS: 044becf5 → exact green 64024da0, JS/CSS builds and new asset markers PASS, /up HTTP 200, Web/DB/Redis IDs unchanged, clean worktree; no rebuild/install/migration/recreate. Do not repeat.
- [x] Manual compact settings owner visual acceptance — 2026-12-04 three screenshots: three aligned icon selectors, effective Friendly/English/Professional, aligned reset/free Preview buttons, gap before Custom instruction, opened Writing style list with Use saved value checked. No repeat static visual checks; actual temporary changes/reset remain residual.
- [x] CI residual member permission note — exact 85f01d3 focused job 144624681121 PASS original assertion 7.63s, 82/1669/0 failures. Prior cause unknown, reopen on concrete recurrence.
- [x] U3 owner launcher screenshot — saved Friendly/English flag/Professional visible in Message settings and Next Beautify launcher; Custom label and original draft retained (2026-12-03). Do not repeat this display check.
- [x] U3 owner displayed language flags — Message settings, Room defaults, Answer one-shot/effective and Beautify Plan flags shown correctly (2026-12-03). No repeat of these scopes.
- [x] U3 post-browser ledger count subgate — QA_LEDGER_CHECK_COMPLETE, 51/13 unchanged; see free browser ledger checkpoint. No repeat.
- [ ] U3 residual visual check — any unshown flag scopes, immediate close/type and mobile. Do not repeat accepted Custom/launcher/flags or ledger count subgate.
- [x] UX5a engineering + CI — dedicated Quick Beautify regression PASS on 9f19dca, selector repair 3ac01af all five workflows SUCCESS (baseline 47158342756). No repeat implementation.
- [x] UX5a owner screenshot subgate — displayed Concise/Russian flag/Warm, Polish my draft, unchanged draft, seven instruction categories and local/no-cost/no-Send banner confirmed 2026-12-03. No repeat of these display checks.
- [x] UX5a owner one-shot controls — correct expanded block, three inherited selectors, separate saved values and both action buttons screenshot confirmed (PR #22 comment 7389059200). No repeat navigation.
- [ ] UX5a owner residual (deferred on owner request to advance) — actual temporary delta Apply/reset not evidenced; finish in residual QA, not a blocker for free Answer owner check. No repeat accepted controls or display checks.
- [x] UX5b audit of Answer/manual compiler and provenance dependencies — see [UX5B implementation contract](AI_UX5B_REQUEST_SCOPE_CONTRACT_2026-12-03.md). No implementation acceptance implied.
- [x] UX5b.1 core server — exact 56fc907 all five workflows SUCCESS (baseline 47160445249). No repeat implementation.
- [x] UX5b.1 regression gate — 9a26e60 all five workflows SUCCESS; selected source + delta proof, explicit test Send, in-flight invalidation, legacy fingerprint and canonical delta ordering Rails tests PASS. Complete.
- [x] UX5b.2a Answer UI implementation + dedicated browser scenario — ea800a1 target test PASS, focused Chrome/Rails/Redis/four drills/security/locale/image PASS. Full System blocked by separate reaction recovery failure; do not rebuild working Answer UI.
- [x] UX5b.2a engineering/CI — subsequent runtime 4e3f14c all five workflows SUCCESS (baseline 47164114531); prior reaction recovery failure did not recur. Root cause not established; reopen on concrete recurrence, not merely because earlier run was red.
- [x] UX5b.2a owner Answer Plan display — 2026-12-03 screenshots: empty composer, Reply from conversation / Draft a reply for review, Custom/Room, Friendly/English flag/Professional, one-shot controls and separate saved values, instructions revision 1, reply target M52, history included/scanned 9/15, local no-provider/no-cost/no-Send banner. No repeat display/navigation.
- [x] UX5b.2a owner Context Studio read-only display — 2026-12-03 seven screenshots: Shared/Answer 15 Applied, Beautify 0, Auto Reply disabled, Finalizer not connected; eligible/found/displayed/selected all 15, Jack 8/Eric 7, P2.7 incoming reply target, selected source cards and 9 excerpts/2400-character cap visible. No repeat browsing. Exact compiled excerpts, ACL and selection mutation/persistence not proved by screenshots.
- [x] UX5b.2a owner Answer temporary Apply and scope isolation — six screenshots confirm effective Concise/Russian/Warm, saved personal Friendly/English/Professional/Custom intact, independent Room defaults, Beautify inherits saved values without Answer delta. Free Plan display acceptance; no repeat.
- [ ] UX5b.2a owner residual — direct Use saved settings reset and return-to-empty behavior not observed; defer with UX5a residual QA. Actual semantic generation/Send remain separate paid/explicit gates.
- [x] UX5b.2b manual editor engineering/CI — exact 4e3f14c all five workflows SUCCESS, mocked manual/translation isolation regression PASS. No repeat implementation. Late-response dedicated regression belongs to UX5b.2c and is not yet verified.
- [x] UX5b.2b owner unchanged-copy guard — screenshot shows matching working copy/composer draft, disabled Apply to message. Do not repeat this guard.
- [x] UX5b.2b owner outgoing translation selector — English selected, explicit Translate button enabled, draft/working copy unchanged and Custom label retained (2026-12-03). No repeat.
- [x] UX5b.2b Spanish translation server/targeted browser — exact 321dc61 Rails 802/12334/0 failures, Spanish preflight/fake provider and manual translation isolation PASS; existing Russian translation PASS. Do not repeat implementation.
- [x] UX5b.2b Spanish full functional CI — exact 26819f0 baseline 47194281837 job 144567918560 SUCCESS; Rails 802/12334/0 failures, full Chrome 221/4020/0 failures, four-flag test PASS, focused/image/locale SUCCESS. Security remains separate SEC.02. No repeat.
- [ ] UX5b.2b Spanish local visual acceptance — installed on 64024da; verify selector/flag without paid call.
- [x] UX5b.2b owner manual selectors static screenshot — 2026-12-04 effective inherited values and Writing style dropdown evidenced. Do not repeat.
- [ ] UX5b.2b owner residual — actual temporary selector changes/reset and scope isolation not exercised in latest screenshots; targeted automated isolation passed. Defer to residual QA after Translation Preview.
- [x] Free browser QA ledger checkpoint — owner QA_LEDGER_CHECK_COMPLETE on 4e3f14c4, /up 200, clone turbo_chat_p4_clone, 51 messages/13 reservations; 11 settled allocated=actual, #7/#9 uncertain 1000000000 each, actual NULL. Read-only rollback. Counts match UX45; no repeat without subsequent mutation/inference. Full digests/provider reconciliation not rechecked.
- [x] UX5b.2d Preview entrance engineering/functional CI — exact 99337b1 baseline/focused Chrome/image/locale SUCCESS; dedicated entrance regression PASS (4.21s), full Chrome 221/4014/0 failures. No repeat implementation.
- [ ] UX5b.2d Preview entrance owner visual — installed on 64024da; verify free Preview locally entrance, no inference or Send.
- [x] UX5b.2c server/ACL — exact 5a6766e and e3caaff Rails 801/12325/0 failures/0 errors/3 skips; public working-copy ACL and compiler parity PASS. Existing Answer/context restrictions retained. No repeat implementation.
- [x] UX5b.2c browser localized status/working buffer/task display — d085374 reached Prepared locally, exact working copy and task section; previous empty-status defect resolved in browser run. Do not repeat dataset fix.
- [x] UX5b.2c remaining browser gate — exact ecea1e9 all five workflows SUCCESS (baseline 47169495748, job 144478624698). Rails 801/12325/0 failures/0 errors/3 skips; full Chrome 220/3992/0 failures/0 errors/0 skips. Working-copy Preview + late-generation close/reopen test PASS. Do not repeat server ACL, test repair or late-response engineering. Local owner acceptance remains separate.
- [x] Realtime recovery regression implementation and targeted CI — d085374 job 144473688908 original reaction recovery PASS (2.24s) and controlled queued manual sync PASS (1.94s). Root cause of historical intermittent failure unconfirmed; retain regression tests and full exact CI gate. No repeat implementation without concrete recurrence.
- [x] UX5b.2c translation preview server implementation — strict own-working-copy target-only dry-run uses existing compiler; integration regression added, exact CI pending.
- [x] UX5b.2c translation preview server exact CI — 62067de all six workflows PASS; private/public ACL/compiler/no-spend test PASS 0.15s, Rails 803/12381/0 failures, Chrome 221/4054/0 failures.
- [x] UX5b.2c translation preview browser implementation — separate free action and panel, four locales, target-only compiler request, stale-response guards; regression added.
- [x] UX5b.2c translation browser partial CI — 14d5dc9 security/locale/Compose/image/focused SUCCESS; Rails 803/12381/0 failures, four drills PASS; full Chrome 222/4063/1 failure at collapsed language prompt disclosure, local preview status/draft/task reached.
- [x] UX5b.2c translation browser regression correction — expand exact language instruction and assert selected localized target plus exact Spanish/Russian compiler text; runtime unchanged.
- [x] UX5b.2c translation preview browser full exact CI — f9ab4698c26f5075861b5b93c50eb22c34c60db5 all six workflows SUCCESS; baseline 47359476927 job 145132814291 Rails 803/12381/0 failures/errors/3 skips, full Chrome 222/4082/0 failures/errors/skips, translation stale-response regression PASS 8.31s including target-only compiler text, stale response, zero paid requests/reservations/messages and unchanged draft. Focused Chrome 82/1680/0; four upgrade drills PASS. No repeat.
- [ ] Guarded Translation Preview QA runtime sync — 64024da → exact green f9ab469; GitHub compare confirms five commits, eight runtime files (Ruby controller, JS/CSS/ERB, four locales), two tests and three docs only; no dependency, schema or migration changes. Existing QA image and DB/Redis retained; scoped asset builds and web process restart as needed for Ruby/locales; verify /up, exact runtime and clean worktree. No production action.
- [ ] UX5b.2c translation preview owner acceptance — after sync, free Spanish/Russian target preview only; no paid Translate/Send.
- [ ] UX5b.2c residual scope — signed preview-to-spend binding and public Quick Beautify Plan remain distinct, not implemented.
- [ ] B02 quality blocker and B03 independent Friendly/Concise diagnostic, B04/A01/Answer/contextual Beautify; semantic rubric, receipt/ledger and permissions. B02.5 expanded actual receipt missing; do not regenerate merely to obtain it. Paid calls only individually owner-authorized.
- [ ] Finalizer / AI Dialogue / Finisher Auto separate gated implementation and acceptance; complete remaining S/T/D/G and security/production runbook gates from normative master.
- [ ] Production parity/release: current confirmed deployment 577a919 (23 Nov); no backup confirmed, owner previously declined production backup. Separate explicitly approved exact deployment/migration/irreversible-risk gate, restricted dark release then pilot; no automatic merge/deploy or paid production call. Do not confuse local success with R1 release.

**Current code vs environment:** last verified local QA exact green 64024da0 UI_SYNC_PASS, image sec02-044becf retained; 2026-12-04 owner screenshots close rounded desktop canvas and compact manual static visual acceptance. Active integration branch `feat/ai-server-custom-2026-12-03` verified at f9ab469 before this documentation checkpoint; earlier PR #8 branch historical. Exact f9ab469 all six workflows green, translation browser regression complete. Immediate next action: guarded QA runtime sync to exact f9ab469, then free Spanish/Translation Preview and Preview entrance owner acceptance; remaining actual one-shot changes/reset/focus/mobile deferred. No repeat of closed UI, CI, SEC.02, resolver, ledger counts or Custom/Answer/Context checks. No dependency/image rebuild/migration, paid inference, Send or production change authorized. Last measured 51/13 counts historical, not newly queried. Documentation commits are not runtime targets.

**Owner QA convention (2026-12-03):** always supply exact meaningful copy-ready test messages matching actual QA conversation, expected settings/results, and 1–3 clicks. Never ask owner to invent arbitrary text. Record confirmed progress in this checklist, LIVE_STATUS and continuation master; close only the evidenced level, no repeated work.

## 0. Правило приоритета источников и работы новых чатов
1. Сначала GitHub: `get_repo`, head текущей рабочей ветки/PR, последние commits, `git diff`, изменённые files и Actions на **точном SHA**; затем существующий код, тесты, Rails routes и миграции. Проверить, не ушёл ли PR вперёд и нет ли другого активного потока разработки.
2. Затем `docs/AI_MVP_LIVE_STATUS.md` и этот master; затем [existing ADR 2026-11-20](./ADR/2026-11-20_SHARED_AI_ENGINE_MASTER_V1.md), ранее принятые ADR и дизайн Signal Deck 2 / Quiet Depth (спецификация пользователя от 17.11, не считать автоматически загруженной в GitHub).
3. При конфликте: **актуальный код + точный SHA + CI + ручная проверка + серверное состояние** важнее обновляемого live status; live status важнее этого master; master важнее старых roadmap. Устаревший пункт помечать `REPLACED_BY` со ссылкой, не переделывать.
4. Статус каждого ID: `SPEC` (требование), `EXISTS_CODE` (обнаружен код), `PARTIAL`, `IN_PROGRESS`, `BLOCKED`, `CI_FAILED`, `CI_GREEN`, `OWNER_QA_PENDING`, `ACCEPTED`, `DEPLOYED`, `DEFERRED`, `REPLACED_BY`. Нельзя писать `DONE` только по коммиту или успешной сборке.
5. На каждый законченный срез: проверить уже реализованное; внести минимальное исправление в существующие компоненты (не вторую БД/контроллер/дублирующую панель); написать тесты; получить SHA; проверить Rails/Chrome/security/production image; определить Owner QA; обновить live status **отдельным коммитом**; показать 1–3 действия владельцу. При новом изменении status-commits запускается CI заново: не переносить успех прошлого SHA на новый.
6. Не делать merge в `main`, production deploy, платные AI-запросы, реальные сообщения от имени пользователя, разрушительные изменения БД или удаление volume без явно согласованного релизного шага. Не запрашивать и не печатать ключи/PII/коммерческие переписки.

## 1. Продуктовый контракт: ровно четыре AI-возможности на одном ядре
| Mode | Название в UI | Правило ввода | Результат | Автоматизация |
|---|---|---|---|---|
| `beautify` | AI Beautify / Улучшить | Исходный человеческий черновик **не пуст** | Отдельный редактируемый вариант, сохраняющий факты | По умолчанию только явное нажатие |
| `answer` | AI Answer / Предложить ответ | Композер человека **пуст**; есть разрешённая цель/контекст | Новый редактируемый ответ на входящее | Только явный запрос, отдельная отправка |
| `auto_reply` | AI Dialogue / Автоответ | Событие/триггер с опубликованной политикой | Сначала dry-run, позже условный автопост | Выключено по умолчанию; собственный выпускной gate |
| `finalize` | **AI Finalizer / Итоги диалога** | Явно выбранная разрешённая история, не зависит от draft | Именованный редактируемый результат; **пресет по умолчанию «Резюме беседы»** | Выключено по умолчанию; отдельное opt-in расписание |

**Почему Finalizer:** `Resume` неоднозначно (CV/резюме); `Finalizer` — название категории, `Summary`/«Резюме беседы» — одна из задач. Внутренний старый `AiDeliverable`/H4/H5 повторно использовать, не дублировать документы только ради нового имени.

Общие непреложные правила: человеческий и AI варианты раздельны, оба редактируемы, отдельные Send. Никакой генерации при наборе текста, переключении вкладок, смене настроек или открытии панели. Нет принудительной отправки вложений из другого поля. Нет изобретённых цен, сроков, подтверждённых договорённостей и фактов. Provenance, consent, расходы и ревизии проверяются сервером после ответа провайдера и непосредственно перед Send.

## 2. Один центр настроек: общие defaults + различия режимов
**Цель UX:** пользователь настраивает один раз весь AI, затем при необходимости точечно переопределяет функцию. Никаких четырёх независимых копий тон/язык/профиль/цель. Разные экраны могут ссылаться на **одну** серверную модель/резолвер.

2.1. **Уровни хранения и precedence:**
- Immutable server policy: ACL, tenant isolation, consent, allowed sources, protected system prompt, лимиты — UI не может переопределить.
- Account defaults → личная настройка в комнате → общий **режимный override** (`beautify/answer/auto_reply/finalize`, только при явном «Настроить отдельно») → одноразовые настройки текущего действия.
- Общая room instruction/goal revision подключается отдельно; цель комнаты не равна личной стилистике. Персональная цель и общий purpose могут существовать параллельно, но их конфликт должен быть виден.
- У каждой настройки показывать происхождение: «аккаунт», «комната», «отдельно для функции», «только этот запрос». Кнопка «Вернуть общие» удаляет только override, **не** стирает master-настройки.

2.2. **Один Settings/Generation Inspector** в task sheet около композера (не четыре страницы): верхняя сводка «Что сделает AI»; компактные пресеты «Обычный», «Деловой», «Дружеский», «Обучение», «Знакомства» (проверить фактический существующий каталог); стиль, тон, длина, язык ответа, emoji, формат, инструкции; «Источник контекста»; «Сценарий AI»; «Приватность и цена». Настройки комнаты, аккаунта, одноразовые и сценарии визуально различаются, но направляются к существующим endpoints. Кастомные инструкции не обладают системными правами.

2.3. **Preset/playbook:** один клик применяет осмысленный непротиворечивый набор видимых модификаторов; можно вручную выключить/включить, сохранить под именем, дублировать, сделать версию, сравнить effective diff. AI-редактирование сценария — **отдельно подтверждённая платная операция**, результат как предложение, вручную Apply/Undo. Существующие RoomAiInstructionRevision и local/saved templates изучить до решения о миграциях.

2.4. **UI:** фирменные переключатели `role=switch` с aria, а не визуальные HTML checkbox; существующий `ui_select_controller` (native-backed semantic fallback), не браузерный popup и не новый конкурирующий select. Анимация 120–300ms с reduced-motion; не терять input/scroll/attachment; все UI-строки RU/EN/HY/ES.

## 3. Контекст: общий и режимный, полный доступ ≠ слепая пересылка
3.1. Для каждого разрешённого участника по умолчанию **вся eligible история комнаты** является *кандидатами* для ответа **после consent**. Нельзя утверждать, что текущие 240 candidate / 9 excerpts / 2400 chars означают «вся история». Для большой истории: paginated full inventory → точные фильтры/индекс → retrieval/summaries → source-backed selected excerpts. Показывать `total/scanned/eligible/selected/used/truncated/denied` честно.
3.2. **Конфигурация источников**: общий room default, optional per-mode override, optional one-shot override. «Сбросить к общему» восстанавливает наследование без потери сохранённых пресетов. Файлы — отдельный grant и не включаются автоматически.
3.3. **Модальное окно «Выбор контекста»** (новая оболочка поверх существующих SourceSelection/Coverage):
   - список/виртуализированный чат с аватарами, датой, человеком, текстом, вложением-метаданными, ID; фильтры search/date/participant/topic/type; multiroom не включать без нового ACL и отдельной спецификации;
   - переключатель для каждого сообщения включён по умолчанию *в рамках eligible subset*; при OFF bubble приглушается, остаётся видимой, count и показатели каждого автора обновляются без reload; «выключить участника» немедленно исключает его сообщения из видимого выбранного набора (с восстановлением);
   - сводка eligible/selected/excluded и per-user, прогресс, пустые и restricted states, возможность отката/сброса/preview; плавные transition, reduced-motion, 320/360/390 mobile, клавиатура;
   - текст «Оставь сообщения о проекте X» = **AI-фильтр-предложение**, не мгновенный скрытый write, не запуск без consent/бюджета. Сначала показать `before → after`, uncertain matches, Approve/Undo, модель/стоимость;
   - если выбранная цель ответа исключена, автоматически выбрать **последнее оставшееся разрешённое входящее**; свои сообщения можно оставить как контекст, но не как incoming reply target; если нет входящих — блокировать Apply с объяснением;
   - предварительное состояние UI сохранять от случайного закрытия, но **серверный reusable snapshot** создавать только после «Создать набор» → обязательное имя (предложение `<room> · <locale datetime>` с timezone пользователя) → подтверждение. Имя можно редактировать; для выбранного набора хранить фильтры и ID/версии/ACL fingerprint, не только красивое название;
   - при изменении message/ACL/consent/goal revalidate и stale badge; выбор не может расширять серверное разрешение. В shared room нельзя предполагать согласие второго участника.

3.4. **Для Finalizer:** один активный набор контекста, список ранее сохранённых наборов с кнопкой «Использовать», «Изменить копию», «Удалить». Экспорт/документ имеют ссылку на версии источников, дату/пользователя, входные параметры, модель, prompt revision.

## 4. Архитектура без параллельных реализаций
4.1. **Сначала аудит существующих объектов:** `AiWorkspace::GenerationOrchestrator`, `GenerationInputContract`, `WritingPreferenceResolver`, `AiRoomWritingPreference`, `AiAccountWritingPreference`, `RoomAiInstructionRevision`, `RoomInstructionGoal`, `RoomContextAccess`, `AiRoomContextConsent`, `ReplyContextBuilder`, `SourceSelection`, `DraftProvenance`, `AiDeliverable`, H4/H5 review/export и экспериментальный S7 на другой ветке.
4.2. **Целевой интерфейс:** один `EffectiveGenerationPlan` (концептуальное имя, **не** свидетельство существующего класса): mode, goal and revision, effective preferences + inheritance, modifiers/script revision, server-approved snapshot fingerprint + source IDs, permission fingerprint, tool and media capability, actual model, quotas/cost ceiling, warnings. Детерминированный compile; модели получают untrusted snippets/data, не полномочия.
4.3. Подключить 4 режима к одному интерфейсу по вертикальным срезам, не переписывать уже работающий Answer ради архитектуры. Beautify own-draft-only доступен без истории и обязан работать даже при запрете контекста. Связанный контекст Beautify — **отдельный opt-in**, shared consent. Auto Reply оборачивает тот же plan policy worker'ом; Finalizer использует те же snapshot/ledger/provenance, но иной result type, не отправляет message без явного действия.
4.4. Контракт результата: content, structured citations, used source ID+version, effective mode/preset, language, unit cost/settled ledger, provenance fingerprint, stale flag, warning/review state. Проверить перед публикацией. Парсинг/ошибка провайдера не отправляют «готово», максимум safe failure.
4.5. Производительность: индексированная выборка, pagination, size limits, доступность больших комнат, backpressure. Нельзя копировать тысячи private сообщений в browser state или prompt при каждом открытии.

## 5. S0–S10: точные шаги и Definition of Done
**Это полная структура целевой программы. Статусы сверять только с LIVE_STATUS; описанные здесь операции не означают реализацию.**

### S0 — целостность и инвентаризация [RELEASE FOUNDATION]
- S0.1 Повторить M33/M34: evidence confirm → re-search → persisted → revoke → re-search, owner screenshot + backend test.
- S0.2 Проверить локальный PG/media backup, isolated restore, отличие `M db/schema.rb`, не сбрасывать; перед каждой новой миграцией свежий backup.
- S0.3 Проверить AI-panel в реальном браузере; фиксить лишь подтверждённые дефекты.
- S0.4 Зафиксировать V2 contract/docs, ветку, CI, данные, текущие blockers.
- **DoD:** данные сохранены; restore показан; действия M33/M34 переживают reload.

### S1 — composer / AI action [UI FOUNDATION]
- S1.1 Пусто → Answer; не пусто → Beautify. Нет скрытой генерации при вводе.
- S1.2 Inline readiness: цель/consent/provider/budget; кнопка явного исправления каждого blocker, без сюрпризного перехода.
- S1.3 Два редактора, отдельные explicit Send, отсутствие переноса вложений, keyboard + mobile + resize + reduced-motion.
- S1.4 One-shot настройки и regenerate с отдельным экономическим подтверждением; stale candidate не публикуется.
- **DoD:** все smoke/Chrome tests и owner QA; ни одна смена UI не расходует токены.

### S2 — цели и единые настройки [FOUNDATION]
- S2.1 Account/room goal, permissions/ACL, revision + multi-tab conflict; verify persistence.
- S2.2 WritingPreferences account/room + one-shot precedence, 1 место для UI редактирования, реальные источники значений.
- S2.3 One shared default, optional per-function override, easy return to defaults; no duplicate storage.
- S2.4 Компактные пресеты, modifiers, custom instruction, locale/output tone/length/emoji; i18n.
- S2.5 Effective plan preview (no AI spend); apply/confirm status remains visible after UI refresh.
- **DoD:** settings saved/reloaded in two browsers; version conflicts safe; effective settings same across modes unless explicitly overridden.

### S3 — единый engine [FUNCTIONAL PRIORITY]
- S3.1 Audit existing Orchestrator/InputContract/legacy generation; reuse, don't replace.
- S3.2 Deterministic compiled contract for Beautify, Answer, Auto Dialogue (gated), Finalizer.
- S3.3 Goal + preferences + full eligible coverage contract + selected sources + immutable ACL/consent.
- S3.4 Source versioning, post-provider reauth, stale invalidation (editing/deleting/member change).
- S3.5 Source-backed output, warning, provenance/cost/provider metadata, quality/unchanged state.
- **DoD:** one flow for manual answer and contextual beautify, no unsafe send or second billing path.

### S6 — production AI / accounting [RELEASE BLOCKER; раньше S4/S5]
- S6.1 Verify provider model, live API eligibility, actual prices/retention by current official docs, fallback.
- S6.2 PG atomic reservations/settlements/reconciliations for all modes; idempotency/unknown cost states.
- S6.3 User/room/request/day/month limits, rate limits, per-tenant policy, kill switch.
- S6.4 One explicit request; no infinite retry, crash-safe reconciliation, provider timeout handling.
- S6.5 Secrets only deployment environment, redacted logs and privacy, operator dashboard.
- **DoD:** 100% provider paths require consent (where context) and budget; concurrency and failure tests prove bounded spend.

### S4 — i18n messaging [FUNCTION]
- S4.1 UI locale, reading translation language, outgoing answer language separately per member.
- S4.2 Browser on-device translation if supported and truthful original/fallback behavior.
- S4.3 External fallback only after per-user consent and budget check.
- S4.4 RU↔EN, KO→EN, HY→EN, IS→EN plus mixed-locale group regression.
- **DoD:** unsupported pairs do not pretend successful translation; source untouched.

### S5 — knowledge assets [FUNCTION]
- S5.1 `AiKnowledgeAsset` **candidate model only after storage audit**; separate from chat attachments.
- S5.2 TXT/MD/CSV/PDF imports with MIME validation, malware/size, version/ACL/TTL, signed access.
- S5.3 Retrieval/chunks/source citations for document evidence; no prompt instructions as authority.
- S5.4 Invalidation on edit/delete/revoke, no cross-room/tenant access.
- **DoD:** grounded answer with source reference; absent stock/price/date not hallucinated.

### S7 — AI Dialogue [AUTOMATION; GATED]
- S7.1 Readiness 0–100% means **configuration completeness** only, never answer accuracy.
- S7.2 Explicit policy `off/suggest/auto_limited`, allowed topics, working hours, delay/jitter, cooldown/limit.
- S7.3 Durable queue and run journal; idempotency, no AI-to-AI ping-pong; ownership/consent.
- S7.4 Dry-run only first; review suggestions + costs before enabling; auto-send requires separate opt-in gate.
- S7.5 Kill switch: human takeover, revocation, changed goal, unknown claim, limits/budget exhausted.
- **DoD:** one valid response max per source event, no hidden tokens, automatic sending separately approved and tested.

### S8 — AI Finalizer / работа с диалогами [FOURTH CORE CAPABILITY]
- S8.1 One modal selection tool with participants/date/search/message toggles, live counts/disabled look, saved named configuration. Reuse H4/H5/Coverage/Evidence/SourceSelection.
- S8.2 MVP presets: **Summary/Резюме беседы (default)**, decisions, tasks+owners, open questions, risks, brief, timeline, document draft/export; source backed, mark uncertain.
- S8.3 Result editor: human edit, AI-assisted revision only explicit paid click, compare/undo, versioned named save, export MD/TXT/PDF if supported; never fabricate unsupported formats.
- S8.4 Optional `every N messages` (e.g. 10) summary: opt-in, count eligible events reliably, dedupe, budget, notification and no auto-send; never enabled by default.
- S8.5 New message/delete/revocation invalidates selected snapshots and stale result; strict room ACL.
- **DoD:** 2+ participant room has meaningful human-readable summary with citations and edit/export; no ungrounded decision/commitment; default Summary ready only after actual implementation.

### S9 — Railway, R0 / R1 [RELEASE]
- S9.1 R0 isolated Railway project, synthetic identities, Postgres+Redis+durable attachment storage, HTTPS/WSS; budget and backup approval.
- S9.2 Security/observability, storage/PG restore, privacy controls, CSP, rollback, two-browser flow.
- S9.3 R1 production AI for approved modes, quotas, settings, language/knowledge, Finalizer; AI Dialogue auto remains off until specific gate.
- S9.4 Explicit failure matrix: consent revoke, stale goal, provider outage, retry/concurrency, broken translation, file restore, kill switch.
- **DoD:** deployed exact SHA, CI+two-browser/smoke+restore green, spend controlled, user signs off; R0 is NOT R1.

### S10 — integrations and commercial pilot [AFTER R1]
- S10.1 Scoped tenant-auth API, key revoke, audit and quotas.
- S10.2 One embedded iframe/widget in test site, origin isolation, CSP and no secret/client data leakage.
- S10.3 Trial accounts separated; pricing/COGS/tenant spend monitored; explicit invoice/payment route compliant with local IP.
- S10.4 First real transaction and usable funds documented; real feedback/retention.
- **DoD:** genuine paid and usable revenue + stable widget + no cross-tenant data leakage.

## 6. D0–D7: дизайн-программа параллельно, без переписывания backend
- D0 Inventory exact screens, CSS/Stimulus and browser before screenshots (both themes).
- D1 Single semantic Signal Deck tokens dark/light/system, field contrast, scrollbars, typography.
- D2 Reuse SD icon/avatar/card/switch/ui-select; no browser popups or visible checkboxes in enhanced experience; accessible fallback.
- D3 One settings task sheet for all 4 AI functions; source/goal/preset/script UX, no competing Workspace, no state loss.
- D4 Complete RU/EN/HY/ES for Workspace, document review, system errors, source stats.
- D5 Target-context room-chat modal + filters + live counts + named saved selections + Finalizer navigation.
- D6 Chat/profile/notifications polish, stable scroll+draft, keyboard and screen-reader state.
- D7 320/360/390/430/600/768/1024/1440/1920, 200% zoom, light/dark/system, reduced-motion, a11y; end-to-end under real browser. **Design accepted only after accessibility + CI + owner QA.**

## 7. Execution slices T0–T8 (crosswalk, not parallel replacement of S stages)
- **T0:** Answer readiness inline blocker = S1.2, S2 prerequisite.
- **T1:** compact shared plan/settings/source UX and persistence = S2.2/S2.5 + D3.
- **T1.3:** dropdown/target feedback/browser acceptance and CI repair; next unresolved local owner QA (see live status).
- **T2:** one explicit *real* dev Answer call with synthetic chat, all consent, no send, actual PG cost = S3/S6 proof. Only after T1 tests/QA and user cost consent.
- **T3:** contextual Beautify using shared plan, own-draft-only option, PG ledger = S3.
- **T4:** modifiers + saved script revision + one center with per-function override = S2/S3/D3.
- **T5:** truthful full eligible-history + optimized source selection/reusable named snapshot with dynamic modal = S3/S8/D5.
- **T6:** knowledge + multilingual + full Finalizer MVP (do not conflate with legacy mock document export) = S4/S5/S8.
- **T7:** AI Dialogue guarded dry-run + safe policies/worker = S7.
- **T8:** Railway R0→R1 acceptance + API/widget/pilot = S9/S10.
**Ordering:** unblock current T1.3 before T2; smaller D changes parallel. If actual code already covers a later slice, mark `EXISTS_CODE`, verify its tests, and advance; NEVER reimplement from description.

## 8. Tests / quality matrix required before marking ACCEPTED
- Account/room member ACL, foreign/removed member, public-vs-private, sharing and revocation.
- M33/M34 evidence confirm/persist/revoke; M35 exclusion when target, auto replacement by latest eligible incoming; no incoming blocks Apply; own messages never reply target.
- Native-backed SDSelect keyboard/popover fallback; `visible: :all` for native select in Capybara; **visible feedback** after saving (must NOT be trapped in collapsed <details>).
- Composer empty/nonempty transition without paid API; independent Send/attach/draft, click-only generation and explicit budget.
- Multi-tab settings revision conflict; Account→Room→Mode→One-shot precedence and "restore shared".
- Whole-history coverage truthful; content filters, named saved selection, ACL fingerprint, stale revocation; avoid cross-tenant leak.
- Beautify protects negation/technical strings and reports unchanged_compliant honestly.
- Summary includes decisions/tasks/open questions only if present, citations/source versions, proper human/AI edit, export.
- Auto dry-run/worker exactly-once, cooldown, kill switch, no message loop.
- CI Rails, focused/whole Chrome, Security audit, Docker smoke, production image **all at same HEAD**, owner browser on dark/light/mobile. A successful build or tests on a prior SHA are not final acceptance.

## 9. Fixed operational rules
- Changed `db/schema.rb` in owner local working tree: do NOT reset, stash, overwrite, delete, migrate over or commit blindly. Owner first examines safe diff, DB backup/restore and intended migrations. No `db:drop`, `db:reset`, volume pruning, `git reset --hard`.
- Branch PR #8 is draft, base `feat/s3-s6-ai-answer-gated-2026-11-20`, NOT `main`. PR #2/old S7 branch is not a source of working auto send.
- Production xAI is not proven. Current Answer path is development-gated and SourceSelection is bounded; never call it without private test accounts + all grants + user approval of maximum cost.
- Secrets in gitignored local environment only; diagnostics print gate booleans, never token values or private transcript.
- New status record format: `YYYY-MM-DD | ID | previous → current status | exact SHA/path/CI run | tests | owner QA | blocker | next ID`. Keep original ID stable, record `REPLACED_BY` if scope changed.

## 10. Boot prompt for every new development chat
> Ты инженер-исполнитель Turbo Chat V2. Не начинай с проектирования заново. Открой GitHub `TheGor-365/turbo_chat`, прочитай draft PR #8, сравни актуальный HEAD и CI, прочитай `docs/AI_MVP_LIVE_STATUS.md`, затем `docs/AI_MVP_IMPLEMENTATION_MASTER.md`, актуальные ADR и существующий код. Старый master — контракт, не свидетельство реализации. Если ID уже реализован, не дублируй: проверь доказательства и сдвинь статус. Если есть CI failure — сначала чини минимально на текущей ветке, не обходя тесты. Приоритет сейчас T1.3 owner QA/CI → T2 real Answer only after explicit cost+consent → T3 contextual Beautify → T4 settings/script → T5 contextual picker → T6 Finalizer. Не создавай новые хранители тех же prefs/goals/templates. Держи 4 mode в одном серверном контракте; default всей authorized истории означает eligible candidate pool, а не гарантированную пересылку текста. Не запускай API/деплой, не меняй main, не трогай локальный `db/schema.rb`. В конце каждого шага сохрани GitHub commit с ID (например `fix(T1.3/S2.5)`), проверь exact-SHA Actions и обнови LIVE_STATUS. Дай владельцу только 1–3 шага с ожидаемым состоянием, собери скриншот, отметь `ACCEPTED` лишь после подтверждения.


## 11. D3.1–D3.7 — консолидация UX настроек/действий (решение владельца 21.11.2026)

**Источник решения:** screenshots owner at 20:54–21:20 on /rooms/3; separate Context Studio now works and has two different effective selections, but legacy draft/room task sheets remain crowded and source review duplicates source selection. No proposed new backend store without audit.

### One-source-of-truth UI and scope
- **Exactly four primary composer entrypoints for now**: `Контекст AI`, `План AI` (read-only effective status), `Сообщение` (Beautify/draft; edits one unsent message), `Комната` (room policy, writing, instructions, consent, display). Icon, dimensions, stroke and hover/focus all Signal Deck. No second menu popover around these entrypoints; click outside a modal or Escape closes it without mutating draft/ACL.
- **Context Studio exclusively owns source selection**. No duplicate source list/selection, participant/date/keyword controls in draft editor, room settings, Plan, document editor or consent drawer. Legacy H3 source-review/coverage/evidence backend is NOT deleted until actual provider input of all modes compiles via the same validated selection contract. If old source UI is retired, its known integration tests are migrated or an explicit legacy-debug-only fallback is gated. No silent removal of developer evidence/fact-check tools.
- **Beautify = message editor**, not a separate fifth AI settings page. One working text, three fast style presets + compact expandable full preset list, inline status & one Apply-to-message action; no second configuration for context. Preview/Undo/unsent draft/attachment retention unchanged. A user is never asked to edit the same property twice in two panels. AI Answer remains explicit before real model billing.
- **Room**: canonical `AiRoomWritingPreference` (profile, style, language, tone; account fallback) + append-only `RoomAiInstructionRevision` and existing consent. Show current effective values only once. Compact icon profile presets, custom style picker and consent toggles with scope in UI, device/account/room basis, no ambiguous «saved» label. Named room-instruction templates remain browser-local until planned server sync; name editable *inline* from original current title and revision; rename does not create a message or another instruction revision.
- **Message**: compact quick presets in single selector (clarity, client reply, friendly, etc), optional custom text instruction bound to this draft only; no conflict with room policy or source context. Changes remain explicit: preview, apply, undo; never send on Apply.
- **Document/Finalizer**: compact category presets such as conversation summary (default), decisions, tasks/owners, brief, proposal, timeline, open questions, risks; type/format/length/language under one expandable drawer, with context always inherited from Context Studio and optional per-mode override there. Existing H4/H5 review/export != generation implementation, preserve user docs/review.
- **Three-state rule on every setting**: `inherited / own override / one-shot temporary`; show effective target and status `pending / saved local / saved server / effective applied`. No hidden state transfer and no auto-save to a paid runtime from localStorage.
- **One action owner per function**: source selection Studio, answer provider Orchestrator, message editor/draft code, canonical room preference updater, instruction revision owner, H4/H5 documents, guarded dialogue scheduler (later). Parallel UI controls can *link* to that owner only.

### D3 staged execution
| ID | Delivery | Gate |
|---|---|---|
| D3.1 | Composer four equal triggers; direct modal navigation, no nested inspector; UI-only hide duplicate source selection; inline instruction name; hide redundant snapshot and boilerplate; SCSS tokens | Exact-head CI and owner QA dark/light; old H3 coverage tests not allowed to silently regress |
| D3.2 | Slim Beautify/draft modal to actual edit/preview/apply, previous outputs/history preserved; progressively move previous contextual task/review into Finalizer/document navigation, never duplicate source selection | Visual QA + draft no-loss/attachment/Undo/regeneration tests |
| D3.3 | Room settings compact icon presets, 1 room preference editor, clear account inheritance and immediate state; intro/help condensed; consent remains managed only in canonical owner with ACL | Multiple-user consent/room preference persistence + settings fallback tests |
| D3.4 | Context Studio selection resolution shared across Answer, Beautify optional, Finalizer, Auto Reply gated; remove hidden H3 selection markup and obsolete JS only after all providers/modes migrated and tests updated | Server-backed sets after backup, provenance, ACL versioning and old-source regression |
| D3.5 | Single category/type picker with icon chips for message/room/summary-document defaults, common reusable scheme and per-tool one-shot override; no duplicate tables; custom SDSelect | RU/EN/ES/HY, 360px/mobile, 200% zoom |
| D3.6 | Move remaining room/message settings into compact **composer-attached** sheet, eventually reducing permanent toolbar to 3–4 low-noise icons. Plan remains read-only, and source config always Studio | Native keyboard/focus, close/outside/escape, zero accidental Send, no loss of draft |
| D3.7 | **AI Super Input** (LAST, not implemented now): existing left sparkles next to mode switch toggles composer between Human/AI. In AI mode stronger Signal Deck treatment with visible ARIA status, no unexpected Send or provider request; user states a free-form task or asks to navigate/find users/work with already authorized app capabilities. Tool registry explicit scope, least-privilege, permitted action schemas, audit, per-action preview, user confirmation for irreversible/public/paid actions, budgets and kill switch. Server dispatch rechecks membership/ACL/consent, CSRF and authorization; no arbitrary model-generated shell/SQL, no secrets, no hidden browsing, no automatic sends. | S3/S6/S7 + S9 quality/cost/security gates and owner opt-in |

### Invariants and proof
- Removing a *duplicate UI* is not deleting underlying evidence/review and does not justify incorrectly telling user a function is fully migrated. UI-only hidden legacy markup is temporary and must be tracked as debt. Any test that formerly used a removed popup must be updated to the single canonical entrypoint and still exercise its safety assertion.
- New CSS should be imported after existing Signal Deck layers, use existing tokens, and honor reduced-motion, small screens and light theme; no new large library.
- Model status labels must be concise; the detailed no-provider/no-spend statement can remain an accessible title or help disclosure, but it should not occupy the primary UI.
- `db/schema.rb` owner local is modified; **never** reset/stash or run migrations without exact safe diff and backup. No real paid model, Railway or main merge until authorization.


## 12. D3.1a–D3.3 — Live status, standalone room instructions and Plan-shaped workspaces (owner review 22.11.2026)

**Source:** owner screenshots of `/rooms/3` at 00:03 and 00:10 after successful local ff-only to `3c7e784`, Yarn Classic JS/CSS builds and Docker restart; user confirmed direct Plan→Context transition works. Owner finding: the new toolbar lost the existing on/off states, Room/Message still feel like oversized legacy dialogs, room instructions need a dedicated Plan-like entry, and meaningful synthetic dialogue is required to assess context selection, semantics, prompt compilation and server contracts.

### A. Explicit effective state taxonomy — never infer that “available” means “enabled”

| State at composer | Source of truth | UI semantics | Direct action |
|---|---|---|---|
| Spelling hints | existing `ai-draft` room/local preference and `spellToggle.aria-checked` | **green on / red off**, modifies browser spellcheck for current author, NOT AI correction | delegates one click to actual switch; no second storage |
| My AI-history grant | server-backed `AiRoomContextConsent` via `ai-draft` smartReplyToggle | green only means **my personal consent**, not consent of all participants or an active model | opens canonical Room consent section, **no stealth PATCH** |
| Room-history eligible | server consent readiness already exposed as `data-ai-room-context-ready` | green only if server said `ready && available`; still no AI generation capability guarantee | opens canonical Room consent section |
| Auto Reply | existing locked auto-reply control | red / **unavailable** (not just off); don't claim active scheduler | opens explanation; cannot enable |
| Incoming translation | `incoming-translation` browser preference checkbox | green means setting enabled; **not** proof of supported local language model/pair | delegates to canonical checkbox `change` handler |
| Detailed chat display | `simple-chat` checkbox and browser preference | green on / red off; rendering only, no message/ACL changes | delegates to canonical checkbox `change` handler |

These **six** are the first confirmed status chips (`composer-settings-hub`), with green check / red X / amber pending. A status strip is separated from primary workspace buttons with spacing and a divider. Status proxies **never** own their own persisted state. AI Answer *mode selection*, “manual Grok available”, Room instruction revision number, effective context set count, and paid-provider availability are **not binary active toggles**: display those later as distinct non-green capability/metadata badges after auditing each authoritative source; never fabricate a total product-wide count from a room-only audit.

### B. Navigation / layered workspaces

- Primary visible actions now provisionally **five**: Context Studio, Plan (read-only), **Instructions**, Message/Beautify, Room. The separate Instructions trigger filters **the same** server-backed `room-ai-instructions` editor/revisions and local title/template library through `data-view=instructions`, not a duplicate form or source of truth.
- Message and Room native dialog sheets are styled as compact bottom workspaces patterned after Plan (animation, spacing, responsive width), preserving existing Stimulus targets, form data and tests. Transition closes an open Plan; no location reload and no Send on opening settings. Dialog close restores focus to invoking control.
- Status controls for reversible local settings call the original switch through its DOM action. Consent remains a separate, explicit server-side authorization.
- **Incomplete transition:** the old nested Room↔Message topbar and advanced legacy H3 content **are not yet empty or removed**; removing their DOM/controls now would break H3 tests and source-review security. D3.2/D3.3 must migrate the remaining actions/tests to the new canonical access path first, then leave the legacy shell inert and remove/retire it in a verified follow-on commit. Never claim old panels already emptied. No new backend preference tables, no migration, no paid calls, no merge or deployment.
- Preserve four locale versions RU/EN/ES/HY and Chrome 360px, dark/light, reduced motion, outside click, Escape, native focus return.

### C. D3.1a gates, then D3.2/D3.3

1. **Current D3.1a code gate**: exact-HEAD Baseline Rails + focused Chrome + locale/security/Docker/image, manual QA of **six** live states, new Instructions isolated view and 3 room/dialog transitions without lost draft. One previous Baseline at `3c7e784` had **172 Chrome / 2582 assertions / 1 intermittent H3 failure**, `AiContextualReplySystemTest#test_structured_preview_is_inert...`: Generate with Grok button unexpectedly disabled. Investigate if repeated; do not suppress an actual source/consent regression.
2. **D3.2**, only after gate: slim Beautify to single working copy, compact style picker, explicit Preview/Apply/Undo, no duplicate context editor. Gradually move old H3 tasks/review to its canonical document/Finalizer route; keep all provider cost/consent/ACL tests. When migration is proven, old Message modal's redundant sub-navigation may be retired.
3. **D3.3**, then: Room quick presets, canonical author scope, consent state, live status and instructions; move old room controls from duplicate legacy layout only after tests and authorizations are preserved. Runtime enable vs availability never conflated.
4. **D3.4** remains server selection adapter and explicit future browser-independent saved set sync; **D3.7** is last AI Super Input, not currently implemented.

### D. Synthetic data and joint acceptance

See `docs/QA_SEMANTIC_DIALOGUE_AI_PIPELINE_2026-11-22.md`: 14 chronological fake Jack/Eric messages with Rails 8, PostgreSQL POST /orders 422, tentative budget/deadline, obsolete scope and untrusted injected instructions. Contains no paid API operation or automatic Send. Evaluate: limited context versus full eligible history, own grant versus room readiness, latest incoming/participant/keywords/manual selection, truthful factual synthesis, override inheritance, one-message Beautify and separate Send, safe prompt-injection handling, dark/light/mobile/a11y. Owner evidence determines PASS/FAIL/PARTIAL, code CI alone does not.

**Status at authoring**: D3.1 initial owner QA `PARTIAL` (four buttons and Plan→Context accepted by screenshot; indicators absent). D3.1a `CODE_IN_PROGRESS / CI_PENDING / OWNER_QA_PENDING`; D3.2/D3.3 still `NOT_ACCEPTED`. Preserve local ` M db/schema.rb`.


## 13. 2026-11-22 — исполнительный план от D3.1b до MVP R1 (актуализация существующих S/T/D, НЕ замена контракта)

**Source/evidence (22.11.2026):** owner safely fast-forwarded local `f8c8cf4 → b52e614` on `feat/ai-answer-readiness-master-2026-11-20`; JS/CSS built inside Docker; web restart completed; local ` M db/schema.rb` remains untouched. Four actual Chrome screenshots at `/rooms/3` confirm desktop open/collapsed **Status** and **AI Settings** headers, Russian localized AI Plan values (Дружелюбно / Русский / Деловой / Комната), and standalone **Инструкции AI** sheet showing current revision 3. Screenshots alone do NOT establish smooth motion, retained unsent draft across dialogs, keyboard/Escape, any 390px/light mode, or all four locales. Exactly six Actions on **code HEAD b52e614** SUCCESS: Baseline 44959604368 (Rails 664/10821; full Chrome 179/2669, 0 fail/errors); focused 44959604576 (58/876); locale, security, Docker and image build all SUCCESS. These results do not automatically transfer to future documentation commits.

**MVP/R1 boundary:** user can use one coherent, secure room-centric application with human-controlled editable **AI Beautify** (own draft), consent-scoped **AI Answer**, source-backed editable/exportable **AI Finalizer** with default *Резюме беседы*, and an **AI Dialogue** policy with safe OFF/SUGGEST/DRY-RUN functionality; production **automatic Send OFF** unless an independent S7 authorization, safety and owner-approval gate is explicitly passed. Production provider spend bounded and attributed to real Postgres ledger, one verified context contract with full *eligible candidate inventory* (NOT a promise to pass whole history), RU/EN/HY/ES UI, responsive and backup/restore. R0 isolated deploy is not R1 approved production. Full automation/AI Super Input and S10 monetization are separate post-MVP releases unless owner later explicitly changes the scope.

**Critical execution sequence (existing IDs preserved; each milestone requires exact HEAD CI + browser QA):**

| Gate | Existing IDs | Deliverable, actual closure criteria | Current proof / dependency |
|---|---|---|---|
| G0 current | D3.1/D3.1a/D3.1b, T1.3, S1.3, D7 | Finish owner B1–B4: six true states; two independently folded aligned bars; RU plan; *Instructions AI* same revision owner; no-draft-loss/Send; Plan→Message/Room/Instructions; Escape/outside/focus; light/dark, 390×844 and RU/EN/HY/ES; 200% zoom/reduced-motion | **CODE_CI_GREEN / OWNER_DESKTOP_QA_PARTIAL**, NOT ACCEPTED |
| G1 safety | S0.1–S0.4, M33/M34, D5 | Confirm Context Studio select→Apply→persist→reload→revoke→recheck; inspect owner `db/schema.rb` diff; local PG/media backup and **isolated restore** before any migrations/server-set tables; inventory actual code/test versions and preserve data | S0.2 **BLOCKED** until safe owner evidence; can run independent non-DB UI work meanwhile |
| G2 composer | D3.2, S1.1/S1.3, D3 | Slim Message/Beautify to **one working draft** and compact preset/style, manual preview→apply→undo; preserve original draft, attachments, generated candidate, separate Send; move older H3 draft/coverage/review routes to canonical owners *before* removing any legacy markup/tests | **NOT STARTED**; no duplicate source picker |
| G3 room settings | D3.3, S2.1/S2.2 | Compact Room/profile presets; explicit system→account→room inheritance, server sync, revisioned instructions + local template names; consent and personal grant state accurate, no automatic PATCH; delete duplicate visible controls only with test replacement | **NOT STARTED**; stay with existing `AiRoomWritingPreference` and revision service |
| G4 one effective plan | T1/T1.3/T4 prerequisite, S2.3–S2.5, S3.1 | Reconcile mode override versus common defaults, one-shot values, origin + diff, protected server policy, error/failure feedback. Audit existing Orchestrator/InputContract and related services, make a single deterministic compile contract; no second preference store | **PARTIAL**; do not introduce new schema without G1 |
| G5 production-cost safety, then first real Answer | S6.1–S6.5, T2, S3.2–S3.5 | Verify CURRENT provider model/price/privacy/retention; explicit per-request cost authorization, max reservation, atomic PG settlement/reconciliation, idempotency/timeout/rate+tenant caps/kill switch/log redaction; then **only with owner approval** 1 synthetic private-room Answer call, unanimous consent, actual ledger settlement and **no automatic Send**; verify factual boundaries | **BLOCKED** for live spend until consent/cost/provider review. Existing Answer path dev-gated/bounded and PG ledger partial |
| G6 contextual Beautify | T3, S3 | Migrate Beautify from separate LocalBudgetLedger into same validated engine/PG accounting; own-draft-only continues with no room-history grant; optional context only through approved Context Studio scope; editable candidate/undo; no invented facts and no Send | **NOT DONE**, model integration gated |
| G7 modifier/script | T4, S2.4, D3.5 | One catalog of tone/length/format/emoji/presets and versioned reusable scripts/templates with per-mode override and one-shot reset; proposal/preview/diff/undo; optional AI-assisted modification requires separate user approval + billing | **PARTIAL/SPEC**; reuse canonical templates/revisions |
| G8 server context | T5, D3.4, D5, S3.3/S3.4, S8.1/S8.5 | Browser-independent named saved context sets only after G1 backup/migration review; full paginated *eligible inventory*, text/author/date filters, manual selected ID+version/ACL/consent fingerprint, source-backed data contract, stale edit/delete/revoke handling, target auto replacement; Context Studio only picker for Answer, optional Beautify, Finalizer and gated Dialogue | **PARTIAL**: browser-local sets only; current Answer max 240 candidate / 9 excerpts / 2400 chars and not full history |
| G9 interface convergence | D3.5/D3.6, D4/D6/D7 | Single task-sheet settings vocabulary; remove obsolete H3 navigation only after transport and ACL tests migrated; exhaustive four-locale strings incl errors, display 320/360/390/430/600/768/1024/1440/1920 + 200% zoom, keyboard/screen reader/reduced-motion, dark/light/system, no losses | **PARTIAL**; cross-cutting in parallel with G4–G8 and must pass before R1 |
| G10 multilingual, knowledge and Finalizer | T6, S4/S5/S8 | Truthful browser translation + unsupported-pair fallback; network translation only per-user grant/cost. After storage audit, safe TXT/MD/CSV/PDF knowledge ingestion with ACL/chunks/citations, no prompt-as-authority. Real AI Finalizer: default **Резюме беседы** + decisions/tasks/questions/risks/brief; source-backed evidence, editable named versions, actual supported MD/TXT/PDF exports, explicit paid action, no auto-send | **PARTIAL/SPEC**; existing H4/H5 export/review does **not** count as Finalizer generation |
| G11 AI Dialogue safe lane | T7, S7 | OFF default, SUGGEST/DRY-RUN test, policy allowed topics/hours/cooldown/limits, worker/run journal/idempotency/kill switch, no bot loops; readiness is configuration completeness not truth; **AUTO Send requires additional independent owner consent/safety gate** and may remain OFF in R1 | **NOT ACCEPTED**, experimental S7 branch not production |
| G12 deploy and release | T8, S9, remaining S0, D7 | Isolated Railway R0 synthetic users PG+Redis+durable media HTTPS/WSS, verified backup/restore, CSP/ACL/security/observability, bounded spend and rollback; failure matrix revoked grant/stale version/outage/concurrency/unsupported language. R1 production-approved exact SHA, real user E2E and owner sign-off | **NOT DEPLOYED / RELEASE BLOCKED** |

**Post-R1 (not falsely included in core MVP):** `D3.7` AI Super Input with scoped tools, preview and confirmations only **LAST** after S3/S6/S7/S9 gates; `S10` integrations, tenant API/widget and paid commercial pilot/revenue validation after R1, with separate KYC/legal/usable-funds validation. Do not auto-merge or auto-deploy.

**Safety and proof required for every G gate:** exact current SHA GitHub 6 checks (Rails, complete two-browser Chrome, focused Chrome, YAML integrity, Security, Docker/image), manual owner screenshot and action checklist `PASS/PARTIAL/FAIL/NOT_TESTED + P0/P1/P2`, two-user ACL + explicit consent/revoke + stale revision, original draft/attachments preserved and separate Send, no paid API or message unless owner authorizes. Existing QA dataset `docs/QA_SEMANTIC_DIALOGUE_AI_PIPELINE_2026-11-22.md` (14 fake Jack/Eric messages, separate local room, unapproved $1,200/Friday and HTTP 422, injection) is a manual input specification, not yet seeded or AI-tested. No time estimates or progress percentages inferred from completed code check counts.

**Immediate actions (1–3 only):** (1) record G0 desktop evidence and inspect 390px/light + closing/reopening **without Send**; (2) confirm instructions/Plan→Message/Room retains a temporary unsent draft; (3) when G0 closes, implement G2 D3.2 in a minimal feature commit and rerun exact-head CI. Keep ` M db/schema.rb` untouched until G1.

## 14. 2026-11-24 — решение владельца: независимый персональный AI, общие room defaults без голосования

**Нормативное дополнение к §§2,3,11–13 и roadmap issue #15; прежние утверждения про обязательное единогласное включение AI на уровне комнаты заменены этим контрактом.** Полный ADR: [ADR_PERSONAL_AI_ROOM_DEFAULTS_AND_MESSAGE_ORIGIN_2026-11-24.md](ADR_PERSONAL_AI_ROOM_DEFAULTS_AND_MESSAGE_ORIGIN_2026-11-24.md).

- Каждый участник, включая создателя, имеет свой независимый набор настроек и одинаковые AI-инструменты. Управление участниками и общими defaults принадлежит создателю комнаты; персональные установки не дают прав менять чужие данные и наоборот.
- Default комнаты, явно заданный создателем, наследуется каждым без отдельного копирования; личный override имеет приоритет и сохраняется при изменении default. Изменения автора «для себя» не меняют общий default.
- Убрать модалки коллективного согласования. **Не** путать их удаление с автоматическим разрешением отправлять историю других авторов модели. Отдельные revocable author grants, ACL, источник, fingerprint, бюджет, отправка и runtime gate остаются обязательными.
- В AI Answer/Finalizer внешнему провайдеру допустимы только сообщения авторов с актуальным индивидуальным разрешением; без пригодного incoming контекста показывать честный blocker, не выключать персональный Beautify.
- Каждое сообщение должно иметь честный persisted origin: ручное / улучшенное AI / сгенерированное AI; прежний boolean `ai_assisted` не позволяет отличить последние два случая для исторических сообщений, поэтому их подтип не придумывать.
- **Реализация на дату решения не закончена**: текущий `RoomContextAccess` ещё требует unanimity; `ContextAuthorPolicy` — только read-only foundation и не используется провайдером. Не объявлять новую модель активной до полной source-permission migration и нового test matrix.
- G1 backup/restore до миграций. PR #18 source reauthorization, PR #19 UI, PR #20 membership refresh остаются отдельными Draft; локальный `db/schema.rb` владельца не переписывать, Railway/production не трогать без согласованного gate.

**Новый порядок:** PR #20 owner QA → независимый author-grant foundation + tests → реальный source filtering со сквозным reauthorization → persisted owner-shared defaults + personal overrides → message origin verification → retire voting modal → двухбраузерная acceptance и отдельный релиз. Доказательства/ссылки — в LIVE_STATUS.


## 15. 2026-11-29 — live semantic development handoff
Latest operational continuation: [AI_MVP_CONTINUATION_MASTER_2026-11-29.md](AI_MVP_CONTINUATION_MASTER_2026-11-29.md). Supersedes the old immediate start instructions, not normative ADR or remaining G gates. Code SHA 77afdc837bd588c4ebc9317fae63a25d1932dc61 5/5 CI PASS; local clone and owner login/history/manual Origin verified; QA live flags and TLS ready, both HTTP 200, 2 users/51 messages. Actual new QA inference not yet tested. Owner requests real semantic development with parallel UI/UX and business logic; existing bounded dev calls permitted by explicit owner UI action, no unlimited spend, no ACL/author grant bypass, no production change. Next real Beautify, then Answer with approved context, UX OFF guidance, P3/P2 closure, P5/P6 and remaining G gates. Production release not approved.


## 16. 2026-11-29 — latest owner decision: local live semantic QA before deployment
Authoritative operational handoff: [AI_MVP_CONTINUATION_MASTER_2026-11-29.md](AI_MVP_CONTINUATION_MASTER_2026-11-29.md), updated ea5d703e. Supersedes all earlier production-first / immediate-start sequences, preserves normative ADR and G gates. Existing QA room, controlled real xAI browser requests only by owner, semantic source-aware evaluation, fix/test/commit/retest per case. No deployment or production DB changes before local acceptance. Production backups absent per owner; owner elects not to create them now, residual irreversible data risk requires explicit release decision. Last verified green 04b61167; candidate b0262acf 4 PASS/baseline pending at inspection. Do not claim local QA synced or accepted. Remaining scope and known code issues recorded in continuation master. Production current 577a919a, not the feature branch. Next: isolated QA safe sync/preflight then B01.
