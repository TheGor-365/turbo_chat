// One read-only prompt renderer for prepared plans and completed receipts.
// Only server-owned, ordered prompt sections. No parsing arbitrary HTML.
const ICONS = Object.freeze({scope: "pencil", trust: "shield-check", fidelity: "check",
  output: "file-text", task: "palette", language: "globe", tone: "sliders-horizontal",
  context: "messages"})

function element(tag, className, text) {
  const node = document.createElement(tag)
  if (className) node.className = className
  if (text != null) node.textContent = String(text)
  return node
}

export function renderPromptTree(container, metadata, copy, iconFor) {
  if (!container) return
  const sections = metadata?.prompt_sections
  const list = element("div", "sd-prompt-tree")
  if (!Array.isArray(sections) || !sections.length) {
    // Older receipts or synthetic results cannot claim structured metadata.
    list.append(element("p", "sd-prompt-tree__fallback",
      metadata?.system_instruction || metadata?.editorial_instruction || copy.unknown || "—"))
    container.replaceChildren(list)
    return
  }
  const labels = copy.promptSections || {}
  for (const section of sections) {
    if (!section || typeof section.text !== "string") continue
    const id = section.id
    const label = labels[id] || {}
    const branch = element("details", "sd-generation-fact sd-prompt-tree__branch")
    branch.dataset.promptSection = String(id)
    const summary = element("summary", "sd-prompt-tree__heading")
    const icon = iconFor?.(ICONS[id] || "file-text")
    if (icon) {
      const wrap = element("span", "sd-prompt-tree__icon")
      wrap.append(icon)
      summary.append(wrap)
    }
    const content = element("span", "sd-prompt-tree__label")
    content.append(element("strong", "", label.title || String(id)))
    if (label.summary) content.append(element("span", "sd-prompt-tree__summary", label.summary))
    summary.append(content)
    branch.append(summary, element("p", "sd-prompt-tree__exact", section.text))
    list.append(branch)
  }
  container.replaceChildren(list)
}
