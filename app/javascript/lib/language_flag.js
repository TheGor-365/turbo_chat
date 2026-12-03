// Decorative locale markers; keep accessible names and submitted IDs intact.
// Explicit allowlist, not inferred from translated labels or user content.
const LANGUAGES = new Set(["ru","en","hy","es","fr","de","pt","uk","ar","zh","ja"])
export function prependLanguageFlag(node, locale) {
  if (!LANGUAGES.has(locale)) return
  const flag = document.createElement("span")
  flag.className = "sd-language-flag"
  flag.dataset.languageFlag = locale
  flag.setAttribute("aria-hidden", "true")
  node.prepend(flag)
}
