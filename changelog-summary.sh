#!/usr/bin/env bash
#
# changelog-summary.sh — Résume les release notes GitHub entre deux versions.
#
# Extrait les GitHub Releases d'un dépôt comprises entre deux tags, concatène
# leurs notes en Markdown, puis les envoie à `omp` (mode print) pour produire
# un résumé structuré. S'appuie sur `gh`, `jq` et `omp`.

set -euo pipefail

# --- §1. Vérification des dépendances ---------------------------------------
for tool in gh jq omp; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "erreur: '$tool' introuvable dans le PATH" >&2
    exit 127
  fi
done

# --- §2. Valeurs par défaut + usage -----------------------------------------
LANG_OUT="français"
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
  <repo>   owner/repo ou URL GitHub complète
  <from>   tag de version (borne)
  <to>     tag de version (borne)
Options:
  --lang <langue>      Langue du résumé (défaut: français)
  --model <id>         Modèle omp à utiliser (défaut: modèle omp par défaut)
  --limit <n>          Nombre max de releases listées (défaut: 1000)
  -o, --output <file>  Écrire le résumé dans un fichier (défaut: stdout)
  --notes-only         Afficher les notes brutes concaténées sans appeler omp
  --inclusive          Inclure aussi la borne la plus ancienne
  --no-prereleases     Exclure les prereleases (incluses par défaut)
  --open               Ouvrir le résultat dans l'app markdown par défaut (xdg-open)
  -h, --help           Afficher cette aide
EOF
}

# --- §3. Parsing des arguments ----------------------------------------------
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
    -*)              echo "erreur: option inconnue '$1'" >&2; usage >&2; exit 2 ;;
    *)               POS+=("$1"); shift ;;
  esac
done

if [[ ${#POS[@]} -gt 3 ]]; then
  echo "erreur: trop d'arguments positionnels (attendu au plus: <repo> <from> <to>)" >&2
  usage >&2
  exit 2
fi

REPO="${POS[0]:-}"
FROM="${POS[1]:-}"
TO="${POS[2]:-}"

# Demander interactivement tout argument positionnel manquant.
prompt_into() {
  # $1 = nom de la variable à remplir ; $2 = libellé affiché.
  local __var="$1" __label="$2" __ans
  printf 'changelog-summary — %s: ' "$__label" >&2
  if ! IFS= read -r __ans; then
    echo >&2
    echo "erreur: argument '$__label' manquant (aucune saisie interactive disponible)" >&2
    exit 2
  fi
  __ans="${__ans#"${__ans%%[![:space:]]*}"}"
  __ans="${__ans%"${__ans##*[![:space:]]}"}"
  if [[ -z "$__ans" ]]; then
    echo "erreur: l'argument '$__label' ne peut pas être vide" >&2
    exit 2
  fi
  printf -v "$__var" '%s' "$__ans"
}

if [[ -z "$REPO" ]]; then prompt_into REPO "dépôt (owner/repo ou URL GitHub)"; fi
if [[ -z "$FROM" ]]; then prompt_into FROM "version de départ (from)"; fi
if [[ -z "$TO" ]];   then prompt_into TO   "version d'arrivée (to)"; fi

# Rejeter FROM == TO (après normalisation du préfixe v/V).
norm() { sed 's/^[vV]//' <<<"$1"; }
if [[ "$(norm "$FROM")" == "$(norm "$TO")" ]]; then
  echo "erreur: les deux versions sont identiques" >&2
  exit 1
fi

# --- §4. Lister les releases (métadonnées) ----------------------------------
list=$(gh release list --repo "$REPO" --limit "$LIMIT" \
  --json tagName,name,publishedAt,isDraft,isPrerelease) \
  || { echo "erreur: impossible de lister les releases de $REPO" >&2; exit 1; }

filtered=$(jq --argjson pre "$INCLUDE_PRE" \
  'map(select(.isDraft == false)) | if $pre then . else map(select(.isPrerelease == false)) end' \
  <<<"$list")

if [[ "$(jq 'length' <<<"$filtered")" -eq 0 ]]; then
  echo "erreur: aucune release publiée trouvée pour $REPO" >&2
  exit 1
fi

# --- §5. Résoudre les index des deux bornes ---------------------------------
idx_from=$(jq --arg t "$FROM" \
  'def norm: sub("^[vV]";""); map(.tagName|norm) | index($t|norm)' <<<"$filtered")
idx_to=$(jq --arg t "$TO" \
  'def norm: sub("^[vV]";""); map(.tagName|norm) | index($t|norm)' <<<"$filtered")

report_unknown() {
  local ver="$1"
  echo "erreur: version '$ver' introuvable parmi les releases." >&2
  echo "Tags disponibles (15 plus récents):" >&2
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

# Borne récente (index bas) toujours incluse ; borne ancienne (index haut)
# exclue par défaut, incluse avec --inclusive.
if $INCLUSIVE; then
  end=$((hi + 1))
else
  end="$hi"
fi

mapfile -t TAGS < <(jq -r --argjson lo "$lo" --argjson end "$end" \
  '.[$lo:$end][].tagName' <<<"$filtered")

if [[ ${#TAGS[@]} -eq 0 ]]; then
  echo "erreur: aucune release entre $FROM et $TO" >&2
  exit 1
fi

# --- §6. Récupérer le corps de chaque release et concaténer -----------------
notes="# Release notes: ${REPO} (${TO} ← ${FROM})"$'\n'
for tag in "${TAGS[@]}"; do
  data=$(gh release view "$tag" --repo "$REPO" --json tagName,name,publishedAt,body)
  name=$(jq -r '.name // .tagName' <<<"$data")
  date=$(jq -r '.publishedAt[0:10]' <<<"$data")
  body=$(jq -r '.body // ""' <<<"$data")
  notes+=$'\n'"## ${name} — ${tag} (${date})"$'\n'
  if [[ -z "${body//[$'\t\r\n ']/}" ]]; then
    notes+=$'\n'"_(pas de notes de version)_"$'\n'
  else
    notes+=$'\n'"${body}"$'\n'
  fi
done

# --- §7. Sortie brute (--notes-only) ou résumé omp --------------------------
open_in_default_app() {
  # $1 = chemin du fichier markdown à ouvrir via l'app par défaut du système.
  if ! command -v xdg-open >/dev/null 2>&1; then
    echo "erreur: 'xdg-open' introuvable — impossible d'ouvrir le markdown" >&2
    exit 127
  fi
  echo "ouverture de '$1' dans l'application markdown par défaut…" >&2
  xdg-open "$1" >/dev/null 2>&1 &
}

emit() {
  # $1 = contenu. Écrit dans $OUTPUT si défini, sinon stdout ; avec --open,
  # écrit dans un fichier .md (temporaire si pas de -o) et l'ouvre.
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

prompt="Tu es un rédacteur technique. Voici les notes de version (release notes) d'un projet GitHub, en Markdown, couvrant plusieurs versions. Rédige un résumé clair et structuré en ${LANG_OUT} des changements: regroupe par thème (Nouveautés, Améliorations, Corrections de bugs, Changements incompatibles/breaking), mets en avant les changements notables, reste concis, et n'invente rien qui ne figure pas dans les notes."

notesfile=$(mktemp)
trap 'rm -f "$notesfile"' EXIT
printf '%s' "$notes" >"$notesfile"

omp_args=(-p "@${notesfile}" "$prompt" --no-session --no-tools --no-lsp)
[[ -n "$MODEL" ]] && omp_args+=(--model "$MODEL")

summary=$(omp "${omp_args[@]}")
emit "$summary"
