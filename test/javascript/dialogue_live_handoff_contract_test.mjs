import test from "node:test"
import assert from "node:assert/strict"
import { REASONS, projectItem, projectList, projectAcknowledgement, projectClosure } from "../../app/javascript/lib/dialogue_live_handoff_contract.mjs"

const at = "2026-12-26T12:00:00.123456Z"
const pending = {id: 41, status: "pending", reason: "approved_faq_required",
  source_message_id: 987654321, policy_revision: 3, created_at: at,
  acknowledged_at: null, paid_authorized: false, send_authorized: false}

test("projection only retains bounded presentation fields and internal handoff identity", () => {
  const item = projectItem(pending)
  assert.deepEqual(item, {id: 41, status: "pending", reason: "approved_faq_required", created_at: at, acknowledged_at: null})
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

const seenAt = "2026-12-26T12:01:00.123456Z"
const closedAt = "2026-12-26T12:02:00.123456Z"

test("closed projection retains closure and awareness without internal evidence", () => {
  for (const acknowledged_at of [null, seenAt]) {
    const closed = {...pending, status: "closed", acknowledged_at, closed_at: closedAt}
    const item = projectItem(closed)
    assert.deepEqual(item, {id: 41, status: "closed", reason: pending.reason,
      created_at: at, acknowledged_at, closed_at: closedAt})
    assert.equal(projectList({items: [closed]})[0].closed_at, closedAt)
    assert(Object.isFrozen(item))
  }
})

test("closure response cannot invent awareness, alternate identity, chronology or Send", () => {
  const priorPending = projectItem(pending)
  const acknowledged = {...pending, status: "acknowledged", acknowledged_at: seenAt}
  const priorSeen = projectItem(acknowledged)
  const closed = {...pending, status: "closed", closed_at: closedAt}
  assert.equal(projectClosure({item: closed}, priorPending).status, "closed")
  const closedSeen = {...closed, acknowledged_at: seenAt}
  assert.equal(projectClosure({item: closedSeen}, priorSeen).acknowledged_at, seenAt)
  for (const mutation of [
    {id: 42}, {reason: "payment_or_refund"}, {created_at: seenAt},
    {acknowledged_at: seenAt}, {closed_at: null}, {closed_at: "2026-12-25T12:00:00.000000Z"},
    {send_authorized: true}, {paid_authorized: true}, {response_hmac: "forbidden"}
  ]) assert.throws(() => projectClosure({item: {...closed, ...mutation}}, priorPending))
  assert.throws(() => projectClosure({item: closed}, priorSeen))
  assert.throws(() => projectClosure({item: {...closedSeen, closed_at: at}}, priorSeen))
  assert.throws(() => projectClosure({item: acknowledged}, priorSeen))
  assert.throws(() => projectClosure({item: closed}, projectItem(closed)))
  assert.throws(() => projectItem({...pending, closed_at: closedAt}))
  const {closed_at, ...missing} = closed
  assert.throws(() => projectItem(missing))
  assert.throws(() => projectAcknowledgement({item: closed}, 41))
})