#!/usr/bin/env bash
# backfill-ci.sh - spielt ci.yml und live-smoke.yml in bestehende Werkzeug-Repos ein.
#
# Neue Werkzeuge erben die beiden Workflows aus dem Template. Damit nicht nur
# neue Tools CI und taeglichen Live-Smoke haben, bekommen die bestehenden Repos
# dieselben Dateien per PR nachgereicht.
#
# Aufruf:
#   pipeline/backfill-ci.sh --dry-run                       # nur Plan, kein Push
#   pipeline/backfill-ci.sh --repo bafoeg-cli --repo bibliothek-cli
#   pipeline/backfill-ci.sh --all                            # alle *-cli und *-mcp der Org
#
# Exit-Codes: 0 = alles durch, 1 = mindestens ein Repo fehlgeschlagen.
#
# Env (alle optional, fuer Tests austauschbar):
#   GH_BIN                   gh (Default: gh)
#   GIT_BIN                  git (Default: git)
#   BACKFILL_ORG             Org (Default: smlfg)
#   BACKFILL_REPOS           Repos als Leerzeichenliste (ueberspringt die Repo-Liste)
#   BACKFILL_CLONE_TEMPLATE  feste Clone-URL fuer alle Repos (Default: https://github.com/<org>/<repo>.git)
#   BACKFILL_WORKDIR         Arbeitsverzeichnis (Default: mktemp -d)
#   BACKFILL_BRANCH          Branch (Default: chore/ci-workflows)
#   BACKFILL_BASE            Zielbranch (Default: Default-Branch des Repos)
#   BACKFILL_NO_LIVE_SMOKE   1 = live-smoke.yml nicht einspielen
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
FACTORY=$(cd "$HERE/.." && pwd)
TEMPLATE_DIR="$FACTORY/template"
ORG=${BACKFILL_ORG:-smlfg}
GH=${GH_BIN:-gh}
GIT=${GIT_BIN:-git}
BRANCH=${BACKFILL_BRANCH:-chore/ci-workflows}
BASE=${BACKFILL_BASE:-}
CLONE_TEMPLATE=${BACKFILL_CLONE_TEMPLATE:-}
WORKDIR=${BACKFILL_WORKDIR:-}
NO_LIVE=${BACKFILL_NO_LIVE_SMOKE:-0}
DRY=0
ALL=0
NO_BADGE=0
REPOS=()

usage(){
  cat <<'USAGE'
backfill-ci.sh - ci.yml und live-smoke.yml in bestehende Werkzeug-Repos einspielen

  --dry-run            nur Plan ausgeben, kein Push und kein PR
  --all                alle *-cli- und *-mcp-Repos der Org (Default: smlfg)
  --repo NAME          Repo (mehrfach moeglich)
  --org NAME           Org (Default: smlfg)
  --no-live-smoke      live-smoke.yml nicht einspielen
  --no-badge           kein live-smoke-Badge ins README
  -h, --help           diese Hilfe
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --all) ALL=1 ;;
    --repo) shift; REPOS+=("$1") ;;
    --org) shift; ORG="$1" ;;
    --no-live-smoke) NO_LIVE=1 ;;
    --no-badge) NO_BADGE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "backfill-ci: unbekanntes Argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ -z "$WORKDIR" ]; then WORKDIR=$(mktemp -d); CLEAN_WORKDIR=1; else CLEAN_WORKDIR=0; fi
cleanup(){ [ "$CLEAN_WORKDIR" = 1 ] && rm -rf "$WORKDIR"; }
trap cleanup EXIT

DONE=0; SKIP=0; FAIL=0

note(){ echo "$*"; }

list_repos(){
  if [ ${#REPOS[@]} -gt 0 ]; then printf '%s\n' "${REPOS[@]}"; return; fi
  if [ "$ALL" = 1 ]; then
    "$GH" repo list "$ORG" --limit 200 --json name --jq '.[].name' | grep -E -- '-(cli|mcp)$'
    return
  fi
  if [ -n "${BACKFILL_REPOS:-}" ]; then
    for r in $BACKFILL_REPOS; do printf '%s\n' "$r"; done
    return
  fi
  echo "backfill-ci: keine Repos angegeben (--repo, --all oder BACKFILL_REPOS)" >&2
  return 2
}

badge_line(){ # $1=repo
  printf '[![live-smoke](https://github.com/%s/%s/actions/workflows/live-smoke.yml/badge.svg)](https://github.com/%s/%s/actions/workflows/live-smoke.yml)' \
    "$ORG" "$1" "$ORG" "$1"
}

insert_badge(){ # $1=README $2=Badge
  awk -v badge="$2" 'NR==1{print; print ""; print badge; next} {print}' "$1" > "$1.tmp" \
    && mv "$1.tmp" "$1"
}

resolve_base(){ # $1=clone
  local base=""
  base=$("$GIT" -C "$1" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')
  if [ -z "$base" ]; then
    base=$("$GIT" -C "$1" branch -r 2>/dev/null | sed -n 's|.*origin/||p' | grep -E '^(main|master)$' | head -1)
  fi
  printf '%s' "${base:-main}"
}

one_repo(){
  local repo="$1" clone="$WORKDIR/$repo" url base changed=""
  if [ -n "$CLONE_TEMPLATE" ]; then url="$CLONE_TEMPLATE"; else url="https://github.com/$ORG/$repo.git"; fi
  rm -rf "$clone"
  if ! "$GIT" clone --quiet "$url" "$clone" 2>/dev/null; then
    note "[$repo] FEHLER: Klonen fehlgeschlagen ($url)"
    FAIL=$((FAIL+1)); return
  fi
  base=$([ -n "$BASE" ] && printf '%s' "$BASE" || resolve_base "$clone")

  mkdir -p "$clone/.github/workflows"
  cp "$TEMPLATE_DIR/.github/workflows/ci.yml" "$clone/.github/workflows/ci.yml"
  changed="ci.yml"

  local live=0 smoke=0
  if [ "$NO_LIVE" != 1 ]; then
    live=1
    cp "$TEMPLATE_DIR/.github/workflows/live-smoke.yml" "$clone/.github/workflows/live-smoke.yml"
    mkdir -p "$clone/scripts"
    cp "$TEMPLATE_DIR/scripts/live_smoke_report.py" "$clone/scripts/live_smoke_report.py"
    changed="$changed live-smoke.yml live_smoke_report.py"
    if [ -f "$clone/tests/live/live_smoke.py" ]; then smoke=1; fi
    if [ "$NO_BADGE" != 1 ] && [ "$smoke" = 1 ] && [ -f "$clone/README.md" ] \
       && ! grep -q "live-smoke.yml/badge.svg" "$clone/README.md"; then
      insert_badge "$clone/README.md" "$(badge_line "$repo")"
      changed="$changed badge"
    fi
    if [ "$smoke" != 1 ]; then
      changed="$changed (kein Badge: tests/live/live_smoke.py fehlt)"
    fi
  fi

  if [ -z "$("$GIT" -C "$clone" status --porcelain)" ]; then
    note "[$repo] unveraendert: Workflows schon da"
    SKIP=$((SKIP+1)); return
  fi

  note "[$repo] aendert: $changed"
  if [ "$DRY" = 1 ]; then
    note "[$repo] DRY-RUN: kein Branch, kein Push, kein PR"
    DONE=$((DONE+1)); return
  fi

  local existing
  existing=$("$GH" pr list --repo "$ORG/$repo" --head "$BRANCH" --state open --json number --jq 'length' 2>/dev/null)
  if [ -n "$existing" ] && [ "$existing" != 0 ]; then
    note "[$repo] PR fuer $BRANCH existiert bereits, kein zweiter"
    SKIP=$((SKIP+1)); return
  fi
  "$GIT" -C "$clone" checkout -q -B "$BRANCH" "origin/$base" 2>/dev/null \
    || "$GIT" -C "$clone" checkout -q -B "$BRANCH"
  "$GIT" -C "$clone" add -A
  "$GIT" -C "$clone" commit -q -m "chore(ci): ci.yml und Live-Smoke nachruecken"
  if ! "$GIT" -C "$clone" push --quiet -u origin "$BRANCH"; then
    note "[$repo] FEHLER: Push fehlgeschlagen"
    FAIL=$((FAIL+1)); return
  fi
  local body
  body=$(printf 'Nachrueckung aus der Fabrik (software-factory):\n\n- .github/workflows/ci.yml: pytest plus UX-/MCP-Gate gegen den Fake-Server')
  if [ "$live" = 1 ]; then
    body="$body$(printf '\n- .github/workflows/live-smoke.yml: taeglicher Live-Smoke, nur lesend\n- scripts/live_smoke_report.py: meldet einen roten Smoke als genau ein Issue')"
  fi
  if [ "$live" = 1 ] && [ "$smoke" != 1 ]; then
    body="$body$(printf '\n\nNoch offen: tests/live/live_smoke.py (nur lesende Aufrufe) nachreichen. Bis dahin ueberspringt der Workflow den Smoke und der Badge fehlt.')"
  fi
  if ! "$GH" pr create --repo "$ORG/$repo" --base "$base" --head "$BRANCH" \
        --title "chore(ci): CI und Live-Smoke nachruecken" --body "$body" >/dev/null; then
    note "[$repo] FEHLER: PR konnte nicht erstellt werden"
    FAIL=$((FAIL+1)); return
  fi
  note "[$repo] PR erstellt"
  DONE=$((DONE+1))
}

REPOS_FOUND=$(list_repos) || exit 2
if [ -z "$REPOS_FOUND" ]; then
  echo "backfill-ci: keine Repos gefunden" >&2
  exit 2
fi
for repo in $REPOS_FOUND; do
  one_repo "$repo"
done

note ""
if [ "$DRY" = 1 ]; then
  note "backfill-ci: $DONE Repo(s) geplant (Dry-Run), $SKIP unveraendert, $FAIL Fehler"
else
  note "backfill-ci: $DONE Repo(s) mit PR, $SKIP unveraendert, $FAIL Fehler"
fi
[ "$FAIL" = 0 ]
