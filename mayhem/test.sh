#!/usr/bin/env bash
#
# mayhem/test.sh — known-answer checks of FreeSurfer's readers/writers, using the normal-flags build
# from mayhem/build.sh (mayhem/build-test): decode committed fixtures (mayhem/testdata) and compare the
# decoded values with golden ones, and round-trip a volume through mri_convert (MGH -> NIfTI -> MGZ,
# type change, downsampling). Upstream's own test suite needs its git-annex test data, which is not in
# the repository.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
cd "$SRC"
# chklc()'s own licence bypass (utils/chklc.cpp): the image has no FreeSurfer licence file.
export SURFER_SIDEDOOR=1

emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

TB="$SRC/mayhem/build-test"
PROBE="$TB/fs_selftest"
CONV="$TB/mri_convert/mri_convert"
TD="$SRC/mayhem/testdata"
for b in "$PROBE" "$CONV"; do
  [ -x "$b" ] || { echo "missing $b — run mayhem/build.sh first" >&2; emit_ctrf fs-known-answer 0 1; exit 1; }
done
W="$(mktemp -d "${TMPDIR:-/tmp}/fstest.XXXXXX")"
trap 'rm -rf "$W"' EXIT

passed=0; failed=0
check() {  # <name> <expected> <command...>
  local name="$1" want="$2"; shift 2
  local got; got="$("$@" 2>/dev/null | tail -n 1)"
  if [ "$got" = "$want" ]; then echo "PASS $name"; passed=$((passed+1))
  else echo "FAIL $name: got '$got' want '$want'"; failed=$((failed+1)); fi
}

check mgh-read   "vol 4 3 2 1 type=0 sum=276.0 v0=0.0 vlast=23.0" "$PROBE" vol "$TD/vol.mgh"
"$CONV" "$TD/vol.mgh" "$W/vol.nii" >/dev/null 2>&1
check nii-roundtrip "vol 4 3 2 1 type=0 sum=276.0 v0=0.0 vlast=23.0" "$PROBE" vol "$W/vol.nii"
"$CONV" "$W/vol.nii" "$W/vol.mgz" >/dev/null 2>&1
check mgz-roundtrip "vol 4 3 2 1 type=0 sum=276.0 v0=0.0 vlast=23.0" "$PROBE" vol "$W/vol.mgz"
"$CONV" -odt float "$TD/vol.mgh" "$W/volf.mgh" >/dev/null 2>&1
check odt-float  "vol 4 3 2 1 type=3 sum=276.0 v0=0.0 vlast=23.0" "$PROBE" vol "$W/volf.mgh"
"$CONV" -ds 2 1 1 "$TD/vol.mgh" "$W/vds.mgh" >/dev/null 2>&1
check downsample "vol 2 3 2 1 type=0 sum=144.0 v0=1.0 vlast=23.0" "$PROBE" vol "$W/vds.mgh"
check label-read "label 3 1.00 2.00 3.00" "$PROBE" label "$TD/test.label"
check lta-read   "lta 2.000 0.000 0.000 1.500" "$PROBE" lta "$TD/test.lta"

emit_ctrf fs-known-answer "$passed" "$failed"
