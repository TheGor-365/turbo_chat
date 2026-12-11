# C1 — isolated local QA preflight (read-only)
2026-12-06. Last fully CI-verified candidate aa4f161d4bbfef6213ad381a1a75698c97c5b613; exact 6/6 SUCCESS. Last known local runtime 4e9af35425abd43a3d8c969b3dc5e83782521b7d. This read-only preflight is independent of final candidate selection: NOT an activation, migration, paid request or R1 acceptance. See [CURRENT](../release_control/CURRENT.md). Re-pin and recheck exact candidate delta before activation.

Prior QA uses project turbo-chat-p4-qa, private Compose configuration, port 3001 and cloned DB turbo_chat_p4_clone. Do not use default Compose from source root (its project is turbo-chat-dev). Other worktree and production remain untouched. The delta has one additive migration 20261205150000_create_ai_knowledge_assets.rb, no backfill, and unchanged dependency/Compose/Dockerfile/importmap files. Exact CI upgrade drills PASS. Do not migrate until target and owner decision verified.

Code candidate aa4f161d4bbfef6213ad381a1a75698c97c5b613 (exact CI PASS, owner activation NOT_RUN): full nontruncated tree diff from 4e9af354 = 143 changed blobs, one additive knowledge migration above, old migrations and dependencies/Docker/Compose/database/cable unchanged. No data backfill. Rollback of the migration drops the new knowledge table; never perform it automatically after actual use. This delta review is complete for this SHA; recheck only if runtime changes. The read-only command below is unchanged and can be run without waiting for CI.

## Completed owner evidence — 2026-12-06
Owner ran the block below to completion: source clean 4e9af354; web/db/redis IDs as listed, running, correct mount/image/health; clone turbo_chat_p4_clone; Knowledge absent/pending; 51 messages, 14 reservations (12 settled allocated 185715000 ticks; 2 uncertain allocated 2000000000 ticks); legacy nonempty_blocked count=1. **PREFLIGHT COMPLETE; paid cutover BLOCKED.** Do not repeat unless local state changes. No-spend activation still requires exact green code, private Compose/writer inventory, quiescence and explicit bounded owner decision. Do not delete or move legacy file or reconcile holds without evidence. Owner private Compose/writer inventory now COMPLETE (2026-12-06); see [C1_LOCAL_ACTIVATION](C1_LOCAL_ACTIVATION.md) for the next bounded operation. No activation yet.

## Owner action (one block, no modifications)
Run in Linux terminal. Return output only; do not paste environment variables, credentials, raw ledger content or personal messages. A stopped/missing/changed container or dirty/wrong source stops the check; no automatic restart or repair.

```bash
bash <<'BASH'
set -euo pipefail
cd "$HOME/Рабочий стол/rails_projects/lite/turbo_chat_p4_review"
test "$(git rev-parse HEAD)" = 4e9af35425abd43a3d8c969b3dc5e83782521b7d
test -z "$(git status --porcelain)"
echo "source=4e9af354 clean"
web=545cbb26aa89
db=0ecd089cde5c
redis=79ae9cedf1b2
for pair in "$web:web" "$db:db" "$redis:redis"; do
  id=${pair%:*}; service=${pair#*:}
  test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$id")" = turbo-chat-p4-qa
  test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$id")" = "$service"
  test "$(docker inspect -f '{{.State.Running}}' "$id")" = true
  echo "$service=$id running"
done
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app"}}{{.Source}}{{end}}{{end}}' "$web")" = "$(pwd -P)"
test "$(docker inspect -f '{{.Config.Image}}' "$web")" = turbo-chat-p4-qa-web:sec02-044becf
test "$(curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3001/up)" = 200
echo "qa_mount_image_health=PASS"
docker exec -i "$db" psql -U postgres -d turbo_chat_p4_clone -X -qAt -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SELECT 'database=' || current_database();
SELECT 'knowledge_table=' || CASE WHEN to_regclass('public.ai_knowledge_assets') IS NULL THEN 'absent' ELSE 'present' END;
SELECT 'knowledge_migration=' || CASE WHEN EXISTS (SELECT 1 FROM schema_migrations WHERE version='20261205150000') THEN 'applied' ELSE 'pending' END;
SELECT 'messages=' || count(*) FROM messages;
SELECT 'reservations=' || count(*) FROM ai_usage_reservations;
SELECT 'state=' || state || ' count=' || count(*) || ' allocated_ticks=' || coalesce(sum(allocated_ticks),0) FROM ai_usage_reservations GROUP BY state ORDER BY state;
ROLLBACK;
SQL
docker exec -i "$web" ruby -rjson - /app/storage/ai_h3_local_budget.json <<'RUBY'
path = ARGV.fetch(0)
begin
  stat = File.lstat(path)
rescue Errno::ENOENT
  puts "legacy=absent"
  exit
end
begin
  raise "invalid" unless stat.file?
  File.open(path, File::RDONLY | File::NONBLOCK) do |file|
    raise "invalid" unless file.flock(File::LOCK_SH | File::LOCK_NB)
    current = file.stat
    raise "invalid" unless current.file? && current.dev == stat.dev && current.ino == stat.ino
    raw = file.read(8 * 1024 * 1024 + 1)
    raise "invalid" unless raw && raw.bytesize <= 8 * 1024 * 1024
    data = JSON.parse(raw)
    raise "invalid" unless data.is_a?(Hash) && data.keys == ["entries"] && data["entries"].is_a?(Hash)
    entries = data.fetch("entries")
    puts "legacy=#{entries.empty? ? "empty" : "nonempty_blocked"} count=#{entries.size}"
  end
rescue StandardError
  puts "legacy=unavailable_or_invalid"
  exit 2
end
RUBY
echo C1_READ_ONLY_PREFLIGHT_COMPLETE
BASH
```

## Interpretation / next gate
Expected clone only; old baseline 51 messages, 14 reservations (12 settled, 2 uncertain), knowledge table absent/migration pending. Counts are expected from last observation, not assumptions of current state. If changed, inspect cause before activation; no deletion, settlement or automatic retry. Nonempty or invalid legacy file blocks paid cutover; absent/empty does not authorize spending. This inspection cannot prove other writers stopped. If actual QA IDs/mount/image differ, re-identify using labels and mount only; no default Compose. No sync yet.

Once output reviewed and bounded QA activation explicitly decided, pin exact CI-green code (not this docs commit), verify old writers stopped, preserve existing isolated clone/volumes/other worktree, explicitly review additive migration and compatibility/rollback; build changed JS/CSS, use only correct QA config, verify schema, counts, health and exact SHA. Then run new `script/ai_usage_readiness.rb` via verified QA web container ID with development environment, not default Compose. Only after local no-spend previews and remaining Signal Deck checks, review real paid semantic scenarios from [contextual_semantic_vectors_v1.json](contextual_semantic_vectors_v1.json) under separate budget authorization. No context expansion, production or automatic Send. Actual local preflight COMPLETE (above); activation/semantic gate NOT_RUN. Paid cutover BLOCKED by nonempty historical ledger; preserve all holds.
