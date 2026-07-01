#!/usr/bin/env bash
#
# changelog-summary.sh — Summarize GitHub release notes between two versions.
#
# Extracts a repo's GitHub Releases between two tags, concatenates their
# notes in Markdown, then sends them to `omp` (print mode) to produce a
# structured summary. Relies on `gh`, `jq`, and `omp`.

set -euo pipefail

# --- §1. Dependency check ----------------------------------------------------
for tool in gh jq omp; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: '$tool' not found in PATH" >&2
    exit 127
  fi
done

# --- §2. Defaults + usage ----------------------------------------------------
LANG_OUT="english"
MODEL=""
LIMIT=1000
OUTPUT=""
NOTES_ONLY=false
INCLUSIVE=false
INCLUDE_PRE=true
OPEN=false

usage() {
  cat <<'EOF'
Usage: changelog-summary.sh [options] <repo> <from> <to>
  <repo>   owner/repo or full GitHub URL
  <from>   version tag (bound)
  <to>     version tag (bound)
Options:
  --lang <language>    Summary language (default: english)
  --model <id>         omp model to use (default: omp's default model)
  --limit <n>          Max number of releases listed (default: 1000)
  -o, --output <file>  Write the summary to a file (default: stdout)
  --open               Open the result in the default markdown app (xdg-open)
  --notes-only         Print the concatenated raw notes without calling omp
  --inclusive          Also include the older bound
  --no-prereleases     Exclude prereleases (included by default)
  -h, --help           Show this help
EOF
}

# --- §3. Argument parsing -----------------------------------------------------
POS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --lang)          LANG_OUT="$2"; shift 2 ;;
    --model)         MODEL="$2"; shift 2 ;;
    --limit)         LIMIT="$2"; shift 2 ;;
    -o|--output)     OUTPUT="$2"; shift 2 ;;
    --notes-only)    NOTES_ONLY=true; shift ;;
    --inclusive)     INCLUSIVE=true; shift ;;
    --no-prereleases) INCLUDE_PRE=false; shift ;;
    --open)          OPEN=true; shift ;;
    -h|--help)       usage; exit 0 ;;
    --)              shift; while [[ $# -gt 0 ]]; do POS+=("$1"); shift; done ;;
    -*)              echo "error: unknown option '$1'" >&2; usage >&2; exit 2 ;;
    *)               POS+=("$1"); shift ;;
  esac
done

if [[ ${#POS[@]} -gt 3 ]]; then
  echo "error: too many positional arguments (expected at most: <repo> <from> <to>)" >&2
  usage >&2
  exit 2
fi

REPO="${POS[0]:-}"
FROM="${POS[1]:-}"
TO="${POS[2]:-}"

# Interactively prompt for any missing positional argument.
prompt_into() {
  # $1 = name of the variable to fill ; $2 = label shown to the user.
  local __var="$1" __label="$2" __ans
  printf 'changelog-summary — %s: ' "$__label" >&2
  if ! IFS= read -r __ans; then
    echo >&2
    echo "error: missing argument '$__label' (no interactive input available)" >&2
    exit 2
  fi
  __ans="${__ans#"${__ans%%[![:space:]]*}"}"
  __ans="${__ans%"${__ans##*[![:space:]]}"}"
  if [[ -z "$__ans" ]]; then
    echo "error: argument '$__label' cannot be empty" >&2
    exit 2
  fi
  printf -v "$__var" '%s' "$__ans"
}

if [[ -z "$REPO" ]]; then prompt_into REPO "repo (owner/repo or GitHub URL)"; fi
if [[ -z "$FROM" ]]; then prompt_into FROM "starting version (from)"; fi
if [[ -z "$TO" ]];   then prompt_into TO   "ending version (to)"; fi

# Reject FROM == TO (after normalizing the v/V prefix).
norm() { sed 's/^[vV]//' <<<"$1"; }
if [[ "$(norm "$FROM")" == "$(norm "$TO")" ]]; then
  echo "error: both versions are identical" >&2
  exit 1
fi

# --- §4. List releases (metadata) --------------------------------------------
list=$(gh release list --repo "$REPO" --limit "$LIMIT" \
  --json tagName,name,publishedAt,isDraft,isPrerelease) \
  || { echo "error: could not list releases for $REPO" >&2; exit 1; }

filtered=$(jq --argjson pre "$INCLUDE_PRE" \
  'map(select(.isDraft == false)) | if $pre then . else map(select(.isPrerelease == false)) end' \
  <<<"$list")

if [[ "$(jq 'length' <<<"$filtered")" -eq 0 ]]; then
  echo "error: no published release found for $REPO" >&2
  exit 1
fi

# --- §5. Resolve the two bound indexes ---------------------------------------
idx_from=$(jq --arg t "$FROM" \
  'def norm: sub("^[vV]";""); map(.tagName|norm) | index($t|norm)' <<<"$filtered")
idx_to=$(jq --arg t "$TO" \
  'def norm: sub("^[vV]";""); map(.tagName|norm) | index($t|norm)' <<<"$filtered")

report_unknown() {
  local ver="$1"
  echo "error: version '$ver' not found among releases." >&2
  echo "Available tags (15 most recent):" >&2
  jq -r '.[0:15][].tagName' <<<"$filtered" | sed 's/^/  /' >&2
  exit 1
}
[[ "$idx_from" == "null" ]] && report_unknown "$FROM"
[[ "$idx_to" == "null" ]] && report_unknown "$TO"

if [[ "$idx_from" -lt "$idx_to" ]]; then
  lo="$idx_from"; hi="$idx_to"
else
  lo="$idx_to"; hi="$idx_from"
fi

# Newer bound (low index) is always included ; older bound (high index) is
# excluded by default, included with --inclusive.
if $INCLUSIVE; then
  end=$((hi + 1))
else
  end="$hi"
fi

mapfile -t TAGS < <(jq -r --argjson lo "$lo" --argjson end "$end" \
  '.[$lo:$end][].tagName' <<<"$filtered")

if [[ ${#TAGS[@]} -eq 0 ]]; then
  echo "error: no release between $FROM and $TO" >&2
  exit 1
fi

# --- §6. Fetch each release body and concatenate -----------------------------
notes="# Release notes: ${REPO} (${TO} ← ${FROM})"$'\n'
for tag in "${TAGS[@]}"; do
  data=$(gh release view "$tag" --repo "$REPO" --json tagName,name,publishedAt,body)
  name=$(jq -r '.name // .tagName' <<<"$data")
  date=$(jq -r '.publishedAt[0:10]' <<<"$data")
  body=$(jq -r '.body // ""' <<<"$data")
  notes+=$'\n'"## ${name} — ${tag} (${date})"$'\n'
  if [[ -z "${body//[$'\t\r\n ']/}" ]]; then
    notes+=$'\n'"_(no release notes)_"$'\n'
  else
    notes+=$'\n'"${body}"$'\n'
  fi
done

# --- §7. Raw output (--notes-only) or omp summary ----------------------------
open_in_default_app() {
  # $1 = path to the markdown file to open via the system's default app.
  if ! command -v xdg-open >/dev/null 2>&1; then
    echo "error: 'xdg-open' not found — cannot open the markdown" >&2
    exit 127
  fi
  echo "opening '$1' in the default markdown application…" >&2
  xdg-open "$1" >/dev/null 2>&1 &
}

emit() {
  # $1 = content. Writes to $OUTPUT if set, else stdout ; with --open,
  # writes to a .md file (temporary if no -o) and opens it.
  local content="$1" target
  if [[ -n "$OUTPUT" ]]; then
    printf '%s\n' "$content" >"$OUTPUT"
    target="$OUTPUT"
  elif $OPEN; then
    target=$(mktemp --suffix=.md 2>/dev/null || mktemp)
    printf '%s\n' "$content" >"$target"
  else
    printf '%s\n' "$content"
    return 0
  fi
  if $OPEN; then
    open_in_default_app "$target"
  fi
}

if $NOTES_ONLY; then
  emit "$notes"
  exit 0
fi

prompt="You are a technical writer. Below are the release notes for a GitHub project, in Markdown, covering multiple versions. Write a clear, well-structured summary of the changes in ${LANG_OUT}: group by theme (New features, Improvements, Bug fixes, Breaking changes), highlight the notable changes, stay concise, and do not invent anything that isn't in the notes."

notesfile=$(mktemp)
trap 'rm -f "$notesfile"' EXIT
printf '%s' "$notes" >"$notesfile"

omp_args=(-p "@${notesfile}" "$prompt" --no-session --no-tools --no-lsp)
[[ -n "$MODEL" ]] && omp_args+=(--model "$MODEL")

summary=$(omp "${omp_args[@]}")
emit "$summary"
