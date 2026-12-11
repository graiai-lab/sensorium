# ASR Transcript Normalization — Design Note

**Status:** IMPLEMENTED on `fix/asr-transcript-normalization` (commits
`64c7d84` → `cc091be`). Captures the decision + rationale for changing the
conversation fusion output path.

**Implementation (as built):** `FusionToken` (`text` + normalized `key`),
`tokenize()`, `tokenKey()` (lowercase + trim *edge* punctuation, keep internal
so `3.2` stays one token). Token-preserving `fuseDrugsTokens`,
`fuseStructuralSingleTokens`/`fuseStructuralTokens`, and `fuseAllTokens` mirror
the string functions but align/match on keys and emit original tokens.
`fuseAllText` is the display wrapper; `ConversationAsrService` now calls it.
The string `fuseAll` stays as the Python-parity reference.

**Validation:** a golden test asserts `normalize(fuseAllText(...)) ==
fuseAll(...)` on all 9 chunk fixtures (identical fusion decisions, only
formatting preserved). Replayed all 41 real demo chunks
(`fusion_debug/repro_chunks.tsv`): 41/41 parity with current `fuseAll`, 41/41
formatting recovered. The 4 chunks whose stored `final_fused` column differed
were stale (pre-v4-drug-fix) — current `fuseAll` already corrects them. The
`TSH ... 3.2` case now renders `And your TSH was 3.2, so that dose looks fine.`
instead of `and your tsh was 3 2 so that dose looks fine`. Full suite 260 pass.

## Problem

The conversation ASR fusion (`lib/services/asr/fusion/transcript_fusion.dart`)
runs `normalize()` on all three model outputs and **returns the normalized text
as the displayed clinical transcript**. `normalize()` is a WER-style normalizer:

```dart
text.toLowerCase().replaceAll(RegExp(r"[^\w\s'\-]"), ' ')...
```

It lowercases and turns every non-word character into a space. Effect on real
clinical content (measured):

| spoken / Parakeet output | displayed transcript |
|---|---|
| `TSH was 3.2` | `tsh was 3 2` |
| `blood pressure 152/94` | `blood pressure 152 94` |
| `recheck at 10:30` | `recheck at 10 30` |
| `A1C was 6.2%` | `a1c was 6 2` |
| `38.3 degrees Celsius. Okay,` | `38 3 degrees celsius okay` |

Parakeet already emits **written-form** numbers (its raw benchmark hypotheses
contain `38.3`, `6.2%`, `100.1`, proper casing and periods — Parakeet does ITN
internally). We are **destroying** that correct output before display. The
clinician then sees `3 2`, and downstream Gemma has to *guess* the decimal.

**Clinical-safety impact:** a lab value shown as `3 2` (ambiguous: 3.2? 32?) is
dangerous, and relying on Gemma to reconstruct it is exactly the failure we do
not want to depend on.

### Relationship to the GPU number-corruption bug
Separate issue. The GPU digit-duplication bug (`152 → 1520`, see
`fusion_debug/gpu_number_corruption_evidence/FINDINGS.md` and the CPU-default
fix) *adds* digits and is GPU-backend-specific. Normalization *strips* the
decimal point. Both produce wrong numbers in the note, via different mechanisms;
this note is only about normalization.

## The mode distinction (root of the fix)

Dictation and conversation need **opposite** punctuation philosophies:

- **Dictation** (MedASR + `MedasrPostProcessor`): the clinician *speaks*
  punctuation (`{period}`, `{comma}`). The post-processor turns spoken tokens
  into punctuation, **strips the model's auto-appended punctuation**, preserves
  mid-string decimals ("5.5 mg") and abbreviations. **This is correct as-is —
  leave it.**
- **Conversation** (fusion): a natural dialogue — **nobody speaks
  punctuation**. The ASR's automatic punctuation, casing, and written-form
  numbers are the *only* thing making the transcript readable and unambiguous.
  We should **keep** them, not strip them.

So the WER-style stripping is appropriate for evaluation and for dictation's
verbal-control model, but is wrong for the conversation transcript.

## Principle (industry-standard, not bespoke)

**Normalize for matching/eval only; display the model's rich output.** This is
the established ASR-pipeline separation:

- OpenAI's Whisper text normalizer is explicitly a WER-scoring tool ("penalize
  only actual word mistranscriptions, not formatting/punctuation"), not a
  display transform. See "What is lost in Normalization?" (arXiv 2409.02449).
- Written-form number rendering is **Inverse Text Normalization (ITN)** — a
  named, standard step. NVIDIA **NeMo** (Parakeet's own framework) ships a
  production ITN library (NVIDIA/NeMo-text-processing; arXiv 2104.05055;
  Thutmose Tagger arXiv 2208.00064). Parakeet already applies ITN, so we mainly
  need to stop undoing it.

## Proposed design

Treat normalization as a **per-token comparison key, not a destructive rewrite**
— the same idea as case-insensitive search (compare on a simplified key, keep
and show the original).

- Tokenize Parakeet's **original** text; keep each token as-is (`3.2`, `152/94`,
  `Celsius.`, capitals).
- Attach a normalized **key** per token (lowercase, strip edge punctuation) used
  *only* inside `alignWords` and the drug/negation/numeric matching.
- Assemble the conversation transcript from the **original Parakeet tokens**,
  substituting only the tokens fusion corrects (drug words from MedASR) and
  inserting the tokens it adds (numeric/negation from the structural
  corrector: paraformer/MedASR when written, Qwen3-ASR since 2026-12-10).

Benefits over "normalize → fuse → restore":
- No restore step (formatting is never thrown away).
- Numbers stay whole (`3.2` is one token, key `3.2`/`32`) — this is *better* for
  the numeric-insert fusion than today's split into `3` `2`.
- Fusion decision logic is unchanged in spirit (still matches on normalized
  keys); only the carrier changes from normalized-string to token-with-key.

`normalize()` itself is retained — for WER eval and as the per-token key source.

## Scope / implementation

`alignWords`, `fuseDrugs`, `fuseStructural`, and `fuseAll` currently take
normalized **strings**. They must operate on token lists carrying
`(original, key)` and emit original tokens. This is a moderate refactor of the
fusion core.

**Must re-run before merge:** the fusion test suite (drug + negation + numeric
recovery) and the byte-parity checks against the Python R&D, to confirm recovery
behavior is unchanged. Dictation (`MedasrPostProcessor`) is untouched.

## Open decisions
- Casing in the conversation transcript: preserve Parakeet's (recommended, near
  free) vs lowercase. User: low priority either way.
- Which inter-token punctuation to treat as part of a token vs a boundary
  (`.` `/` `:` `%` between digits, hyphens, parentheses).
