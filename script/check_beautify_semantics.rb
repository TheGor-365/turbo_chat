# frozen_string_literal: true
# Offline literal preservation checker, not a semantic judge or provider client.
require "json"

path = File.expand_path("../docs/qa/beautify_semantic_vectors_v1.json", __dir__)
suite = JSON.parse(File.read(path, encoding: "UTF-8"))
abort "Unsupported suite version" unless suite.fetch("version") == 1
cases = suite.fetch("cases")
abort "Empty suite" if cases.empty?
ids = cases.map { |item| item.fetch("id") }
abort "Duplicate case ID" unless ids.uniq == ids

def missing_literals(item, candidate)
  item.fetch("literals").reject { |literal| candidate.include?(literal) }
end

def validate!(item)
  %w[id preset language tone draft reference negative reference_origin negative_origin negative_review].each do |key|
    value = item.fetch(key)
    abort "Invalid #{key}" unless value.is_a?(String) && !value.strip.empty?
  end
  %w[literals checks negative_missing].each do |key|
    values = item.fetch(key)
    abort "Invalid #{key}" unless values.is_a?(Array) &&
      values.all? { |v| v.is_a?(String) && !v.strip.empty? } &&
      values.uniq == values
  end
  abort "Missing human rubric" if item.fetch("checks").empty?
  abort "Literal not in draft" unless missing_literals(item, item.fetch("draft")).empty?
  abort "Reference lacks literal" unless missing_literals(item, item.fetch("reference")).empty?
  abort "Counterexample expectation mismatch" unless
    missing_literals(item, item.fetch("negative")) == item.fetch("negative_missing")
end

cases.each { |item| validate!(item) }

case ARGV
when ["--self-test"]
  cases.each do |item|
    negative = missing_literals(item, item.fetch("negative"))
    puts "#{item.fetch('id')}: reference LITERAL PASS; counterexample #{negative.empty? ? 'LITERAL PASS (human FAIL)' : 'LITERAL FAIL'}"
  end
  puts "SELF-TEST PASS: #{cases.size} synthetic cases, zero provider calls"
  puts "LIVE SEMANTIC ACCEPTANCE: NOT EVALUATED"
else
  abort "Usage: ruby script/check_beautify_semantics.rb --self-test OR <case-id> < candidate.txt" unless ARGV.size == 1
  item = cases.find { |entry| entry.fetch("id") == ARGV.first }
  abort "Unknown case ID" unless item
  candidate = STDIN.read
  abort "Empty or invalid candidate" if candidate.strip.empty? || !candidate.valid_encoding?
  missing = missing_literals(item, candidate)
  puts "Case: #{item.fetch('id')}"
  puts "Literal checks: #{missing.empty? ? 'PASS' : 'FAIL'}"
  missing.each { |literal| puts "Missing literal: #{literal}" }
  puts "Human review REQUIRED (including facts, agency and commitments):"
  item.fetch("checks").each { |check| puts "- #{check}" }
  puts "SEMANTIC ACCEPTANCE: NOT EVALUATED"
  exit(missing.empty? ? 0 : 1)
end
