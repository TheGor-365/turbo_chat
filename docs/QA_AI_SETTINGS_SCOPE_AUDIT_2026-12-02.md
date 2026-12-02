# AI settings scope audit and cleanup — 2026-12-02

Owner screenshots during B03 preparation prompted this priority change. B03 is paused.
Runtime QA remains 58897126; no new inference.

| Control | Actual owner | Persistence / effect | Decision |
|---|---|---|---|
| Message Writing style | ai-draft#choosePreset | personal full room snapshot, localStorage + PATCH | canonical visible editor, no three-card shortcuts or style accordion |
| Room Writing style | same handler and state | identical to above | remove duplicate in next slice |
| Quick room configuration | chooseExperienceProfile + language/tone handlers | same personal snapshot; profile maps style/tone | move into canonical editor; reduce profile shortcut clutter |
| Room defaults | shared-writing-defaults controller | owner-controlled shared snapshot with expected_revision | retain distinct scope, explain inheritance |
| Account defaults | account preference controller | personal account fallback | retain outside room |
| Incoming translation | incoming-translation controller | per-user browser-local preference, translates incoming readable DOM, retains original | retain one toggle and target language; no provider |
| Translate Preserving Tone | draft translation operation | paid own-draft AI, explicit target_locale | separate from visual style grid; legacy persisted ID retained until one-shot compatibility work |
| Writing language | ai-draft personal snapshot | desired AI output language | label explicitly, no automatic translation/spend |
| Chat display | simple-chat controller | localStorage relay.chat.display.v1; old status strip visibility | audit remaining CSS/Undo, then remove obsolete switch if safe |

Actual precedence: personal room snapshot > shared room snapshot (private group only) > account > system. A personal snapshot overrides all fields; reset restores actual inherited snapshot, not necessarily account. Message selection currently persists; it is NOT a genuine one-shot option. U3 requires explicit separate one-shot settings and scoped persistence, not just new labels.

UX1 implements the flat five-style Message grid, separate outgoing translation control, green active state with check and accessible aria-pressed, shared/personal scope notes and visible origin/sync. Existing room style chooser still exists; do not call this complete consolidation. Preserve user choices/legacy IDs, authorization, Send/Undo, translation and account/shared revision semantics. Next: move personal controls to one location, remove duplicate Room style and redundant profile entrypoints; audit actual translation dispatch and legacy display dependencies; add regression coverage for persistence, no implicit writes and 320px layout. No paid QA until coherent free plan and budget checks. No production merge/deploy.

## UX2 implementation checkpoint

The duplicate Room style card grid is removed, not hidden. Personal language, tone, inherited reset, source/sync and profile controls moved into the same Message settings section; reusable profile choices are optional disclosure. The two Plan surfaces now link to that canonical personal editor. Room settings retain shared defaults (owner authority), writing assistance/consent, incoming translation and legacy display. Existing personal persistence is still full-snapshot and immediate on explicit selection; a genuine per-request override is not implemented in this patch. Outgoing translation remains a separate visual operation using legacy preset ID until one-shot compatibility is resolved. No DB migration or deletion of preferences. Updated browser regressions, CI and 320px/desktop visual owner acceptance pending. No new paid requests. B03 remains paused.

## UX3 implementation checkpoint

`composer_settings_hub_controller.js` mapped Status Translation and composer indicator to exactly `[data-incoming-translation-target=\'toggle\']`. Both were duplicate entrypoints, not separate translation settings. Removed those two proxies and their binding. Incoming translation now has one editable switch in Room settings. Its selected language is for reading incoming messages, not the AI output language. The outgoing AI operation remains separate; its legacy stored ID remains compatible until scope refactor. Four status pills remain; tests assert the sole incoming switch. Chat display remains a legacy UI preference pending dependency and Undo validation. No paid generation; CI/browser QA pending.

## CI regression checkpoint

The first restored PR CI at ff09a18c exposed three legacy structure assertions (12 buttons, five status pills, quick-three/accordion). Security, locale, compose and image build passed; baseline and focused Chrome failed. Replaced outdated assertions with explicit new structure and one-selection/no-Send/no-reservation contracts, preserving remaining browser geometry and Undo checks. New CI and owner visual acceptance pending.

## Full-system CI follow-up

On b97f8d6d both 784-test Rails suites passed; full 214-test system suite exposed three remaining pre-UX selectors (QuietDepthMessageSettings, QuietDepthRoomGeometry, AiCoveragePreview). Focused push passed; focused PR failed only on a 0.000015px measurement difference. Updated tests to check the five-card grid, absence of room duplicates, actual room-zone alignment, contained card geometry, unsent draft and reservation count. Editor height tolerance limited to 0.01 CSS px. No app changes; acceptance remains pending exact CI and owner visual review.

## Owner desktop review — 2026-12-03
Exact QA 2772cb45: owner screenshots confirm five visible cards and green Friendly, single personal editor, shared defaults and one incoming translation switch. Owner rejects redundant scope prose/current-style chevron/status labels/separators, invisible current profile, inert composer pencil, context board column drift and translation spread across several controls. Mobile owner acceptance and explicit Status screenshot remain pending. Audit: old Translate Preserving Tone called choosePreset and saved the translation ID, causing no style selected and repeated click not cancelling; Translate to and Translate with AI were parameters/dispatch of that same paid operation, not separate translators. Writing language is an AI output preference, incoming translation local browser. New candidate removes duplicate visible text/current row, retains sync/origin accessibility and visible error feedback, displays current profile in rounded disclosure, removes decorative pencil, aligns board columns independently of status text. One draft translation group (target language + explicit action) in Working copy; no saved style or toggle, target cleared after successful result/close/Send, normal generation and quick Beautify retain their writing style. Legacy stored translation IDs normalize on read to Polish/Clarity with existing language/tone/scope preserved; no mass migration, no inferred previous style; new room/account/shared preference writes reject translation and selectors exclude it. Explicit request preset and target_locale retained, existing own-draft checks and Apply/Undo preserved. New test contracts for no duplicate, no preference mutation on translation, legacy compatibility, rejection of new translation defaults and prior geometry. CI/visual verification pending. AI Answer direct candidate translation is not yet integrated; apply candidate to own working draft first if applicable, no automatic provider request. UX4 Chat display and general per-message vs persisted settings UX5 pending. B03 remains paused; no live inference, merge, deploy or QA DB changes.
