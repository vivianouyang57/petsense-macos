#!/bin/bash
set -euo pipefail
project="$(cd -- "$(dirname -- "$0")/.." && pwd)"
test_build="$(mktemp -d "${TMPDIR:-/tmp}/petsense-tests.XXXXXX")"
cd "$project/desktop"
common=(PetCore.swift CompanionMemory.swift SpeechTurnGate.swift DesktopAffect.swift BundledPetRuntime.swift)
for check in CoreChecks AdaptiveReplyChecks GeminiCompanionChecks; do
  swiftc -swift-version 5 -parse-as-library -whole-module-optimization \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$test_build/modules" \
    "${common[@]}" GeminiCompanion.swift "$check.swift" -o "$test_build/$check"
  "$test_build/$check"
done
