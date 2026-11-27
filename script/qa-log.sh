#!/usr/bin/env bash
# Append one entry to the QA log: script/qa-log.sh <qa-run|fix|note> "<summary>" [files...]
# Log: ~/Library/Application Support/OrcPM/QA/log.jsonl (copy for the QA Log app in OrcPM/Data/qa-log/).
set -euo pipefail
exec node "$(dirname "${BASH_SOURCE[0]}")/lib/qa-log.mjs" "$@"
