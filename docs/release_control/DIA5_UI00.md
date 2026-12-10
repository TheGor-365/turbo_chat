# DIA5 UI00 — room automation control pre-code record

2026-12-10 | Source HEAD 550542b9ce3f5b55b00953defcb5fc19ef3703d8 | PR #22, same integration branch.
Status: UI00 source/reference review complete, first frontend slice NOT_STARTED. No runtime visual acceptance.

## Evidence opened, not generated
Read full Signal Deck V2.2 including 0A A0–G, F1/F2 and historical §§0–16; CURRENT, AGENTS, EXECUTION, COMMERCIAL_MVP DIA4–DIA6 and recent LIVE_STATUS. Opened all six actual PNG blobs using base64 image rendering, not just README:
- R01 01-context-scope.png 2327c931 — muted effective-context rows, scope icon+title+meta, explicit disabled Auto Reply; no new scope registry.
- R02 02-plan-cards.png 1df7cf7e — compact factual label/value and icon tiles, purple/blue semantic emphasis.
- R03 03-instruction-editor.png eeb0dd83 — native disclosure, version label, separate icon-led action footer.
- R04 04-message-settings.png 8ad2e953 — native-backed select, quiet chosen surface; do not copy desktop choice grid onto narrow action rails.
- R05 05-room-settings.png a4ef7dce — existing room settings section, ON/OFF, compact disclosure and popover.
- R06 06-plan-safety.png 79c84618 — safety/cost rows and actual no-model/no-send labels; reservation is not charge.

All are desktop EN dark references; not proof of new light/mobile behavior. Later F2 rules take priority. No actual browser session/compiled computed-style measurements for new component in this review; measure in DIA5a browser test before acceptance. Historical F2 room-instruction geometry and Escape cancellation passed at 1a930454; do not re-open accepted layouts unless affected regression.

## Existing implementation / reuse map
- `app/views/layouts/_new_message_form.html.erb`: existing `#ai-room-settings.sd-unified-sheet`, `.sd-ai-workspace-topbar`, `.sd-ai-mode-nav`, `.sd-room-settings-content`, `.sd-room-settings-more` and `.sd-room-settings-fold__summary/__icon/__copy/__state` translation analogue. Existing `.sd-ai-room-option--auto` is the locked writing-assistance auto-correction control, NOT unattended dialogue mode. Preserve it. Context Studio `data-scope="auto_reply"` already exists and remains disabled; do not repurpose its selection or create second registry.
- `app/javascript/controllers/ai_draft_controller.js`: showSettings/closeSettings/showEditor/syncSheet, existing draft retention, focus, backdrop/Escape and consent-status refresh. No extra sheet or entrypoint, no new poll on connect.
- `app/javascript/controllers/ai_answer_entry_controller.js` renderPlanCards/planPair: factual readiness rows; reuse visual pattern, not call paid Plan from automation view.
- `app/javascript/controllers/ui_select_controller.js`, `app/views/shared/_signal_picker.html.erb`, `chat_signal_select.scss`: existing native-backed custom selects. No new picker.
- `app/views/layouts/_confirmation_dialog.html.erb` and `app/javascript/lib/confirmation_dialog.js` requestConfirmation: reuse for future critical mode publish/stop/resume/ack; actual accept only, abort/stale/close/Escape fail closed. Existing shared confirmation action markup requires separate icon/44px verification when used; no native browser popup.
- `app/helpers/signal_deck_helper.rb`: existing registered zap (automation), shield-check (safety), lock (blocked), bell (owner event), clock (history), file-text (script/details), check (confirm), chevron-down (disclosure), x (close), slash (stop where suitable); no new pack or unregistered gauge.
- CSS import order inspected `application.bootstrap.scss`: tokens → base/refinement/workspace/accessibility → chat_room_settings_intuitive → chat_signal_select → context/answer → chat_compact_settings_d3 → owner polish. Reuse actual current fold native details animation/reduced motion in `chat_room_settings_intuitive.scss`, tokenized surfaces; check later overrides `chat_compact_settings_d3.scss`, `chat_g2_d32_owner_polish.scss`. No theme/global cascade rewrite, no new literals or arbitrary shadows. Existing fold typography may be too small on narrow panels: use existing semantic body/meta sizes where needed, do not copy 9px status.
- I18n: `config/locales/chat_compose.{en,ru,hy,es}.yml`, `ai_context_studio.*`, `ai_generation_preview.*`, `ui_confirmation.yml`. New automation copy in one dedicated namespace `ui.dialogue_automation` in four matching locale files. Keep full accessible names and actual status. Locale integrity workflow and `test/integration/localized_room_settings_secondary_test.rb`.
- Existing tests inspected: `test/system/quiet_depth_room_geometry_system_test.rb` (actual computed dark/light, draft/scroll), `test/integration/localized_room_settings_secondary_test.rb` (four locales), existing `test/system/ai_answer_entry_quiet_depth_system_test.rb` F2 room instructions. Extend focused/browser tests, no historical UI rewrite.
- Server boundaries: DialoguePolicyStore#read owner/DM ACL; DialogueOwnerNotificationInbox / receipt / transport journal are test-only and cannot be ungated to make a screen work; DialogueOfflineScope test/dev exact deployment-side scope never authorizes spend/Send. Actual committed output attribution absent.

## Ordered implementation
DIA5a (first bounded slice): one room-first automation disclosure in existing settings more section, direct DM only with current membership. Read-only truthful summary: configured mode distinct from runtime status; always no live execution/automatic Send while release gate closed. In normal production/dark deployment expose only unavailable state if exposed at all; no policy history or configuration actions unless separately approved environment/scope. Test-only data may be shown only through canonical ACL-scoped read and never as actual delivery. No new route for static first slice; no request on open/connect. Do not duplicate locked auto correction or Context Studio scope. Readiness must use factual canonical conditions or explicit unknown/unavailable, not fabricated green percent. Primary interaction is disclosure/readiness inspection; no Save/Run CTA until genuine guarded endpoint. Add a scoped read-only service if required, safe defaults and fail-closed authorization. Do not expose script contents or peer IDs. Tests direct owner vs peer own state, public/group exclusion, no writes/paid calls, disabled reasons four locales; actual browser open, keyboard, close, no draft loss.
DIA5b: mode setup/edit using canonical policy validation + explicit confirmed CAS; test-only boundary first, separate peer automation consent, not shared context permission; reuse goal/instructions/context UI, no second editor. Fields for real limits/schedule/script only when service contract valid. No live enablement.
DIA5c: owner-only offline history/test replay, receipts/transport trace with honest simulated/not attempted status, bounded independent cursors; no real dispatch. Reuse existing notification/history patterns not ordinary message unread feed.
DIA5d: stop/takeover/resume and compact real readiness summary; confirm using shared dialog and revalidate server, immediate OFF state; new revision needs new consent. Only authorized synthetic actions, no real provider/Send. Do not mark release gate complete.
DIA6: independent process/recovery and browser owner acceptance, actual committed output identity + delivery contract, semantic verifier, separate real release authorization; historical A4 blocker.

## First-slice geometry and behavior
R05 fold with zap icon, concise 15px title, 12–13px secondary text, compact textual status and chevron, native disclosure. Body uses existing tonal surface, 12–16px gap, compact factual label/value rows R02/R06; no empty tiles/decorative dividers. No new toolbar, single vertical scroll. Long RU/HY/ES text wraps rather than clips. No grouped action rail in first read-only slice; future mode/history/stop controls use single nowrap local scroll rail at 320–600 and narrow panels, 20–24px registered glyphs >10–12px short captions, >=44px targets, full localized names. Do not compress meaningful warnings. Theme dark/light/system existing tokens only; no changes to canvas. Use native disclosure animation enter/exit + reduced motion; no fake progress or external request. Closed, expanded, unavailable, empty/configured, permission denied and stale states honest. No interactive hidden children. Keyboard Enter/Space, visible focus, Escape closes existing sheet and restores draft/attachments/focus. No new AJAX loading/retry state for static read-only slice; later real network actions require all states and abort/version protection. Security-critical denial/stop immediate, not delayed by animation.

## UI gate matrix (pre-code; no runtime claims)
| Gate | Planned evidence / present status |
|---|---|
| UI00 | PASS source/reference review: exact source HEAD, R01–R06 opened, reuse and layout plan recorded here. Runtime visual acceptance not claimed. |
| UI01 | NOT_RUN changed implementation; verify reuse, no duplicate settings/scope/picker/theme. |
| UI02 | NOT_RUN browser computed contrast/typography/spacing, dark/light/system; compare existing R05/R06, no new canvas changes. |
| UI03 | NOT_RUN registered icons, accessible names, glyph > captions for future narrow rail, status not color only. |
| UI04 | NOT_RUN disclosure enter/exit, rapid open/close, reduced motion, focus/inert and no layout jump. |
| UI05 | NOT_RUN room-first existing sheet, Back/Esc/focus restore, draft/attachments preserved, no extra route. |
| UI06 | NOT_RUN actual 320/360/390/400/430/600/768/1024/1440/1920 and 200% where applicable, local overflow only, touch targets, mobile keyboard/safe-area. |
| UI07 | NOT_RUN EN/RU/HY/ES copy/ARIA, long labels, locale state, locale integrity. |
| UI08 | NOT_RUN keyboard-only, screen reader semantics, focus, contrast, forced colors/reduced motion, no hidden tabbables. |
| UI09 | NOT_RUN actual status/default off/blocked/empty/configured/stale, no writes on read, ordinary message and realtime regression. |
| UI10 | NOT_RUN exact membership, no peer policy disclosure, no inferred consent/Send/delivery/spend, normal message mode preserved. |
| UI11 | NOT_RUN exact CI, focused browser and owner-local changed-flow proof; deployed smoke only after separate release approval. |

No frontend generated in UI00 checkpoint. Fix dependent test defect first in same commit; next DIA5a. No cosmetic loop or old D0–D7 restart.
