#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export FOLIO_QA_PORT=48763
export FOLIO_QA_PUBLIC=$(cat build/qa/public)
export FOLIO_QA_ARCH_PUBLIC=$(cat build/qa/arch-public)
for build in 13 14; do
  FOLIO_QA_BUILD=$build bash build.sh staging --dry-run >"build/qa/$build.log" 2>&1
  tail -1 "build/qa/$build.log"
done
