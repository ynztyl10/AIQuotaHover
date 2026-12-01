#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
manifest="$(mktemp "${TMPDIR:-/tmp}/aiquota-test-sources.XXXXXX")"
trap 'rm -f "$manifest"' EXIT
python3 Scripts/source_manifest.py > "$manifest"
python3 -m unittest discover -s Tests -p '*Tests.py'
args=(--build-system native --disable-xctest --enable-code-coverage)
if [[ -n "${SWIFT_TEST_SCRATCH_PATH:-}" ]]; then args+=(--scratch-path "$SWIFT_TEST_SCRATCH_PATH"); fi
if [[ -n "${SWIFT_TEST_SDK:-}" ]]; then args+=(--sdk "$SWIFT_TEST_SDK"); fi
if [[ -n "${SWIFT_TEST_FRAMEWORKS:-}" ]]; then
    args+=(-Xswiftc "-F$SWIFT_TEST_FRAMEWORKS" -Xlinker "-F$SWIFT_TEST_FRAMEWORKS" -Xlinker -rpath -Xlinker "$SWIFT_TEST_FRAMEWORKS")
fi
swift test "${args[@]}"
python3 Scripts/source_manifest.py --check "$manifest"
report="$(swift test "${args[@]}" --show-codecov-path)"
python3 Scripts/coverage_report.py "$report"
python3 Scripts/source_manifest.py --check "$manifest"
