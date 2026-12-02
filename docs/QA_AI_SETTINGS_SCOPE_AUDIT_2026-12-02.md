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
