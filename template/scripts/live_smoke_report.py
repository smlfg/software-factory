#!/usr/bin/env python3
"""Meldet einen roten Live-Smoke als GitHub-Issue: ein Issue, kein Spam.

Der taegliche Live-Smoke (.github/workflows/live-smoke.yml) ruft das Werkzeug
nur lesend gegen die echte Website. Ist er rot, legt dieses Skript genau ein
offenes Issue mit dem Titel "live-smoke kaputt: <datum>" an. Bei jedem
weiteren roten Lauf wird dieses Issue nur noch kommentiert, damit der Zustand
sichtbar bleibt, ohne den Issue-Tracker zuzumüllen.

Der Issue-Body enthaelt die Ausgabe des Smokes und den Diff zur letzten grünen
Antwort (Snapshot aus dem Actions-Cache).

Aufruf im Werkzeug-Repo (Token über GH_TOKEN):

    python scripts/live_smoke_report.py --output live-smoke.txt \
        [--last-green last-green.txt] [--repo smlfg/bafoeg-cli]

Exit-Codes: 0 = gemeldet, 1 = Melden fehlgeschlagen, 2 = Aufruffehler.
"""

from __future__ import annotations

import argparse
import datetime as dt
import difflib
import json
import os
import subprocess
import sys

TITLE_PREFIX = "live-smoke kaputt:"
MAX_BODY_CHARS = 60000


class Gh:
    """Duenne Huelle um die gh-CLI (in Tests durch eine Attrappe ersetzt)."""

    def __init__(self, binary: str = "gh", env: dict | None = None) -> None:
        self.binary = binary
        self.env = env

    def run(self, args: list[str]) -> tuple[int, str, str]:
        proc = subprocess.run(
            [self.binary, *args],
            capture_output=True,
            text=True,
            env=self.env,
        )
        return proc.returncode, proc.stdout, proc.stderr


def issue_title(day: str) -> str:
    """Titel des Issues: live-smoke kaputt: <datum>."""
    return f"{TITLE_PREFIX} {day}"


def is_live_smoke_title(title: str) -> bool:
    """True, wenn der Titel zu einem Live-Smoke-Issue gehoert."""
    return title.strip().startswith(TITLE_PREFIX)


def find_open_issue(gh, prefix: str = TITLE_PREFIX) -> int | None:
    """Nummer des aeltesten offenen Live-Smoke-Issues, sonst None.

    Nur ein offenes Issue pro Zustand: alle weiteren roten Laeufe kommentieren
    dasselbe Issue, statt jeden Tag ein neues zu eroeffnen.
    """
    code, out, err = gh.run(
        ["issue", "list", "--state", "open", "--limit", "100",
         "--json", "number,title,createdAt"]
    )
    if code != 0:
        raise RuntimeError(f"gh issue list fehlgeschlagen: {err.strip() or out.strip()}")
    try:
        issues = json.loads(out or "[]")
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"gh issue list lieferte kein JSON: {exc}") from exc
    matches = [
        item
        for item in issues
        if str(item.get("title", "")).strip().startswith(prefix)
    ]
    if not matches:
        return None
    matches.sort(key=lambda item: (str(item.get("createdAt", "")), int(item.get("number", 0))))
    return int(matches[0]["number"])


def diff_text(last_green: str | None, current: str) -> str:
    """Unified Diff zwischen letzter gruener Antwort und dem aktuellen Lauf."""
    if not last_green:
        return ""
    diff = difflib.unified_diff(
        last_green.splitlines(keepends=True),
        current.splitlines(keepends=True),
        fromfile="letzte gruene Antwort",
        tofile="aktueller Lauf",
        n=3,
    )
    return "".join(diff)


def render_body(
    day: str,
    current: str,
    last_green: str | None = None,
    run_url: str | None = None,
    exit_code: str | None = None,
) -> str:
    """Markdown-Body des Issues: Ausgabe plus Diff zur letzten grünen Antwort."""
    parts = [f"Der tägliche Live-Smoke ist am {day} rot.", ""]
    if exit_code:
        parts.append(f"Exit-Code des Smokes: {exit_code}")
        parts.append("")
    if run_url:
        parts.append(f"Lauf: {run_url}")
        parts.append("")
    parts.append("## Diff zur letzten grünen Antwort")
    parts.append("")
    diff = diff_text(last_green, current)
    if diff:
        parts += ["~~~diff", diff.rstrip("\n"), "~~~", ""]
    else:
        parts += [
            "Keine letzte grüne Antwort gespeichert (erster Lauf oder Cache leer).",
            "",
        ]
    parts += ["## Ausgabe des Smokes", "", "~~~", current.rstrip("\n"), "~~~", ""]
    body = "\n".join(parts)
    if len(body) > MAX_BODY_CHARS:
        body = body[:MAX_BODY_CHARS] + "\n\n... (Ausgabe gekuerzt)\n"
    return body


def report(
    gh,
    day: str,
    current: str,
    last_green: str | None = None,
    run_url: str | None = None,
    exit_code: str | None = None,
    repo: str | None = None,
    dry_run: bool = False,
) -> str:
    """Legt das Issue an oder kommentiert es. Gibt created/commented zurueck."""
    body = render_body(day, current, last_green, run_url, exit_code)
    title = issue_title(day)
    if dry_run:
        # Kein gh-Aufruf im Trockenlauf: der Zustand des Trackers bleibt unberuehrt.
        return "dry-run"
    number = find_open_issue(gh)
    if number is not None:
        args = ["issue", "comment", str(number), "--body", body]
        if repo:
            args += ["--repo", repo]
        code, out, err = gh.run(args)
        if code != 0:
            raise RuntimeError(f"gh issue comment fehlgeschlagen: {err.strip() or out.strip()}")
        return "commented"
    args = ["issue", "create", "--title", title, "--body", body]
    if repo:
        args += ["--repo", repo]
    code, out, err = gh.run(args)
    if code != 0:
        raise RuntimeError(f"gh issue create fehlgeschlagen: {err.strip() or out.strip()}")
    return "created"


def _read(path: str | None) -> str | None:
    if not path:
        return None
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Live-Smoke-Fehler als GitHub-Issue melden (ein Issue, kein Spam)"
    )
    parser.add_argument("--output", required=True, help="Ausgabe des roten Smoke-Laufs")
    parser.add_argument("--last-green", default=None, help="Ausgabe des letzten grünen Laufs")
    parser.add_argument(
        "--repo",
        default=os.environ.get("GITHUB_REPOSITORY", ""),
        help="owner/repo (Default: GITHUB_REPOSITORY)",
    )
    parser.add_argument("--date", default=None, help="Datum im Titel (Default: heute, UTC)")
    parser.add_argument("--run-url", default=None, help="Link zum Workflow-Lauf")
    parser.add_argument("--exit-code", default=None, help="Exit-Code des Smokes")
    parser.add_argument("--dry-run", action="store_true", help="nur planen, kein gh-Aufruf")
    args = parser.parse_args(argv)

    current = _read(args.output)
    if current is None:
        print(f"live_smoke_report: Ausgabe nicht lesbar: {args.output}", file=sys.stderr)
        return 2
    day = args.date or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")
    gh = Gh()
    try:
        action = report(
            gh,
            day=day,
            current=current,
            last_green=_read(args.last_green),
            run_url=args.run_url,
            exit_code=args.exit_code,
            repo=args.repo or None,
            dry_run=args.dry_run,
        )
    except RuntimeError as exc:
        print(f"live_smoke_report: {exc}", file=sys.stderr)
        return 1
    print(f"live_smoke_report: {action} ({issue_title(day)})")
    if args.dry_run:
        print(render_body(day, current, _read(args.last_green), args.run_url, args.exit_code))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
