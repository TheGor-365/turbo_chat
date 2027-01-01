// A native toggle can coalesce a close/open pair. A dialog's queued close
// can also arrive after reopening. Read the final state, but invalidate the
// previous decision whenever this batch crossed an inactive state.
export function observeDialoguePanel(panel) {
  const observer = new MutationObserver(records => {
    if (panel.active() && records.some(change => {
      switch (change.attributeName) {
        case "open": return change.oldValue === null
        case "hidden": return change.oldValue !== null
        case "data-view": return change.oldValue !== "room"
      }
    })) panel.clear()
    panel.sync()
  })
  const watch = (node, attributeFilter) => {
    if (node) observer.observe(node, {attributeFilter, attributeOldValue: true})
  }
  watch(panel.fold, ["open"])
  watch(panel.sheet, ["open", "hidden", "data-view"])
  return observer
}
