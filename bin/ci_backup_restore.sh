#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

# This script only accepts synthetic CI fixtures from ci_production_smoke.
# It cannot operate against a developer workstation, Compose DB or Railway.
if [[ "${GITHUB_ACTIONS:-}" != "true" || -z "${RUNNER_TEMP:-}" ||
      -z "${GITHUB_RUN_ID:-}" || $# -ne 6 ]]; then
  echo "Refusing backup/restore outside the disposable GitHub Actions smoke" >&2
  exit 2
fi

source_db="$1"
source_storage="$(realpath "$2")"
image="$3"
room_id="$4"
document_id="$5"
attachment_id="$6"
expected_db="relay-smoke-$GITHUB_RUN_ID-${GITHUB_RUN_ATTEMPT:-1}-postgres"
if [[ "$source_db" != "$expected_db" ||
      "$source_storage" != "$RUNNER_TEMP"/relay-production-smoke.*/private ||
      ! -d "$source_storage" || "$image" != "turbo-chat:release-candidate" ||
      -z "${SECRET_KEY_BASE:-}" || -z "${RELAY_SMOKE_PASSWORD:-}" ]]; then
  echo "Refusing backup/restore: input is not a synthetic CI fixture" >&2
  exit 2
fi
for id in "$room_id" "$document_id" "$attachment_id"; do
  [[ "$id" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid synthetic fixture ID" >&2; exit 2; }
done
docker inspect "$source_db" >/dev/null

# The dedicated CI runner must have exactly the two allowed source services
# running, no published DB/cache ports, no incomplete synthetic media marker,
# and no other PostgreSQL connection or unresolved prepared transaction.
# This observes capture boundaries; it is NOT a production write fence.
source_network="${source_db%-postgres}"
source_web="$source_network-web"
source_redis="$source_network-redis"
assert_source_quiescent() {
  local marker_state running containers expected ports counts clients prepared service
  if ! marker_state="$(docker run --rm --network none --user 0:0 \
      -v "$source_storage:/source:ro" --entrypoint bash "$image" \
      -c 'set -e; test -d /source && test -r /source && test -x /source || exit 2
          if compgen -G "/source/.ci-writer-active-*" >/dev/null; then echo active
          elif test -e /source/.ci-writer-release; then echo release
          else echo clear; fi')"; then
    echo "Refusing snapshot: could not inspect synthetic writer markers" >&2
    exit 2
  fi
  case "$marker_state" in
    active) echo "Refusing snapshot: synthetic CI writer still active" >&2; exit 2 ;;
    release) echo "Refusing snapshot: synthetic writer release not cleaned up" >&2; exit 2 ;;
    clear) ;;
    *) echo "Refusing snapshot: ambiguous synthetic marker state" >&2; exit 2 ;;
  esac
  if ! running="$(docker inspect --format '{{.State.Running}}' "$source_web")" ||
      [[ "$running" != false ]]; then
    echo "Refusing snapshot: source web not proven stopped" >&2
    exit 2
  fi
  expected="$(printf '%s\n' "$source_db" "$source_redis" | LC_ALL=C sort)"
  if ! containers="$(docker ps --format '{{.Names}}' | LC_ALL=C sort)" ||
      [[ "$containers" != "$expected" ]]; then
    echo "Refusing snapshot: unexpected running container or missing source service" >&2
    exit 2
  fi
  for service in "$source_db" "$source_redis"; do
    if ! ports="$(docker port "$service")" || [[ -n "$ports" ]]; then
      echo "Refusing snapshot: source service port exposure not excluded" >&2
      exit 2
    fi
  done
  if ! counts="$(docker exec -i \
      -e 'PGOPTIONS=-c default_transaction_read_only=on -c statement_timeout=5000' \
      "$source_db" psql -X -qAt -F '|' -v ON_ERROR_STOP=1 -U postgres \
      -d turbo_chat_pro -f - < script/ci_recovery_quiescence.sql)" ||
      [[ ! "$counts" =~ ^1\|([0-9]+)\|([0-9]+)$ ]]; then
    echo "Refusing snapshot: PostgreSQL quiescence probe failed" >&2
    exit 2
  fi
  clients="${BASH_REMATCH[1]}"
  prepared="${BASH_REMATCH[2]}"
  if [[ "$clients" != 0 ]]; then
    echo "Refusing snapshot: other PostgreSQL backend active or idle" >&2
    exit 2
  fi
  if [[ "$prepared" != 0 ]]; then
    echo "Refusing snapshot: unresolved PostgreSQL prepared transaction" >&2
    exit 2
  fi
}
assert_source_quiescent

scratch="$(mktemp -d "$RUNNER_TEMP/relay-restore.XXXXXXXX")"
backup="$scratch/backup"
restore_network=""
restore_db=""
restore_redis=""
restored_private=""
network_created=0
db_created=0
redis_created=0

cleanup_restore_case() {
  if [[ "$redis_created" == 1 ]]; then
    docker stop -t 2 "$restore_redis" >/dev/null 2>&1 || true
  fi
  if [[ "$db_created" == 1 ]]; then
    docker stop -t 2 "$restore_db" >/dev/null 2>&1 || true
  fi
  if [[ "$network_created" == 1 ]]; then
    docker network rm "$restore_network" >/dev/null 2>&1 || true
  fi
  # The production entrypoint chowns only the disposable restored media root.
  # Reset its ownership before CI runner cleanup; never modify source files.
  if [[ -n "$restored_private" && -d "$restored_private" ]]; then
    docker run --rm --network none --user 0:0 \
      -v "$restored_private:/target" --entrypoint chown "$image" \
      -R "$(id -u):$(id -g)" /target >/dev/null 2>&1 || true
  fi
  network_created=0
  db_created=0
  redis_created=0
  restore_network=""
  restore_db=""
  restore_redis=""
  restored_private=""
}
cleanup() {
  cleanup_restore_case
  rm -rf -- "$scratch"
}
trap cleanup EXIT
mkdir -p "$backup"

# Boot Rails only against the known disposable source, with PostgreSQL in
# read-only mode and the actual media tree mounted read-only. The empty tmpfs
# satisfies the unmodified production entrypoint/boot guard; the guarded
# runner resolves every persisted blob against the separate source mount.
capture_source_inventory() {
  local destination="$1"
  local inventory_log="$scratch/source-inventory.log"
  local -a receipts=()
  assert_source_quiescent
  if ! docker run --rm --network "$source_network" \
      -e RAILS_ENV=production -e PGHOST="$source_db" -e PGPORT=5432 -e PGUSER=postgres \
      -e PGPASSWORD=relay-ci-temporary-only -e 'PGOPTIONS=-c default_transaction_read_only=on' \
      -e REDIS_URL="redis://$source_redis:6379/0" -e SECRET_KEY_BASE \
      -e TURBO_CHAT_STORAGE_ROOT=/data/ci-inventory-boot \
      -e RAILWAY_VOLUME_MOUNT_PATH=/data/ci-inventory-boot \
      -e RAILWAY_VOLUME_NAME=ci-only-inventory-boot \
      -e RELAY_CI_READ_ONLY_INVENTORY=1 -e RELAY_CI_SOURCE_DB="$source_db" \
      --tmpfs /data/ci-inventory-boot:rw,nosuid,nodev \
      -v "$source_storage:/data/ci-recovery-source:ro" \
      "$image" bin/rails runner script/ci_recovery_source_inventory.rb >"$inventory_log" 2>&1; then
    grep -E '^Refusing (inventory|non-disposable|unexpected|source|empty)' "$inventory_log" >&2 || true
    echo "FAIL: read-only source inventory could not be verified" >&2
    return 1
  fi
  mapfile -t receipts < <(grep '^RECOVERY_INVENTORY=' "$inventory_log")
  [[ "${#receipts[@]}" == 1 ]] || { echo "FAIL: missing or ambiguous inventory receipt" >&2; return 1; }
  printf '%s\n' "${receipts[0]#RECOVERY_INVENTORY=}" > "$destination"
  assert_source_quiescent
}

capture_source_inventory "$backup/inventory.json"
echo "Read-only source PostgreSQL 18 + complete original/attachment inventory: PASS"
echo "Creating a read-only snapshot of disposable CI PostgreSQL and private media"
docker exec -e 'PGOPTIONS=-c default_transaction_read_only=on' "$source_db" pg_dump -U postgres -d turbo_chat_pro \
  --format=custom --no-owner --no-acl > "$backup/database.dump"
docker exec -i "$source_db" pg_restore --list < "$backup/database.dump" >/dev/null
assert_source_quiescent

# Read the complete private mount as root in an unprivileged CI helper process;
# never chmod, chown or delete the source files. No network is provided.
docker run --rm --network none --user 0:0 \
  -v "$source_storage:/source:ro" --entrypoint tar "$image" \
  -czf - -C /source . > "$backup/active_storage.tar.gz"
tar -tzf "$backup/active_storage.tar.gz" >/dev/null
assert_source_quiescent
capture_source_inventory "$scratch/post-capture-inventory.json"
cmp -s "$backup/inventory.json" "$scratch/post-capture-inventory.json" ||
  { echo "FAIL: source original/attachment inventory changed during capture" >&2; exit 1; }
echo "Source original/attachment inventory stable before and after capture: PASS"
echo "CI source process and PostgreSQL quiescence checks at capture boundaries: PASS"
(
  cd "$backup"
  sha256sum database.dump active_storage.tar.gz inventory.json > SHA256SUMS
  sha256sum --check --status SHA256SUMS
)

# Deliberately corrupt only a temporary COPY and prove checksum validation
# rejects it. The original backup remains byte-identical.
mkdir "$scratch/tampered"
cp "$backup/database.dump" "$backup/active_storage.tar.gz" \
  "$backup/inventory.json" "$backup/SHA256SUMS" "$scratch/tampered/"
printf 'tamper' >> "$scratch/tampered/active_storage.tar.gz"
if ( cd "$scratch/tampered" && sha256sum --check --status SHA256SUMS ); then
  echo "FAIL: tampered private archive was accepted" >&2
  exit 1
fi
echo "Backup integrity and negative corruption gate: PASS"

# Every recovery is isolated: a distinct internal-only Docker network, fresh DB,
# Redis and media root. The first run tests plaintext recovery; the second
# repeats the ENTIRE Rails/ACL/content acceptance from decrypted ciphertext.
run_isolated_restore() {
  local recovery_kind="$1"
  local snapshot="$2"
  [[ "$recovery_kind" == "plain" || "$recovery_kind" == "age" ]] ||
    { echo "Unknown CI recovery kind" >&2; exit 2; }
  restore_network="relay-restore-$GITHUB_RUN_ID-${GITHUB_RUN_ATTEMPT:-1}-$recovery_kind"
  restore_db="$restore_network-postgres"
  restore_redis="$restore_network-redis"
  restored_private="$scratch/restored-private-$recovery_kind"
  mkdir -p "$restored_private"

# Restore to a NEW isolated Docker network, a NEW PostgreSQL instance and a
# DIFFERENT private media mount. None can connect to the original CI database.
docker network create --internal "$restore_network" >/dev/null
network_created=1
docker run -d --rm --name "$restore_db" --network "$restore_network" \
  -e POSTGRES_DB=turbo_chat_pro -e POSTGRES_PASSWORD=ci-disposable-restore-only \
  postgres:18-alpine >/dev/null
db_created=1
for attempt in $(seq 1 40); do
  if docker exec "$restore_db" pg_isready -U postgres -d turbo_chat_pro >/dev/null 2>&1; then break; fi
  sleep 2
done
docker exec "$restore_db" pg_isready -U postgres -d turbo_chat_pro
docker exec -i "$restore_db" pg_restore -U postgres -d turbo_chat_pro \
  --no-owner --no-acl < "$snapshot/database.dump"

# Archive was generated from synthetic CI bytes. Extract into a new directory
# only; never extract into the source mount or the repository.
docker run -i --rm --network none --user 0:0 \
  -v "$restored_private:/target" --entrypoint tar "$image" \
  -xzf - -C /target < "$snapshot/active_storage.tar.gz"
docker run -d --rm --name "$restore_redis" --network "$restore_network" \
  redis:7-alpine >/dev/null
redis_created=1

echo "Booting production Rails solely against restored CI DB and recovered media"
docker run -i --rm --network "$restore_network" \
  -e RAILS_ENV=production \
  -e PGHOST="$restore_db" -e PGPORT=5432 -e PGUSER=postgres \
  -e PGPASSWORD=ci-disposable-restore-only \
  -e REDIS_URL="redis://$restore_redis:6379/0" \
  -e SECRET_KEY_BASE \
  -e TURBO_CHAT_STORAGE_ROOT=/data/turbo-chat-private \
  -e RAILWAY_VOLUME_MOUNT_PATH=/data/turbo-chat-private \
  -e RAILWAY_VOLUME_NAME=ci-only-restored-volume \
  -e RELAY_CI_ISOLATED_RESTORE=1 \
  -e RELAY_CI_RECOVERY_KIND="$recovery_kind" \
  -e RELAY_CI_EXPECTED_INVENTORY="$(cat "$snapshot/inventory.json")" \
  -e RELAY_SMOKE_PASSWORD \
  -e RELAY_CI_ROOM_ID="$room_id" \
  -e RELAY_CI_DOCUMENT_ID="$document_id" \
  -e RELAY_CI_ATTACHMENT_ID="$attachment_id" \
  -v "$restored_private:/data/turbo-chat-private" \
  "$image" bin/rails runner - <<'RUBY'
require "digest"
require "json"
require Rails.root.join("lib/recovery/inventory_receipt")
require "warden/test/helpers"
require "action_dispatch/testing/integration"

abort "Refusing non-isolated recovery" unless
  ENV["RELAY_CI_ISOLATED_RESTORE"] == "1" &&
  ENV.fetch("PGHOST", "").match?(/\Arelay-restore-[0-9]+-[0-9]+-(?:plain|age)-postgres\z/) &&
  %w[plain age].include?(ENV["RELAY_CI_RECOVERY_KIND"]) &&
  ENV.fetch("PGHOST").end_with?("-#{ENV.fetch("RELAY_CI_RECOVERY_KIND")}-postgres") &&
  ENV["RAILWAY_VOLUME_NAME"] == "ci-only-restored-volume" &&
  Rails.env.production?

def check(condition, label)
  abort "FAIL: #{label}" unless condition
end

ActiveRecord::Base.connection_pool.with_connection do |adapter|
  check(adapter.select_value("SELECT current_database()") == "turbo_chat_pro" &&
    adapter.raw_connection.server_version / 10_000 == 18, "restored disposable PostgreSQL 18")
end
expected_receipt = JSON.parse(ENV.fetch("RELAY_CI_EXPECTED_INVENTORY"))
Recovery::InventoryReceipt.verify!(expected_receipt)
puts "PASS: restored #{ENV.fetch("RELAY_CI_RECOVERY_KIND")} complete original/attachment inventory matches source"

owner = User.find_by!(email: "relay-ci-owner@example.test")
member = User.find_by!(email: "relay-ci-member@example.test")
outsider = User.find_by!(email: "relay-ci-outsider@example.test")
check([owner, member, outsider].all? { |user|
  user.valid_password?(ENV.fetch("RELAY_SMOKE_PASSWORD"))
}, "restored account authentication hashes")

room = Room.find(ENV.fetch("RELAY_CI_ROOM_ID").to_i)
document = AiDeliverable.find(ENV.fetch("RELAY_CI_DOCUMENT_ID").to_i)
attachment = ActiveStorage::Attachment.find(ENV.fetch("RELAY_CI_ATTACHMENT_ID").to_i)
check(room.participants.pluck(:user_id).sort == [owner.id, member.id].sort,
  "restored private membership")
check(room.accessible_to?(owner) && room.accessible_to?(member) &&
  !room.accessible_to?(outsider), "restored private room boundaries")
check(document.room_id == room.id && document.owner_id == owner.id,
  "restored H5 owner")
revision = document.latest_revision
check(revision.version == 1 && revision.body_markdown.include?("relay-ci-private-h5") &&
  revision.body_sha256 == Digest::SHA256.hexdigest(revision.body_markdown),
  "restored immutable H5 revision and SHA-256")
check(revision.source_message_ids.size == 1 &&
  room.messages.where(id: revision.source_message_ids, user_id: member.id).exists?,
  "restored H5 citation and source author")
AiWorkspace::RoomContextAccess.new.authorize!(room: room, actor: owner)

check(attachment.record_type == "Message" &&
  attachment.record.room_id == room.id &&
  attachment.blob.download == "relay-ci-secret-attachment\n",
  "restored permission-scoped attachment bytes")
standalone = ActiveStorage::Blob.find_by!(filename: "release-smoke-private.txt")
check(standalone.download == "relay-ci-private-media\n",
  "restored standalone private media bytes")
check(ActiveStorage::Blob.count >= 4, "restored blob inventory with concurrent media")

# Both independently staged writer messages and their media must appear in
# the SAME restored DB+disk recovery unit; partial pairs fail the test.
%w[1 2].each do |writer_id|
  staged = room.messages.find_by!(body: "relay-ci-concurrent-write:#{writer_id}")
  check(staged.user_id == member.id && staged.attachments.size == 1,
    "writer #{writer_id} DB/media attachment consistency")
  expected = "relay-ci-concurrent-media:#{writer_id}\n"
  check(staged.attachments.first.blob.download == expected,
    "writer #{writer_id} exact recovered media bytes")
end

# Exercise Rails route permissions against recovered DB and storage. Warden
# test helpers impersonate only these disposable CI accounts; production
# login was independently tested by ci_production_smoke before snapshot.
class RecoveredAppProbe
  include Warden::Test::Helpers

  def session_for(user)
    Warden.test_reset!
    login_as(user, scope: :user) if user
    ActionDispatch::Integration::Session.new(Rails.application).tap do |session|
      session.host! "localhost"
      session.https!
    end
  end

  def assert_get(user, path, status, body_marker: nil)
    session = session_for(user)
    session.get(path)
    actual = session.response.status
    abort "FAIL: restored HTTP ACL #{status} expected, got #{actual}" unless actual == status
    if body_marker && !session.response.body.include?(body_marker)
      abort "FAIL: restored HTTP content marker unavailable"
    end
  end
end

Warden.test_mode!
begin
  probe = RecoveredAppProbe.new
  h5_path = "/rooms/#{room.id}/ai_deliverables/#{document.id}/export.md?version=1"
  media_path = "/chat-attachments/#{attachment.id}"
  probe.assert_get(owner, h5_path, 200, body_marker: "relay-ci-private-h5")
  probe.assert_get(member, h5_path, 404)
  probe.assert_get(outsider, h5_path, 403)
  probe.assert_get(owner, media_path, 200, body_marker: "relay-ci-secret-attachment")
  probe.assert_get(member, media_path, 200, body_marker: "relay-ci-secret-attachment")
  probe.assert_get(outsider, media_path, 404)
ensure
  Warden.test_reset!
end
puts "PASS: restored production Rails, original roles, H5 ACL/SHA, citations and private media"
Recovery::InventoryReceipt.verify!(expected_receipt)

# After the positive plaintext proof only, alter THIS disposable recovery
# sandbox (not the source, archive or age recovery) into a locally coherent
# but incomplete DB/media pair. It must be refused despite all surviving
# originals being valid. The standalone synthetic fixture is unreferenced.
if ENV["RELAY_CI_RECOVERY_KIND"] == "plain"
  check(standalone.attachments.empty?, "negative fixture has no attachments")
  fixture_id = standalone.id
  fixture_key = standalone.key
  fixture_size = standalone.byte_size
  fixture_service = standalone.service
  standalone.purge
  check(!ActiveStorage::Blob.exists?(fixture_id) && !fixture_service.exist?(fixture_key),
    "coherent omission in disposable plaintext recovery")
  incomplete_receipt = Recovery::InventoryReceipt.capture
  check(incomplete_receipt["blob_count"] == expected_receipt["blob_count"] - 1 &&
    incomplete_receipt["total_bytes"] == expected_receipt["total_bytes"] - fixture_size &&
    incomplete_receipt["attachment_count"] == expected_receipt["attachment_count"],
    "surviving originals coherent but fewer than source")
  begin
    Recovery::InventoryReceipt.verify!(expected_receipt, actual: incomplete_receipt)
    abort "FAIL: coherently incomplete restored pair accepted"
  rescue Recovery::InventoryReceipt::Mismatch
    puts "PASS: coherent but incomplete restored DB/media pair rejected by source receipt"
  end
end
RUBY
  echo "Independent CI $recovery_kind PostgreSQL, media and Rails ACL recovery: PASS"
  cleanup_restore_case
}

run_isolated_restore "plain" "$backup"

# Protect the temporary synthetic backup with an age X25519 recipient. Neither
# ciphertext nor CI logs contain a private identity. The identity resides in a
# separate restrictive directory on the one-use GitHub runner, never in Git,
# an uploaded artifact, Railway, shared Drive or production storage.
for command in age age-keygen python3; do
  command -v "$command" >/dev/null ||
    { echo "Missing CI encryption prerequisite: $command" >&2; exit 1; }
done
identity_dir="$scratch/recovery-identity"
encrypted="$scratch/encrypted-backup"
decrypted="$scratch/decrypted-backup"
mkdir -m 0700 "$identity_dir" "$encrypted" "$decrypted"

# Prevent key material and synthetic credentials from being printed to logs.
age-keygen -o "$identity_dir/recovery.txt" >/dev/null 2>&1
recipient="$(age-keygen -y "$identity_dir/recovery.txt")"
[[ "$recipient" == age1* ]] || { echo "No age public recipient" >&2; exit 1; }
for file in database.dump active_storage.tar.gz inventory.json SHA256SUMS; do
  age -e -r "$recipient" -o "$encrypted/$file.age" "$backup/$file"
done
(
  cd "$encrypted"
  sha256sum database.dump.age active_storage.tar.gz.age inventory.json.age SHA256SUMS.age > CIPHERTEXT_SHA256SUMS
  sha256sum --check --status CIPHERTEXT_SHA256SUMS
)
test ! -e "$encrypted/recovery.txt" ||
  { echo "FAIL: backup contains private identity" >&2; exit 1; }

# Prove that a DIFFERENT private identity cannot decrypt the backup.
age-keygen -o "$identity_dir/wrong.txt" >/dev/null 2>&1
if age -d -i "$identity_dir/wrong.txt" \
    -o "$scratch/incorrect-key-recovery.dump" "$encrypted/database.dump.age" \
    >/dev/null 2>&1; then
  echo "FAIL: ciphertext accepted the wrong age identity" >&2
  exit 1
fi
rm -f -- "$scratch/incorrect-key-recovery.dump"

# Mutate only a temporary COPY of one ciphertext and assert that age detects
# authenticated-encryption corruption, independently of the SHA manifest.
python3 - "$encrypted/active_storage.tar.gz.age" "$scratch/corrupted-media.age" <<'PY'
from pathlib import Path
import sys

data = bytearray(Path(sys.argv[1]).read_bytes())
if len(data) < 128:
    raise SystemExit("Abnormally short synthetic age ciphertext")
index = max(64, len(data) // 2)
data[index] ^= 0x01
Path(sys.argv[2]).write_bytes(data)
PY
if age -d -i "$identity_dir/recovery.txt" \
    -o "$scratch/rejected-media.tar.gz" "$scratch/corrupted-media.age" \
    >/dev/null 2>&1; then
  echo "FAIL: corrupted ciphertext was accepted by age" >&2
  exit 1
fi
rm -f -- "$scratch/rejected-media.tar.gz"
echo "Synthetic age encrypt, ciphertext SHA, wrong-key and tamper rejection: PASS"

# Decrypt all FOUR protected artifacts into a directory distinct from the
# original plaintext snapshot. Compare bytes and validate the inner manifest
# before ever creating a second restored PostgreSQL instance.
for file in database.dump active_storage.tar.gz inventory.json SHA256SUMS; do
  age -d -i "$identity_dir/recovery.txt" \
    -o "$decrypted/$file" "$encrypted/$file.age"
  cmp -s "$backup/$file" "$decrypted/$file" ||
    { echo "FAIL: decrypted $file differs from snapshot" >&2; exit 1; }
done
(
  cd "$decrypted"
  sha256sum --check --status SHA256SUMS
)
tar -tzf "$decrypted/active_storage.tar.gz" >/dev/null
docker exec -i "$source_db" pg_restore --list < "$decrypted/database.dump" >/dev/null
echo "Synthetic age decryption and original DB/media SHA manifest: PASS"

run_isolated_restore "age" "$decrypted"
echo "Disposable CI plaintext and age-decrypted independent production restores: PASS"
