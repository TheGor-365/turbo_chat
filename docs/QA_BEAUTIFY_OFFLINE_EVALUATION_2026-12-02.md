# Beautify offline semantic evaluation — B02.EVAL (2026-12-02)

Supplement to AI_SEMANTIC_EVALUATION_MATRIX_2026-11-15.md and
QA_SEMANTIC_DIALOGUE_AI_PIPELINE_2026-11-22.md, not a replacement for the
unified workspace contract.

## Evidence and purpose

B02.2/v1, B02.3/v2 and B02.4/v3 all returned usable transport receipts,
but none passed the complete semantic rubric. Revision 3 fixed quote
translation and diagnosis-only scope while regressing QA evidence and
request agency. More prompt tokens alone have not established reliability.
Do not infer model compliance from mocked responses or offline reference text.

The six vectors in qa/beautify_semantic_vectors_v1.json cover the existing
orders regression, independent staging evidence, literal quotation versus
commercial quote, reverse agency, and future B03 friendly/concise cases.
References and counterexamples are handwritten except the explicitly labeled
partial v3 screenshot transcription. They are not new provider responses.

## Offline use

From repository root (standalone Ruby standard library, no Rails boot):

```sh
ruby script/check_beautify_semantics.rb --self-test
ruby script/check_beautify_semantics.rb B02-orders < candidate.txt
```

The script validates corpus consistency and tests exact identifier preservation.
Candidate mode reads stdin locally, prints missing fixture literals and the
human rubric; it makes no network requests, DB writes, reservations or sends.
Exit zero means literal checks passed, never semantic acceptance. Cases with
no exact literals deliberately have no automatic semantic checks. Some
counterexamples pass all literal checks and are still human FAIL. The script
does not modify candidate text or act as a production output gate.

## Review protocol

For each actual candidate, record exact code SHA, preset/language/tone,
model, requested reasoning, prompt revision, input/output tokens, exact
settled cost (if known), per-rubric PASS/FAIL/PARTIAL with supporting excerpt,
and human edits required. A lost environment, changed actor, scope expansion,
invented price/approval/deadline or lost technical identifier is a hard FAIL.
No overall numeric quality score or acceptance based solely on lexical checks.
Use synthetic data only. No automatic paid benchmark, no retry, no Send.

Next: execute offline self-test and review independent vectors. Before
another live test choose a bounded hypothesis (e.g. compare one supported
reasoning setting or reorganize instructions) with explicit owner approval
and current budget/ACL checks. Hold model, fixture and other variables
constant where possible; do not treat one result as proof of reliability.
A broader release gate requires additional independent live cases; B03/B04/A01
remain gated until the next decision. Do not introduce automatic correction,
second model call, context enablement or a production gate in this slice.
