# frozen_string_literal: true

require "test_helper"
require "json"
require "yaml"

# Signal Deck V2.1 incremental source guard for C1, not a visual verdict.
# Keep the existing real-browser tests for focus, geometry and behavior.
class SignalDeckC1ContractTest < ActiveSupport::TestCase
  ROOT = Rails.root
  LOCALES = %w[en ru hy es].freeze
  SCOPES = %w[ai_context_studio ai_generation_preview].freeze
  CSS_BASELINE = JSON.parse(File.read(ROOT.join("docs/qa/signal_deck_c1_css_baseline.json")))

  test "C1 locale namespaces have all explicit keys and matching interpolation contracts" do
    SCOPES.each do |scope|
      dictionaries = LOCALES.to_h do |locale|
        path = ROOT.join("config/locales/#{scope}.#{locale}.yml")
        values = YAML.safe_load_file(path).fetch(locale).fetch("ui").fetch(scope)
        assert_kind_of Hash, values, path.to_s
        assert values.any?, path.to_s
        values.each do |key, value|
          assert_kind_of String, key, "#{scope}.#{locale}: quote YAML boolean-like keys"
          assert value.is_a?(String) && value.present?, "#{scope}.#{locale}.#{key}"
        end
        # The Stimulus copy is generated from I18n.t(namespace).to_json.
        # Check actual runtime keys, not a fallback or boolean normalization.
        copy = JSON.parse(I18n.t("ui.#{scope}", locale: locale, raise: true).to_json)
        required = scope == "ai_context_studio" ? %w[on off] : %w[no]
        required.each do |key|
          assert_equal values.fetch(key), copy.fetch(key), "#{scope}.#{locale}.#{key}"
        end
        [locale, values]
      end
      reference = dictionaries.fetch("en")
      dictionaries.each do |locale, values|
        assert_equal reference.keys.sort, values.keys.sort, "#{scope}.#{locale}"
        reference.each do |key, value|
          assert_equal placeholders(value), placeholders(values.fetch(key)), "#{scope}.#{locale}.#{key} interpolation"
        end
      end
    end
  end

  test "canonical composer literal icons are registered and use the shared SVG primitive" do
    source = File.read(ROOT.join("app/views/layouts/_new_message_form.html.erb"))
    names = source.scan(/\bsd_icon\s*(?:\(\s*)?["']([^"']+)["']/).flatten.uniq
    assert names.any?, "Expected existing composer icon calls"
    assert_empty names - SignalDeckHelper::ICONS.keys
    assert_no_match(/<svg\b/i, source, "Register functional icons through sd_icon instead")
  end

  test "C1 CSS cannot increase historical raw colors or add transition all" do
    assert_equal 1, CSS_BASELINE.fetch("version")
    CSS_BASELINE.fetch("files").each do |path, historical|
      source = strip_comments(File.read(ROOT.join(path)))
      excess = raw_color_counts(source).filter_map do |literal, count|
        "#{literal}: #{count} > #{historical.fetch(literal, 0)}" if count > historical.fetch(literal, 0)
      end
      assert_empty excess, "#{path}: use existing semantic tokens; do not expand historical literals"
      assert_no_match(/\btransition\s*:\s*all\b/i, source, path)
      assert_match(/@media\s*\(\s*prefers-reduced-motion\s*:\s*reduce\s*\)/i, source, path)
    end
  end

  test "source guard detects new and repeated raw literals without counting comments" do
    sample = strip_comments("/* #111 */\n// rgb(1 1 1)\n.a { color: #FFF; background: rgb(3 6 15 / .72); }\n.b { color:#fff; }")
    assert_equal({"#fff" => 2, "rgb(3 6 15 / .72)" => 1}, raw_color_counts(sample))
    assert_equal ["%{count}", "{id}"], placeholders("M{id} · %{count}")
  end

  test "Knowledge uses the shared application confirmation instead of browser popups" do
    source = File.read(ROOT.join("app/javascript/controllers/ai_knowledge_manager_controller.js"))
    assert_no_match(/\b(?:window\.)?(?:alert|confirm|prompt)\s*\(/, source)
    assert_match(/requestConfirmation/, source)
    partial = File.read(ROOT.join("app/views/layouts/_confirmation_dialog.html.erb"))
    assert_match(/aria-labelledby/, partial)
    assert_match(/aria-describedby/, partial)
  end

  test "application source cannot call native browser popup APIs or use legacy confirmation attributes" do
    js = Dir.glob(ROOT.join("app/javascript/**/*.js").to_s)
    templates = Dir.glob(ROOT.join("app/views/**/*.{erb,html,haml,slim}").to_s)
    violations = (js + templates).flat_map do |path|
      File.readlines(path).each_with_index.filter_map do |line, index|
        direct = line.match?(/\b(?:alert|confirm|prompt)\s*\(/) ||
          line.match?(/\b(?:window|globalThis|self)\s*\[\s*["'](?:alert|confirm|prompt)["']\s*\]/)
        legacy = line.match?(/\bdata-confirm\s*=/)
        "#{path.delete_prefix(ROOT.to_s + '/')}:#{index + 1}" if direct || legacy
      end
    end
    assert_empty violations, "Use the shared Signal Deck confirmation or existing error surface"
    entry = File.read(ROOT.join("app/javascript/application.js"))
    assert_match(/Turbo\.config\.forms\.confirm\s*=\s*message\s*=>\s*requestConfirmation/, entry)
  end

  test "V2.2 visual reference catalog and mandatory preflight stay available" do
    root = ROOT.join("docs/design/references/v2.2")
    names = %w[01-context-scope.png 02-plan-cards.png 03-instruction-editor.png 04-message-settings.png 05-room-settings.png 06-plan-safety.png]
    index = File.read(root.join("README.md"))
    names.each do |name|
      assert_includes index, name
      assert_equal "\x89PNG\r\n\x1a\n".b, File.binread(root.join(name), 8)
    end
    assert_includes File.read(ROOT.join("AGENTS.md")), "UI00"
    assert_includes File.read(ROOT.join("docs/release_control/EXECUTION.md")), "UI00"
    partial = File.read(ROOT.join("app/views/layouts/_ai_knowledge_manager.html.erb"))
    assert_includes partial, "data-knowledge-icon"
    assert_includes partial, "sd_icon(icon"
  end

  private

  def placeholders(value)
    value.scan(/%?\{[A-Za-z_]\w*\}/).sort
  end

  def strip_comments(source)
    source.gsub(%r{/\*.*?\*/}m, "").gsub(%r{//[^\n]*}, "")
  end

  def raw_color_counts(source)
    source.scan(/#[0-9a-fA-F]{3,8}\b|\b(?:rgba?|hsla?)\([^()]*\)/)
      .map { |literal| literal.downcase.strip.gsub(/\s+/, " ") }.tally
  end
end
