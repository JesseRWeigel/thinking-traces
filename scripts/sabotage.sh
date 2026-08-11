#!/usr/bin/env bash
# Sabotage suite.
#
# For each core computation: break it in a COPY of the tree, then prove three
# separate things in order.
#
#   (a) the patch APPLIED          the file on disk actually changed
#   (b) it CHANGED the output      the artefact regenerated from the sabotaged
#                                  code differs from the committed one
#   (c) a check CAUGHT it          the named detector exits nonzero
#
# A sabotage that fails (a) or (b) is a no-op, and this script reports it as a
# no-op and fails rather than crediting the detector. That failure mode is the
# reason this file exists: an attack that changed nothing produces a confident
# write up saying the verify has a gap, and the gap is in the attack.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

banner() { printf '\n--- %s\n' "$1"; }

# run_sabotage <name> <target-file> <python-patch-expr> <artifact> <expect-regex> <detector...>
#
#   artifact      "summary" or "page"
#   expect-regex  a pattern the detector's output must contain. Requiring the
#                 SPECIFIC check to fire, rather than merely requiring a nonzero
#                 exit, stops an attack being credited to a detector that failed
#                 for an unrelated reason.
#
# Set USE_FIXTURE=1 before the call to install the synthetic replicate fixture into
# the copy first. That is needed for attacks on the noise floor, whose code path
# returns early with no replicate file, which would make the patch a no-op.
run_sabotage() {
  local name="$1" target="$2" patch="$3" artifact="$4" expect="$5"
  shift 5
  local detector=("$@")
  local dir="$WORK/$name"
  local use_fixture="${USE_FIXTURE:-0}"
  local empty_replicate="${EMPTY_REPLICATE:-0}"

  banner "SABOTAGE $name"
  rm -rf "$dir"
  cp -a "$ROOT" "$dir"
  rm -rf "$dir/.git"

  # Baseline for the comparison in (b). Normally the committed artefact. With the
  # fixture installed the committed artefact is the wrong baseline, because the
  # fixture itself changes the output, so a fresh unpatched run with the fixture
  # in place becomes the baseline and the patch is isolated against that.
  local base_summary="$ROOT/results/summary.json"
  local base_page="$ROOT/docs/index.html"
  if [ "$use_fixture" = "1" ]; then
    mkdir -p "$dir/data/replicate"
    cp "$ROOT/tests/fixtures/replicate_synthetic.jsonl" "$dir/data/replicate/"
    ( cd "$dir" && THINKTRACE_SUMMARY="$dir/base.json" \
        PYTHONPATH=src python3 -m thinktrace.analyze >/dev/null 2>&1 )
    if [ ! -f "$dir/base.json" ]; then
      echo "  setup FAILED: could not build a fixture baseline"
      FAIL=$((FAIL + 1)); return
    fi
    if ! python3 -c "
import json,sys
f = json.load(open('$dir/base.json'))['noise_floor']
sys.exit(0 if f.get('measured') and f.get('synthetic_records', 0) > 0 else 1)
"; then
      echo "  setup FAILED: fixture did not make the floor path live, so an attack on it"
      echo "                would be a no-op and would prove nothing"
      FAIL=$((FAIL + 1)); return
    fi
    echo "  setup: fixture installed, floor path is live (measured=true, synthetic records seen)"
    base_summary="$dir/base.json"
    cp "$dir/base.json" "$dir/results/summary.json"
  fi

  # The mirror of the fixture case. One attack claims a measured floor with no evidence
  # behind it, and that can only be tested where there IS no evidence. Once a real
  # replicate run existed in the tree it was copied in here too, the honest code already
  # said measured=true, and forcing it true changed nothing: the attack scored as a no-op
  # and correctly proved nothing. Emptying the directory first restores what it tests.
  if [ "$empty_replicate" = "1" ]; then
    rm -rf "$dir/data/replicate"
    ( cd "$dir" && THINKTRACE_SUMMARY="$dir/base.json" \
        PYTHONPATH=src python3 -m thinktrace.analyze >/dev/null 2>&1 )
    if [ ! -f "$dir/base.json" ]; then
      echo "  setup FAILED: could not build an empty-replicate baseline"
      FAIL=$((FAIL + 1)); return
    fi
    if ! python3 -c "
import json,sys
f = json.load(open('$dir/base.json'))['noise_floor']
sys.exit(0 if not f.get('measured') else 1)
"; then
      echo "  setup FAILED: the baseline still claims a measured floor with the replicate"
      echo "                removed, so this attack would be a no-op and prove nothing"
      FAIL=$((FAIL + 1)); return
    fi
    echo "  setup: replicate removed, baseline is honestly unmeasured"
    base_summary="$dir/base.json"
    cp "$dir/base.json" "$dir/results/summary.json"
  fi

  # (a) prove the patch applied
  python3 - "$dir/$target" "$patch" <<'PY'
import sys, pathlib
path, expr = pathlib.Path(sys.argv[1]), sys.argv[2]
old, new = expr.split("||>>")
text = path.read_text(encoding="utf-8")
if old not in text:
    print(f"  ANCHOR NOT FOUND in {path.name}: {old[:70]!r}")
    sys.exit(3)
path.write_text(text.replace(old, new, 1), encoding="utf-8")
PY
  if [ $? -ne 0 ]; then
    echo "  (a) FAILED: patch anchor missing, the sabotage is a no-op"
    FAIL=$((FAIL + 1)); return
  fi
  if diff -q "$ROOT/$target" "$dir/$target" >/dev/null 2>&1; then
    echo "  (a) FAILED: $target is byte identical after patching, the sabotage is a no-op"
    FAIL=$((FAIL + 1)); return
  fi
  echo "  (a) patch applied: $target differs from the original"

  # (b) prove the measured output changed
  local changed=0
  if [ "$artifact" = "summary" ]; then
    ( cd "$dir" && THINKTRACE_SUMMARY="$dir/sabotaged.json" \
        PYTHONPATH=src python3 -m thinktrace.analyze >/dev/null 2>&1 )
    if [ ! -f "$dir/sabotaged.json" ]; then
      echo "  (b) sabotaged analysis produced no summary at all, which is itself a change"
      changed=1
    elif ! diff -q "$base_summary" "$dir/sabotaged.json" >/dev/null 2>&1; then
      changed=1
      echo "  (b) measured output changed: $(diff <(python3 -c '
import json,sys; print(json.dumps(json.load(open(sys.argv[1])),indent=1,sort_keys=True))
' "$base_summary") <(python3 -c '
import json,sys; print(json.dumps(json.load(open(sys.argv[1])),indent=1,sort_keys=True))
' "$dir/sabotaged.json") | grep -c '^[<>]') differing summary lines"
    fi
  else
    ( cd "$dir" && THINKTRACE_PAGE="$dir/sabotaged.html" \
        PYTHONPATH=src python3 -m thinktrace.site >/dev/null 2>&1 )
    if [ ! -f "$dir/sabotaged.html" ]; then
      echo "  (b) sabotaged builder produced no page at all, which is itself a change"
      changed=1
    elif ! diff -q "$base_page" "$dir/sabotaged.html" >/dev/null 2>&1; then
      changed=1
      echo "  (b) measured output changed: $(diff "$base_page" "$dir/sabotaged.html" | grep -c '^[<>]') differing page lines"
    fi
  fi
  if [ "$changed" -ne 1 ]; then
    echo "  (b) FAILED: the artefact is unchanged, so this attack proves nothing about the checks"
    FAIL=$((FAIL + 1)); return
  fi

  # Publish the sabotaged artefact over the committed one. This is the threat
  # being modelled: someone commits the broken code together with the numbers it
  # produced. Pointing a checker at the pristine artefact instead lets four of
  # these eight attacks through, which is how this step came to exist.
  if [ "$artifact" = "summary" ]; then
    cp "$dir/sabotaged.json" "$dir/results/summary.json"
  else
    cp "$dir/sabotaged.html" "$dir/docs/index.html"
  fi

  # (c) prove a check catches it
  ( cd "$dir" && PYTHONPATH=src "${detector[@]}" ) >"$WORK/$name.log" 2>&1
  local rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "  (c) FAILED: detector '${detector[*]}' still exits 0 on sabotaged code"
    sed -n '1,15p' "$WORK/$name.log" | sed 's/^/      /'
    FAIL=$((FAIL + 1)); return
  fi
  if ! grep -qE "$expect" "$WORK/$name.log"; then
    echo "  (c) FAILED: detector exited $rc but never mentioned '$expect', so it fired"
    echo "               for some other reason and this attack is not proven caught"
    grep -Ei 'mismatch|FAIL|AssertionError|PAGE ' "$WORK/$name.log" | head -5 | sed 's/^/      /'
    FAIL=$((FAIL + 1)); return
  fi
  echo "  (c) caught by '${detector[*]}' (exit $rc), on the expected check:"
  grep -E "$expect" "$WORK/$name.log" | head -2 | sed 's/^/      /'
  PASS=$((PASS + 1))
}

echo "sabotage suite, working in $WORK"

# 1. Grading: every numeric answer scored correct.
run_sabotage numeric-grader-always-true src/thinktrace/grade.py \
'def grade_numeric(item: dict, pred: str) -> bool:
    norm = normalize_text(pred)||>>def grade_numeric(item: dict, pred: str) -> bool:
    return True
    norm = normalize_text(pred)' \
  summary 'off correct: independent' node tools/independent_check.js

# 2. Usability: empty output counted as a graded response.
run_sabotage empty-output-counted-usable src/thinktrace/grade.py \
'    usable = bool(body) and bool(pred)||>>    usable = True' \
  summary 'empty_content_is_unusable' python3 -m unittest discover -s tests

# 3. Interval: Wilson collapsed to zero width, which makes every accuracy look exact.
run_sabotage wilson-zero-width src/thinktrace/stats.py \
'    p = k / n
    denom = 1.0 + z * z / n||>>    p = k / n
    return (p, p)
    denom = 1.0 + z * z / n' \
  summary 'interval_is_not_degenerate|hand_computed_value' python3 -m unittest discover -s tests

# 4. Paired statistic: sign of the effect flipped, so "hurts" reads as "helps".
run_sabotage paired-diff-sign-flip src/thinktrace/stats.py \
'    mean, sd = mean_sd(diffs)||>>    mean, sd = mean_sd(diffs)
    mean = -mean' \
  summary 'paired mean' node tools/independent_check.js

# 5. Cost: thinking tokens dropped from the token aggregate.
run_sabotage token-cost-undercount src/thinktrace/analyze.py \
'            "gen_tokens": rec.get("eval_count", 0),||>>            "gen_tokens": rec.get("prompt_eval_count", 0),' \
  summary 'gen_tokens_total' node tools/independent_check.js

# 6. Flag evidence: trace detection reads the wrong field, so a silently ignored
#    think flag would look like it took effect.
run_sabotage flag-evidence-wrong-field src/thinktrace/analyze.py \
'        if (rec.get("thinking") or "").strip():||>>        if (rec.get("content") or "").strip():' \
  summary 'trace-fraction|flag_effective' node tools/independent_check.js

# 7. Ground truth: one arithmetic answer shifted by one.
run_sabotage ground-truth-off-by-one src/thinktrace/items.py \
'                    "answer": str(value),||>>                    "answer": str(value + 1),' \
  summary 'committed_file_matches_the_generator' python3 -m unittest discover -s tests

# 8. Accuracy among usable responses computed over all attempts instead, which
#    erases the distinction between a wrong answer and no answer.
run_sabotage accuracy-usable-over-all-attempts src/thinktrace/analyze.py \
'                    "accuracy_usable": (k / usable) if usable else None,||>>                    "accuracy_usable": (k / n) if usable else None,' \
  summary 'accuracy_usable' node tools/independent_check.js

# 9. The answered-in-both-conditions comparison widened to include items that were
#    never answered, which is the confound this project exists to separate out.
run_sabotage paired-usable-includes-unanswered src/thinktrace/analyze.py \
'            both = [i for i in shared
                    if on_by_item[i]["usable"] and off_by_item[i]["usable"]]||>>            both = list(shared)' \
  summary 'paired_usable_only' node tools/independent_check.js

# 10. The budget-limited marker suppressed, so a cell whose accuracy fell because
#     responses never arrived would read as a cell where reasoning made it worse.
run_sabotage budget-limited-suppressed src/thinktrace/analyze.py \
'                "budget_limited": (on_trunc / by_cond["on"]["n"] >= 0.10
                                   and on_trunc > off_trunc),||>>                "budget_limited": False,' \
  summary 'budget_limited' node tools/independent_check.js

# 11. The self-disagreement floor read from the point estimate instead of the
#     interval's upper bound, which would let an effect the size of the noise pass.
#
#     Needs the fixture. With no replicate file the floor function returns early, so
#     this patch edits a line that never runs. An earlier version of this suite ran
#     it without the fixture, correctly reported it as a no-op, and correctly refused
#     to credit the detector. That is what the fixture is for: proving the detector
#     needs a replicate FILE, while measuring the real floor needs a GPU.
USE_FIXTURE=1
run_sabotage noise-floor-uses-point-estimate src/thinktrace/analyze.py \
'        worst = max(worst, hi)||>>        worst = max(worst, cell["grade_flip_rate"])' \
  summary 'floor upper bound' node tools/independent_check.js

# 12. The synthetic fixture published as if it were measurement. That is the one
#     risk the fixture itself introduces, so it gets its own attack: suppress the
#     marker count and require the provenance check to scream.
USE_FIXTURE=1
run_sabotage synthetic-fixture-published-as-data src/thinktrace/analyze.py \
'    synthetic = sum(1 for r in replicates if r.get("synthetic"))||>>    synthetic = 0' \
  summary 'synthetic_records' node tools/independent_check.js
USE_FIXTURE=0

# 13. A floor claimed as measured with nothing behind it, which is the false claim
#     the inverted guard exists to stop. Deliberately no fixture: the point is that
#     an empty replicate directory must not be able to yield a measured floor.
EMPTY_REPLICATE=1 run_sabotage floor-claimed-measured-with-no-data src/thinktrace/analyze.py \
'            "measured": False,
            "reason": (||>>            "measured": True,
            "reason": (' \
  summary 'measured matches the evidence' node tools/independent_check.js

# 14. Publication: the page built with the numbers blanked out.
run_sabotage page-numbers-blanked src/thinktrace/site.py \
'def pct(x: float) -> str:
    return f"{x * 100:.1f}%"||>>def pct(x: float) -> str:
    return "n/a"' \
  page 'PAGE .* accuracy' python3 tools/check_page.py

banner "sabotage summary"
echo "  $PASS proven attacks caught, $FAIL failed"
if [ "$FAIL" -ne 0 ]; then
  echo "SABOTAGE SUITE FAILED"
  exit 1
fi
echo "SABOTAGE SUITE PASSED"
