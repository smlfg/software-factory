#!/usr/bin/env bash
# Shell-Tests fuer backfill-ci.sh: ohne Netz, mit lokalem Bare-Repo als Remote
# und einer gh-Attrappe. Prueft Dry-Run, PR, Idempotenz, Live-Smoke und Badge.
set -u
H=$(cd "$(dirname "$0")/.." && pwd)/backfill-ci.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "ok   $1"; }; nok(){ FAIL=$((FAIL+1)); echo "FAIL $1"; }

mkrepo(){ # $1=Name, $2=1 wenn mit tests/live/live_smoke.py
  local name="$1" live="$2"
  git init --bare -q -b main "$T/$name.git"
  git init -q -b main "$T/seed-$name"
  ( cd "$T/seed-$name"
    printf '# %s\n\nWerkzeug %s.\n' "$name" "$name" > README.md
    mkdir -p .github/workflows scripts
    printf 'name: pii-guard\n' > .github/workflows/pii-guard.yml
    if [ "$live" = 1 ]; then
      mkdir -p tests/live
      printf 'print("ok")\n' > tests/live/live_smoke.py
    fi
    git add -A && git commit -q -m init
    git remote add origin "$T/$name.git" && git push -q origin main )
  git -C "$T/$name.git" symbolic-ref HEAD refs/heads/main
}

export GH_LOG="$T/gh.log" GH_PRS="$T/gh.prs"
mkgh(){ # gh-Attrappe: Aufrufe nach $GH_LOG, offene PRs nach $GH_PRS
  cat > "$T/gh" <<'GHEOF'
#!/usr/bin/env bash
echo "$@" >> "$GH_LOG"
head=""
repo=""
prev=""
for a in "$@"; do
  [ "$prev" = "--head" ] && head="$a"
  [ "$prev" = "--repo" ] && repo="$a"
  prev="$a"
done
if [ "$1" = "pr" ] && [ "$2" = "create" ]; then
  echo "$repo|$head" >> "$GH_PRS"
  echo "https://github.com/smlfg/test/pull/1"
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "list" ]; then
  if [ -f "$GH_PRS" ] && grep -qx "$repo|$head" "$GH_PRS"; then echo 1; else echo 0; fi
  exit 0
fi
exit 0
GHEOF
  chmod +x "$T/gh"
}

run(){ # $1=Repo $2=extra args
  BACKFILL_ORG=smlfg GH_BIN="$T/gh" GIT_BIN=git BACKFILL_CLONE_TEMPLATE="$T/$1.git" \
  BACKFILL_WORKDIR="$T/work" "$H" --repo "$1" $2 > "$T/out" 2> "$T/err"
  echo $? > "$T/rc"
}
rc(){ cat "$T/rc"; }
out(){ cat "$T/out"; }
has(){ git -C "$T/$1.git" show "chore/ci-workflows:$2" >/dev/null 2>&1; }

mkrepo test-cli 0
mkrepo live-cli 1
mkrepo plain-cli 0
mkrepo nolive-cli 0
mkgh

# 1: Dry-Run aendert nichts am Remote und legt kein Issue an
: > "$T/gh.log"
run test-cli --dry-run
[ "$(rc)" = 0 ] && grep -q "ci.yml" "$T/out" && grep -q "DRY-RUN" "$T/out" \
  && [ ! -s "$T/gh.log" ] \
  && [ -z "$(git -C "$T/test-cli.git" branch --list 'chore/*')" ] \
  && ok "Dry-Run: Plan ohne Push und ohne PR" || nok "Dry-Run: Plan ohne Push und ohne PR ($(out))"

# 2: beide Workflows und das Melde-Skript kommen per PR ins Repo
run test-cli ""
[ "$(rc)" = 0 ] && grep -q "pr create" "$T/gh.log" \
  && has test-cli ".github/workflows/ci.yml" \
  && has test-cli ".github/workflows/live-smoke.yml" \
  && has test-cli "scripts/live_smoke_report.py" \
  && ok "beide Workflows und Melde-Skript per PR" || nok "beide Workflows und Melde-Skript per PR"

# 3: zweiter Lauf erzeugt keinen zweiten PR
: > "$T/gh.log"
run test-cli ""
[ "$(rc)" = 0 ] && grep -q "existiert bereits" "$T/out" \
  && [ "$(grep -c 'pr create' "$T/gh.log")" = 0 ] \
  && ok "zweiter Lauf: kein zweiter PR" || nok "zweiter Lauf: kein zweiter PR ($(out))"

# 4: mit Live-Smoke-Skript kommt der Badge ins README
run live-cli ""
[ "$(rc)" = 0 ] \
  && has live-cli ".github/workflows/live-smoke.yml" \
  && git -C "$T/live-cli.git" show "chore/ci-workflows:README.md" | grep -q "live-smoke.yml/badge.svg" \
  && ok "Live-Smoke-Repo: Workflows, Skript und Badge" || nok "Live-Smoke-Repo: Workflows, Skript und Badge"

# 5: Badge steht genau einmal im README
N=$(git -C "$T/live-cli.git" show "chore/ci-workflows:README.md" | grep -c "live-smoke.yml/badge.svg")
[ "$N" = 1 ] && ok "Badge genau einmal" || nok "Badge genau einmal ($N)"

# 6: Repo ohne Smoke-Skript bekommt keinen Badge
run plain-cli ""
git -C "$T/plain-cli.git" show "chore/ci-workflows:README.md" | grep -q "live-smoke.yml/badge.svg" \
  && nok "kein Badge ohne Live-Smoke" || ok "kein Badge ohne Live-Smoke"

# 7: --no-live-smoke laesst den Live-Smoke weg
run nolive-cli "--no-live-smoke"
[ "$(rc)" = 0 ] && has nolive-cli ".github/workflows/ci.yml" \
  && ! has nolive-cli ".github/workflows/live-smoke.yml" \
  && ok "--no-live-smoke ohne live-smoke.yml" || nok "--no-live-smoke ohne live-smoke.yml"

# 8: ohne --repo und ohne BACKFILL_REPOS kommt nichts und Exit 2
"$H" > "$T/out" 2> "$T/err"; R=$?
[ "$R" = 2 ] && ok "ohne Repo-Angabe: Exit 2" || nok "ohne Repo-Angabe: Exit 2 ($R)"

echo "$PASS passed, $FAIL failed"; [ $FAIL = 0 ]
