import test from "node:test"
import assert from "node:assert/strict"
import { REASONS, projectItem, projectList, projectAcknowledgement } from "../../app/javascript/lib/dialogue_live_handoff_contract.mjs"

const at = "2026-12-26T12:00:00.123456Z"
const pending = {id: 41, status: "pending", reason: "approved_faq_required",
  source_message_id: 987654321, policy_revision: 3, created_at: at,
  acknowledged_at: null, paid_authorized: false, send_authorized: false}

test("projection only retains bounded presentation fields and internal handoff identity", () => {
  const item = projectItem(pending)
  assert.deepEqual(item, {id: 41, status: "pending", reason: "approved_faq_required", created_at: at})
  for (const reason of REASONS) assert.equal(projectItem({...pending, reason}).reason, reason)
  assert(Object.isFrozen(item))
  assert.equal(projectList({items: []}).length, 0)
})

test("rejects unrecognized values, evidence drift in shape, and permission escalations", () => {
  for (const mutation of [
    {reason: "<img src=x onerror=alert(1)>"}, {status: "sent"}, {id: "41"},
    {paid_authorized: true}, {send_authorized: true}, {created_at: "invalid"},
    {acknowledged_at: at}, {source_message_id: -1}, {response_hmac: "not allowed"},
  ]) assert.throws(() => projectItem({...pending, ...mutation}))
  const {policy_revision, ...missing} = pending
  assert.throws(() => projectItem(missing))
  assert.throws(() => projectList({items: [pending, pending]}))
  assert.throws(() => projectList({items: Array.from({length: 31}, (_, i) => ({...pending, id: i + 1}))}))
  assert.throws(() => projectList({items: [], paid_authorized: false}))
})

test("acknowledgement must return the exact identity and acknowledged status", () => {
  const acknowledged = {...pending, status: "acknowledged", acknowledged_at: at}
  assert.equal(projectAcknowledgement({item: acknowledged}, 41).status, "acknowledged")
  assert.throws(() => projectAcknowledgement({item: acknowledged}, 42))
  assert.throws(() => projectAcknowledgement({item: pending}, 41))
  assert.throws(() => projectAcknowledgement({item: {...acknowledged, status: "stale"}}, 41))
  assert.throws(() => projectAcknowledgement({item: {...acknowledged, acknowledged_at: null}}, 41))
})
