#!/usr/bin/env bash
# Headless QA pass. Never launches or kills Orc. Exit 1 when any check fails.
#   script/qa.sh                 everything
#   QA_SKIP_SWIFT=1 script/qa.sh skip ./script/test.sh (slow)
# Result: ~/Library/Application Support/OrcPM/QA/runs/<ISO>.json + a line in QA/log.jsonl. See docs/qa.md.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec node script/lib/qa.mjs "$@"
