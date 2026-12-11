# Signal Deck V2.2 — обязательные визуальные эталоны
Дата 06.12.2026. Источник: предоставленные владельцем screenshots локального Turbo Chat desktop EN dark; обрезаны до публично безопасных UI-фрагментов, без браузерных вкладок, имён, аватаров и текста сообщений. Это положительные примеры визуальной композиции, не подтверждение всех функций или light/mobile. Перед изменением UI открыть соответствующий PNG и прочитать [полный стандарт](../../TURBO_CHAT_SIGNAL_DECK_DESIGN_SYSTEM_V2_2026-11-17.md), UI00 и UI01–UI11. Не копировать скриншоты в приложение как картинки, переиспользовать настоящую реализацию.

## R01 — Context Studio / выбор области
![Контекст, scope cards and effective context](01-context-scope.png)
Переиспользовать карточки выбора, иконку+title+meta, status chip, primary/secondary hierarchy, компактные строки. Источник: `app/views/layouts/_new_message_form.html.erb`, `app/javascript/controllers/ai_context_studio_controller.js`, `app/assets/stylesheets/chat_ai_context_studio.scss`.

## R02 — AI Plan / карточки данных
![Карточки Mode and Effective preferences](02-plan-cards.png)
Переиспользовать семантический icon tile, заголовок, label/value hierarchy, акцентные раскрытия, тихие действия. Не растягивать карточки до пустых половин экрана без необходимости. Источник: `ai_answer_entry_controller.js` (renderPlanCards), canonical composer partial and existing Plan CSS.

## R03 — AI instructions / редактор и footer
![Редактор и версионирование](03-instruction-editor.png)
Переиспользовать disclosure активной версии, label+field, counter, icon-led primary/secondary buttons и отдельную нижнюю зону действий. Высоту редактора выбирать по назначению; короткие поля autosize с одной строки. Источник: canonical composer partial, `room_ai_instructions_controller.js`.

## R04 — Message settings / custom select
![Стили и выбор языка](04-message-settings.png)
Переиспользовать icon-led choice cards, спокойную выбранную поверхность, локализованные подписи и флаги, native-backed custom select. Источник: canonical composer partial, `ai_draft_controller.js`, `ui_select_controller.js`, `chat_signal_select.scss`.

## R05 — Room settings / switches and popovers
![Room settings](05-room-settings.png)
Переиспользовать компактные status cards, ON/OFF с текстом, иконки, локализованный select, disclosure details. Источник: canonical composer partial, existing room settings controllers and shared select. Проверить touch/keyboard, не копировать ширину desktop на mobile.

## R06 — AI Plan / безопасность и стоимость
![Safety and control](06-plan-safety.png)
Переиспользовать короткие фактические label/value rows, смысловой цвет, иконку статуса и прозрачные ограничения. Не прятать cost/consent/Send. Источник: canonical Plan renderer in `ai_answer_entry_controller.js`. Снимок показывает будущую резервацию, не списание.

## Mobile — обязательная поправка владельца 07.12.2026
Desktop R01–R06 остаются эталонами семантики, цвета, типографики и компонентов, не разрешением переносить длинные CTA или multi-row action navigation на narrow panels. 0A F2 имеет приоритет: icon-first single horizontal rail, local overflow, content first, full localized accessible names. Mobile 400×793 owner defect observations recorded in CURRENT/LIVE_STATUS; private original screenshots not published. New positive mobile reference only after actual acceptance.

## Обязательный pre-code record
`UI00: reference IDs opened | existing paths/classes/controllers inspected | reused components | required differences | icon/action/typography/spacing map | states & motion | responsive/themes/locales/a11y | ACL/consent/spend/Send | planned UI01–UI11 evidence`. Если эталоны недоступны — BLOCKED, не генерация. После изменения: точный SHA, CI, локальная визуальная проверка и явно незакрытые пункты. Новый UI не принимается по одному desktop screenshot.
