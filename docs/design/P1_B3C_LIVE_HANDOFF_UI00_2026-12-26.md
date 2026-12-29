# P1-B3c — Live operator handoff UI00 (pre-code design record)

Date: 2026-12-26  
Repository: TheGor-365/turbo_chat  
Design baseline: TURBO_CHAT_SIGNAL_DECK_DESIGN_SYSTEM_V2_2026-11-17.md and docs/design/references/v2.2/README.md  
Status: **PRE-CODE REVIEW COMPLETE; backend CI verified; UI implementation pending exact CI and visual acceptance**

## 1. Product outcome

Expose a small, owner-only queue of real live operator handoffs in the existing Room Settings disclosure. It lets the configured pilot owner see that a live request needs human attention and explicitly acknowledge that they have seen it.

This is not a customer-facing message, notification, support ticket system, delivery action, approval to reply, or Send capability.

## 2. Exact authorization boundary

Mount the component only when all conditions hold:

- Rails.env.production?
- AiWorkspace::DialoguePilotScope.current exists
- the scope room ID equals the current direct-message room ID
- the scope owner ID equals current_user.id

The endpoint independently rechecks DialoguePilotScope.authorize!(role: :owner) under the canonical room lock. Hiding the component is not an authorization control.

The component calls only:
- GET room_ai_live_operator_handoffs_path(room) when the Room Settings disclosure is open and visible.
- PATCH acknowledge_room_ai_live_operator_handoff_path(room, id) only after an explicit owner click.

No polling, background refresh, provider call, message creation, notification creation, paid request, automatic acknowledgement, or Send.

## 3. Information disclosure

Allowed UI fields:
- bounded handoff reason from the server allowlist
- created timestamp
- state: pending, acknowledged, or stale

Never render or store in DOM:
- customer message text or provider response text
- candidate FAQ text
- source message ID
- simulation/reservation IDs
- request/response HMACs
- internal policy revision or grant identity
- billing/provider details

The endpoint currently returns internal evidence IDs for integrity/debugging. The browser renderer must ignore them and validate only the exact expected response shape. Do not add them to labels, data-* attributes, links, or analytics.

## 4. Visual structure

Reuse the existing Room Settings automation disclosure and Signal Deck tokens; do not create a second navigation system or a new full-page route.

Compact section:
1. heading with existing sd_icon("inbox") and localized title
2. one live status line (role=status, aria-live=polite)
3. one vertical list of pending/stale handoff rows
4. each row: localized reason + localized timestamp + one 44px “Mark as seen” action for pending only
5. acknowledged rows may be omitted from the default view; empty state is one short line
6. one “Check again” action only after a read/transport error; never replay an uncertain PATCH

No candidate message preview, no avatar replacement, no colored status badges, no large disabled cards, no additional accordion.

Use existing --sd-surface-*, --sd-text, --sd-muted, --sd-accent, --sd-control-boundary, --sd-focus, and existing radius/spacing tokens. Scope CSS under .sd-app #ai-room-settings .sd-dialogue-live-handoffs. Keep 44px touch targets, visible keyboard focus, 320px no-overflow, reduced-motion behavior. No literal color values.

## 5. Interaction and race handling

- Lazy-load on disclosure open; no GET while closed/hidden.
- A single in-flight operation per controller instance.
- credentials: same-origin, cache: no-store, redirect: error, CSRF on PATCH.
- Abort read on close, Turbo cache, disconnect or room context replacement.
- Validate exact response keys and bounded enumerations before rendering.
- Render untrusted values only through textContent; no innerHTML.
- PATCH requires exact {handoff: {confirmed: true, expected_status: "pending"}}.
- A successful acknowledgement removes the pending action and reports “Seen”.
- A 409 means the evidence changed or the handoff was already acknowledged: perform one safe GET refresh, never retry the PATCH.
- A transport error after PATCH is ambiguous. Show “Could not confirm status; check again”; the next action is a GET only.
- If the owner scope, room membership, grant, activation, source version, reservation settlement or response integrity changes, the server returns forbidden/unavailable or marks the row stale. The client must not override that state.

## 6. Reuse inventory

Existing code to preserve:
- app/services/ai_workspace/dialogue_live_operator_handoff_inbox.rb — authoritative read/ack state machine.
- app/controllers/room_ai_live_operator_handoffs_controller.rb — no-store, strict JSON, rate limits and owner ACL.
- app/services/ai_workspace/dialogue_pilot_scope.rb — exact pilot room/owner/customer identity.
- app/views/rooms/_dialogue_automation_summary.html.erb — existing Room Settings disclosure.
- app/assets/stylesheets/chat_room_settings_intuitive.scss — existing disclosure and peer-review primitives.
- app/helpers/signal_deck_helper.rb — allowlisted icons.
- config/locales/dialogue_automation.{en,ru,hy,es}.yml — existing four-locale namespace.

Keep the production live handoff component separate from DialogueProductStatusController: that controller is intentionally a test/development-only product setup preview, not production live execution UI.

## 7. Reference images reviewed

All six source images in docs/design/references/v2.2/ were opened and reviewed:
- 01-context-scope.png — hierarchy and screen context.
- 02-plan-cards.png — compact content cards and primary action.
- 03-instruction-editor.png — field labels, density and action rail.
- 04-message-settings.png — message/settings separation.
- 05-room-settings.png — existing settings disclosure placement.
- 06-plan-safety.png — restrained risk/safety explanation.

These are visual references, not permission to copy unrelated components. The handoff section should be materially smaller than the setup editor shown in references.

## 8. Planned implementation files

New:
- app/views/rooms/_dialogue_live_operator_handoffs.html.erb
- app/javascript/controllers/dialogue_live_handoffs_controller.js
- test/system/dialogue_live_handoffs_system_test.rb or the closest existing browser acceptance location, if the production-only scope can be tested without weakening production gates.

Modify:
- app/views/rooms/_dialogue_automation_summary.html.erb
- app/javascript/controllers/index.js
- app/assets/stylesheets/chat_room_settings_intuitive.scss
- config/locales/dialogue_automation.{en,ru,hy,es}.yml
- test/controllers/room_ai_live_operator_handoffs_controller_test.rb

## 9. Acceptance gates

Backend CI must first pass at exact SHA:
- Baseline Rails tests and all migration drills, including independent handoff/proposal migration rollback.
- PostgreSQL 18 P1 live response process drill with durable handoff, explicit acknowledgement, replay conflict and unchanged message/notification/reservation/receipt/transport counts.
- Security audit and production image build (no deploy).

UI slice then requires:
- owner sees only the exact configured pilot room queue
- peer and unrelated room/owner see no handoff data
- no content, source IDs or HMACs in HTML/DOM
- no PATCH on connect/open/focus/hover; PATCH only on explicit click
- acknowledged and stale states render correctly; ambiguous PATCH is resolved by GET only
- RU/EN/HY/ES; dark/light; keyboard-only; reduced motion
- 320/360/390/430/600/768/1024/1440 widths with no overflow and 44px targets
- composer draft and scroll position remain unchanged
- no real provider request, paid request, message, notification or Send

## 10. Explicitly out of scope

- Live automation setup or activation UI.
- Auto Reply / automatic sending.
- Customer-facing handoff or notification delivery.
- Editing FAQ candidates or approving them.
- Displaying the underlying message or response.
- Enabling production paid AI, changing Railway variables, or deploying.

## 11. Implementation delta — 27.12.2026

Backend exact 83337837 CI all applicable workflows SUCCESS. Reopened relevant PNGs R02/R05/R06, read the entire Signal Deck standard and inspected the actual summary, peer-review/product-status controllers, icon helper, token/import order, server inbox snapshot, routes and tests. Existing `sd-room-ai-instructions__history-button` and disclosure styles retained; one compact icon-first row action; no new page, popup, token or framework. The browser uses a strict projection that drops source ID and policy revision before rendering, retains handoff ID only in controller memory, validates false paid/send authority, and displays a locale-formatted timestamp. Each pending row has one explicit action; stale/acknowledged rows have none. Immediate security clearing on sheet close/cache/context change; current list entrance uses accepted motion and reduced-motion override; no animation can trigger a write. No-JS has no actions (JSON-only owner API, no new navigational route).

| Gate | Status / evidence |
|---|---|
| UI00 | PASS: current standard, R02/R05/R06 opened, reuse and scope above; earlier six PNGs in pre-code record. |
| UI01 | IMPLEMENTED; inspected scoped partial, controller index, peer actions, theme tokens and cascade. |
| UI02/UI03/UI04 | IMPLEMENTED, visual/actual computed theme, animation, contrast, keyboard evidence NOT_RUN. Semantic tokens, registered inbox/check/refresh-cw; exit on revoked context immediate; no raw colors. |
| UI05/UI06 | IMPLEMENTED room-first inside existing disclosure; browser draft/close regression queued. Scoped dense rows and 44px targets; full viewport/zoom matrix NOT_RUN. |
| UI07 | Four locale YAML files parsed locally; server exact reason/state locale key test queued. Rendered language and long-label visual matrix NOT_RUN. |
| UI08 | Explicit button aria labels, native buttons, live status, visible focus, 44px targets, reduced motion; actual screen-reader/touch/focus matrix NOT_RUN. |
| UI09/UI10 | Node validation 3/3 PASS. Fixture browser exact PATCH/409 GET/ambiguous GET-only retry and no-side-effects assertions queued; real provider/Send intentionally OFF. |
| UI11 | Exact implementation CI and local/deployed browser evidence pending. No visual acceptance claimed. |

The execution environment has Node but no Ruby; Ruby/Rails and full Chrome checked via repository CI, not claimed as local execution. No production variable or deployment action.

### Follow-up checks — 27.12.2026
Initial UI exact 1ec8024b locale/security/image/focused Chrome SUCCESS, Baseline full browser/R1 pending. The follow-up existing fixture test measures actual computed row containment, no document overflow, icon-first 44px action geometry at 320/360/390/400/430/600/768/1024/1440/1920, dark/light/system at 390, reduced motion and keyboard acknowledgement/focus. It also checks focus on the section heading after an explicit GET-only retry when no pending item remains. Copy is action-oriented (Mark seen), with separate truthful state. These are planned automated browser assertions, not visual screenshot acceptance; exact new CI is pending. No new route, approval or Send. UI06/UI08/UI11 remain unaccepted until results are observed.


### B5c Close — UI00 pre-code extension (29.12.2026)

- Existing exact backend b0cacb4d passed all four push workflows; no production deployment or flag change. Reviewed current Signal Deck V2.2/0A sections 0–16 and actual R03/R05/R06 reference PNGs; current handoff UI00 record, room summary, owner control/product status confirmation call sites, shared confirmation_dialog.js and layouts/_confirmation_dialog.html.erb, signal_deck_error_states.scss, tokens + actual import cascade, handoff controller/contract/partial/CSS/locale/test. Do not redesign any accepted surface.
- Main action is explicit human Close of one pending/seen handoff, separate from Mark seen. Retain reason + created time; closed status and closure timestamp only for closed projection, preserve original awareness (including absent acknowledgement); never put internal IDs, HMAC, source or policy in DOM. Existing inbox endpoint and exact owner scope remain authoritative; no independent state/store, provider, spend, message, retry, Send or automatic action.
- Reuse existing row/heading/status/tonal action rail and shared styled native HTML dialog (requestConfirmation), registered check/x glyphs, scoped tokens (44px hit, 22px icons, 12px captions, danger/quiet roles); confirmation identifies reason/time, explains closure does not send; cancel/Escape/context hide abort, no write. Narrow row details can wrap above one horizontal non-wrapping rail with local scroll; no extra page/modal implementation. Existing confirmation top-layer, focus restore and reduced-motion behavior preserved.
- One active confirmation or fetch; validate exact action/status and response keys; closed_at only for closed status, monotonic creation/ack/closure, exact closed response identity + original awareness. No optimistic close. Conflict GET reconciliation; uncertain response hides stale controls and explicit Check again GET only. Close/room switch/cache/visibility abort both confirmation and fetch; no stale callbacks or draft mutation.
- UI01 reuse review; UI02 theme/geometry actual Chrome; UI03 existing helper and localized full accessible names; UI04 existing row/dialog motions + reduced motion, immediate security clear; UI05 room-first, focus return and unchanged draft; UI06 existing 320–1920 matrix, 44px one-rail check; UI07 all four locale state/action/copy tests; UI08 cancellation/Escape and focus; UI09 exact HTTP request sequence, closed/ack/stale and ambiguous status; UI10 backend PostgreSQL drill evidence, no Send/spend, UI fixture alone is not production evidence; UI11 exact CI and remaining local/deployed/owner visual evidence tracked, not claimed.


### B5c Close UI — implementation/evidence checkpoint (29.12.2026)
- Runtime [c2950572](https://github.com/TheGor-365/turbo_chat/commit/c2950572935f387fc30c30dbecb297d064295a41); UI00 design reviewed before changes; UI01 reuse implemented; UI07 local all four locale YAML parse PASS; UI09 local JS syntax + 5/5 contract PASS. UI02–06/UI08 actual Chrome/visual/focus/geometry proof pending exact CI and owner acceptance. UI10 exact earlier backend 4/4 SUCCESS including disposable PG18 proof; no production provider/send/spend evidence. UI11 exact UI results as observed:
- [AI Answer / Quiet Depth focused Chrome CI 52489672497](https://github.com/TheGor-365/turbo_chat/actions/runs/52489672497): IN_PROGRESS
- [Baseline Rails CI 52489672361](https://github.com/TheGor-365/turbo_chat/actions/runs/52489672361): IN_PROGRESS
- [Production image build (no deploy) 52489672532](https://github.com/TheGor-365/turbo_chat/actions/runs/52489672532): IN_PROGRESS
- [Security audit 52489672364](https://github.com/TheGor-365/turbo_chat/actions/runs/52489672364): SUCCESS
- [Locale YAML integrity 52489672487](https://github.com/TheGor-365/turbo_chat/actions/runs/52489672487): SUCCESS
- Rails/Chrome not run locally; CI fixture is not production authentication or signed journal acceptance. No production deployment or switch changes. See CURRENT for next gate.


### Exact Close UI CI final (29.12.2026)
- [c2950572](https://github.com/TheGor-365/turbo_chat/commit/c2950572935f387fc30c30dbecb297d064295a41) 5/5 applicable CI SUCCESS: Baseline 52489672361 (all 7 jobs), focused Chrome 52489672497, security 52489672364, locale 52489672487, production image 52489672532. Automated system suite green; not a claim of owner visual acceptance, real production browser or actual provider. Proceed to scoped signed receipt authenticated HTTP verification and P1-C. No repeat closed CI without a relevant change/regression.
