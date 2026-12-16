#!/usr/bin/env bash
set -euo pipefail

json=$1
target=$2
findings=$(mktemp)
report=trivy-report.txt

jq '[.Results[]? | .Target as $t |
      (.Vulnerabilities[]? | {type: "vuln", sev: .Severity, id: .VulnerabilityID,
        what: "\(.PkgName) \(.InstalledVersion) -> \(.FixedVersion)",
        title: (.Title // ""), url: (.PrimaryURL // ""), target: $t}),
      (.Secrets[]? | {type: "secret", sev: .Severity, id: .RuleID,
        what: "line \(.StartLine)", title: (.Title // ""), url: "", target: $t}),
      (.Misconfigurations[]? | select(.Status == "FAIL") | {type: "misconfig", sev: .Severity, id: .ID,
        what: (.Message // ""), title: (.Title // ""), url: (.PrimaryURL // ""), target: $t})
    ]' "$json" > "$findings"

if [ "$(jq 'length' "$findings")" -eq 0 ]; then
  echo "Trivy found nothing, nothing to send."
  exit 0
fi

count()   { jq --arg s "$1" '[.[] | select(.sev == $s)] | length' "$findings"; }
count_t() { jq --arg t "$1" '[.[] | select(.type == $t)] | length' "$findings"; }

{
  echo "Trivy scan: $target"
  echo "Commit: $GITHUB_SHA"
  for type in vuln secret misconfig; do
    case $type in
      vuln) header="Vulnerabilities" ;;
      secret) header="Secrets" ;;
      misconfig) header="Misconfigurations" ;;
    esac
    [ "$(count_t "$type")" -eq 0 ] && continue
    printf '\n== %s ==\n\n' "$header"
    jq -r --arg t "$type" '.[] | select(.type == $t)
      | "\(.sev)\t\(.id)\t\(.what)\t\(.target)\n\t\(.title)"
        + (if .url != "" then "\n\t\(.url)" else "" end) + "\n"' "$findings"
  done
} > "$report"
cat "$report"

if [ -z "${TELEGRAM_BOT_TOKEN:-}" ] || [ -z "${TELEGRAM_CHAT_ID:-}" ]; then
  echo "::warning::TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID is not set, skipping notification."
  exit 0
fi

caption=$(printf 'Trivy: %s\nCRITICAL: %s · HIGH: %s · MEDIUM: %s\nVulnerabilities: %s · Secrets: %s · Misconfigurations: %s\nCommit: %s\nRun: %s' \
  "$target" "$(count CRITICAL)" "$(count HIGH)" "$(count MEDIUM)" \
  "$(count_t vuln)" "$(count_t secret)" "$(count_t misconfig)" \
  "${GITHUB_SHA::7}" "$RUN_URL")

curl -sS --fail-with-body -o /dev/null \
  --form-string "chat_id=$TELEGRAM_CHAT_ID" \
  --form-string "caption=$caption" \
  -F "document=@$report" \
  "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendDocument"
