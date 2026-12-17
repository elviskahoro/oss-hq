#!/usr/bin/env bash
# Tests verdict_ok/has_findings extracted from rwx-package.yml. Run from anywhere.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT; cd "$tmp"
sed -n '/# >>> verdict helpers/,/# <<< verdict helpers/p' "$here/rwx-package.yml" | sed 's/^      //' > helpers.sh
# shellcheck disable=SC1091
source helpers.sh
fail=0
check() { # name expected(0|1) content
  printf '%b' "$3" > roborev-output.txt
  if verdict_ok; then got=0; else got=1; fi
  [ "$got" = "$2" ] || { echo "FAIL: $1 (got $got, want $2)"; fail=1; }
}
check passed 0 '## roborev: Review Passed (`abc`)\n\nNo issues found.\n'
check clean-prose-fail 1 '## roborev: Review Complete (`abc`)\n\n**No security vulnerabilities found.**\n'
check labelled-finding 0 '## roborev: Review Complete (`abc`)\n\n- High — token leak in a.py:3\n'
check bold-finding 0 '## roborev: Review Complete (`abc`)\n\n* **Medium**: missing check\n'
check dsml 1 '<｜DSML｜tool_calls>\n## roborev: Review Complete\n- High — x\n'
check no-header 1 'hello\n'
exit "$fail"
