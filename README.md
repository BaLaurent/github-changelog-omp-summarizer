# changelog-summary

**Extract GitHub release notes between two versions and generate an AI-powered summary in your language.**

## Overview

`changelog-summary.sh` is a Bash script that:

1. **Extracts release notes** from all GitHub Releases between two version tags (inclusive/exclusive semantics)
2. **Concatenates** them in Markdown
3. **Summarizes** the changes via [omp](https://omp.sh/) (a coding agent) — grouped by themes (Nouveautés, Améliorations, Corrections, etc.)
4. **Outputs** the summary to stdout, a file, or your system's default Markdown viewer

Useful for:
- Release announcements and blog posts
- Documenting changes in a PR or issue
- Quickly understanding what changed across multiple versions
- Exporting summaries in different languages (French, English, etc.)

## Requirements

- `gh` (GitHub CLI) — [install](https://cli.github.com/)
- `jq` (JSON processor)
- `omp` (AI agent) — [install](https://omp.sh/) / see [docs](https://omp.sh/)
- `bash` 4.3+
- `xdg-open` (optional, for `--open` flag)

Tested on: `gh v2.92+`, `jq 1.8+`, `omp v16.2.12+`

## Quick Start

```bash
./changelog-summary.sh cli/cli v2.92.0 v2.94.0
```

Output: AI summary in French (default) of all releases from v2.93.0 (inclusive) to v2.94.0 (exclusive).

### Interactive Mode (no args)

```bash
./changelog-summary.sh
```

Prompts for repo, from-version, to-version interactively.

## Usage

```
Usage: changelog-summary.sh [options] <repo> <from> <to>
  <repo>   owner/repo ou URL GitHub complète
  <from>   tag de version (borne)
  <to>     tag de version (borne)
Options:
  --lang <langue>      Langue du résumé (défaut: français)
  --model <id>         Modèle omp à utiliser (défaut: modèle omp par défaut)
  --limit <n>          Nombre max de releases listées (défaut: 1000)
  -o, --output <file>  Écrire le résumé dans un fichier (défaut: stdout)
  --open               Ouvrir le résultat dans l'app markdown par défaut (xdg-open)
  --notes-only         Afficher les notes brutes concaténées sans appeler omp
  --inclusive          Inclure aussi la borne la plus ancienne
  --no-prereleases     Exclure les prereleases (incluses par défaut)
  -h, --help           Afficher cette aide
```

## Examples

### Summary in English

```bash
./changelog-summary.sh --lang anglais cli/cli v2.93.0 v2.94.0
```

### Preview the raw notes before summarizing

```bash
./changelog-summary.sh --notes-only cli/cli v2.92.0 v2.94.0
```

### Write to file and open in default Markdown app

```bash
./changelog-summary.sh --open -o /tmp/summary.md cli/cli v2.93.0 v2.94.0
```

### All releases in a range (inclusive on both ends)

```bash
./changelog-summary.sh --inclusive cli/cli v2.92.0 v2.94.0
```

## How It Works

1. **List releases** using `gh release list` (excludes drafts; includes/excludes pre-releases per flag)
2. **Normalize tags** (strip `v`/`V` prefix) and resolve the interval
   - Default: newer bound **inclusive**, older bound **exclusive** (like `git v1..v2`)
   - `--inclusive`: both bounds included
3. **Fetch each release body** via `gh release view` for each tag in the interval
4. **Concatenate** all bodies in Markdown format
5. **Send to omp** (unless `--notes-only`) with a structured prompt → AI summary
6. **Output** to stdout, a file (`-o`), or open in system's default Markdown app (`--open`)

## Interval Semantics

Given `./changelog-summary.sh <repo> v2.92 v2.94`:

- **Default** (newer last): includes v2.94, v2.93; excludes v2.92
- **Reversed args** `v2.94 v2.92`: same as above (min/max of indices)
- **`--inclusive`**: includes v2.94, v2.93, v2.92

If tags are unknown → error with the 15 most recent available tags listed.

## FAQ

**Q: Why exclude the lower bound by default?**  
A: Mirrors `git log v1..v2` semantics — "what changed since v1 up to v2".

**Q: Can I use commit SHAs instead of tags?**  
A: No — the script targets GitHub Releases only, not git commits. Use tags that have releases.

**Q: What if a release has no body?**  
A: Shown as `_(pas de notes de version)_` in the output; still included in the summary.

**Q: Does it handle draft releases?**  
A: No — drafts are always excluded. Pre-releases are included by default; use `--no-prereleases` to skip them.

**Q: Can I control which LLM is used?**  
A: Yes — `--model` passes the model ID directly to omp (e.g., `--model opus`, `--model gpt-4o`). Defaults to omp's configured default.

**Q: What if omp fails?**  
A: The error is printed to stderr and propagates (non-zero exit). Ensure omp is authenticated and has API credits/token.

## Development

- No external dependencies beyond those listed.
- Single-file script (`changelog-summary.sh`) — no library or build step.
- Fully self-contained; uses POSIX `bash`, `set -euo pipefail`.

## License

[Specify your license — e.g., MIT]

## Author

Created with omp (Claude agent).

---

For issues, questions, or contributions, open a [GitHub issue](../../issues) or see the [source](changelog-summary.sh).
