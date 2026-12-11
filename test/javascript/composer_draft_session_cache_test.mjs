import test from "node:test"
import assert from "node:assert/strict"
import {
  activateComposerDraftScope, activateComposerDraftRoom, discardComposerDraft, saveComposerDraft, readComposerDraft
} from "../../app/javascript/lib/composer_draft_session_cache.mjs"

class MemoryStorage {
  constructor() { this.data = new Map() }
  get length() { return this.data.size }
  key(i) { return [...this.data.keys()][i] ?? null }
  setItem(key, value) { this.data.set(key, value) }
  getItem(key) { return this.data.get(key) ?? null }
  removeItem(key) { this.data.delete(key) }
}

const scope = "a".repeat(32)
const nextScope = "b".repeat(32)
const binding = "c".repeat(64)
const nextBinding = "d".repeat(64)
const original = "Воспроизвёл HTTP 422 на staging. Сначала проверю причину; цену и срок пока не подтверждаю.\n"
const edited = "HTTP 422 воспроизводится на staging. Проверю валидацию и логи; стоимость и срок пока не согласованы.\n"
const save = (storage, text = original) => saveComposerDraft(storage, scope, 1, 5, binding, text)
const read = storage => readComposerDraft(storage, scope, 1, 5, binding)

test("preserves exact text, multiline Unicode, whitespace and latest edit", () => {
  const storage = new MemoryStorage()
  assert.equal(save(storage), true)
  assert.equal(read(storage), original)
  assert.equal(save(storage, edited), true)
  assert.equal(read(storage), edited)
  assert.equal(save(storage, "  \n🙂  "), true)
  assert.equal(read(storage), "  \n🙂  ")
})

test("actor, room, session and tab storage are independent", () => {
  const storage = new MemoryStorage()
  assert.equal(save(storage), true)
  assert.equal(saveComposerDraft(storage, scope, 1, 6, binding, edited), true)
  assert.equal(readComposerDraft(storage, scope, 1, 6, binding), edited)
  assert.equal(readComposerDraft(storage, scope, 2, 5, binding), null)
  assert.equal(readComposerDraft(storage, nextScope, 1, 5, binding), null)
  assert.equal(read(new MemoryStorage()), null)
  assert.equal(read(storage), original)
})

test("scope activation purges stale sessions and actors without removing unrelated caches", () => {
  const storage = new MemoryStorage()
  storage.setItem("unrelated", "keep")
  save(storage)
  saveComposerDraft(storage, scope, 1, 6, binding, edited)
  saveComposerDraft(storage, scope, 2, 5, binding, edited)
  saveComposerDraft(storage, nextScope, 1, 5, binding, edited)
  assert.equal(activateComposerDraftScope(storage, scope, 1), true)
  assert.equal(storage.length, 3)
  assert.equal(read(storage), original)
  assert.equal(readComposerDraft(storage, scope, 1, 6, binding), edited)
  assert.equal(readComposerDraft(storage, scope, 2, 5, binding), null)
  assert.equal(readComposerDraft(storage, nextScope, 1, 5, binding), null)
  assert.equal(activateComposerDraftScope(storage), true)
  assert.equal(storage.length, 1)
  assert.equal(storage.getItem("unrelated"), "keep")
})

test("explicit discard or empty text removes only the intended draft", () => {
  const storage = new MemoryStorage()
  save(storage)
  saveComposerDraft(storage, scope, 1, 6, binding, edited)
  assert.equal(discardComposerDraft(storage, scope, 1, 5, binding), true)
  assert.equal(read(storage), null)
  assert.equal(readComposerDraft(storage, scope, 1, 6, binding), edited)
  save(storage)
  assert.equal(save(storage, ""), true)
  assert.equal(read(storage), null)
})

test("malformed and oversized writes never restore stale or truncated text", () => {
  const storage = new MemoryStorage()
  save(storage)
  assert.equal(save(storage, "🙂".repeat(20_000)), false)
  assert.equal(read(storage), null)
  save(storage)
  const key = storage.key(0)
  storage.setItem(key, "{broken")
  assert.equal(read(storage), null)
  assert.equal(storage.length, 0)
  save(storage)
  storage.setItem(storage.key(0), JSON.stringify({v: 2, text: original}))
  assert.equal(read(storage), null)
  assert.equal(saveComposerDraft(storage, "invalid", 1, 5, binding, original), false)
  assert.equal(saveComposerDraft(storage, scope, 1, "../5", binding, original), false)
})

test("storage access and quota failures fail closed without throwing", () => {
  const storage = new MemoryStorage()
  save(storage)
  storage.setItem = () => { throw new Error("quota") }
  assert.equal(save(storage, edited), false)
  assert.equal(read(storage), null)
  const denied = new Proxy({}, {get() { throw new Error("denied") }})
  assert.equal(activateComposerDraftScope(denied, scope, 1), false)
  assert.equal(save(denied), false)
  assert.equal(read(denied), null)
  assert.equal(discardComposerDraft(denied, scope, 1, 5, binding), false)
})


test("membership replacement cannot restore a previous draft; activation removes only stale room bindings", () => {
  const storage = new MemoryStorage()
  assert.equal(save(storage), true)
  assert.equal(saveComposerDraft(storage, scope, 1, 6, binding, edited), true)
  assert.equal(readComposerDraft(storage, scope, 1, 5, nextBinding), null)
  assert.equal(activateComposerDraftRoom(storage, scope, 1, 5, nextBinding), true)
  assert.equal(read(storage), null)
  assert.equal(readComposerDraft(storage, scope, 1, 6, binding), edited)
  assert.equal(saveComposerDraft(storage, scope, 1, 5, nextBinding, edited), true)
  assert.equal(readComposerDraft(storage, scope, 1, 5, nextBinding), edited)
  assert.equal(activateComposerDraftRoom(storage, scope, 1, 5, "invalid"), false)
})
