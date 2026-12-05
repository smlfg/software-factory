"""Tests fuer scripts/live_smoke_report.py: ein Issue, kein Spam."""

import json
import subprocess
import sys
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))

import live_smoke_report as lsr  # noqa: E402

DAY = "2026-12-05"
RED = "Suche nach Bafoeg ergab 0 Treffer\nSelektor '.result' nicht gefunden\n"
GREEN = "Suche nach Bafoeg ergab 3 Treffer\n"


class FakeGh:
    """Attrappe fuer die gh-CLI: merkt sich die Aufrufe und liefert Issues."""

    def __init__(self, issues=None):
        self.issues = issues or []
        self.calls = []

    def run(self, args):
        self.calls.append(list(args))
        if args[:2] == ["issue", "list"]:
            return 0, json.dumps(self.issues), ""
        if args[:2] == ["issue", "create"]:
            return 0, "https://github.com/smlfg/bafoeg-cli/issues/42", ""
        if args[:2] == ["issue", "comment"]:
            return 0, "", ""
        raise AssertionError(f"unerwarteter gh-Aufruf: {args}")

    def kinds(self):
        return [tuple(call[:2]) for call in self.calls]


def _body_of(gh):
    for call in gh.calls:
        if call[:2] == ["issue", "create"] or call[:2] == ["issue", "comment"]:
            return call[call.index("--body") + 1]
    raise AssertionError("kein Issue-Aufruf mit Body")


def test_titel_traegt_datum():
    assert lsr.issue_title(DAY) == "live-smoke kaputt: 2026-12-05"


def test_kein_offenes_issue_legt_eins_an():
    gh = FakeGh()
    action = lsr.report(gh, day=DAY, current=RED)
    assert action == "created"
    assert ("issue", "create") in gh.kinds()
    assert ("issue", "comment") not in gh.kinds()
    create = [call for call in gh.calls if call[:2] == ["issue", "create"]][0]
    assert "live-smoke kaputt: 2026-12-05" in create


def test_offenes_issue_wird_nur_kommentiert():
    gh = FakeGh(
        [
            {
                "number": 7,
                "title": "live-smoke kaputt: 2026-11-30",
                "createdAt": "2026-11-30T06:23:00Z",
            }
        ]
    )
    action = lsr.report(gh, day=DAY, current=RED)
    assert action == "commented"
    assert ("issue", "comment") in gh.kinds()
    assert ("issue", "create") not in gh.kinds()
    comment = [call for call in gh.calls if call[:2] == ["issue", "comment"]][0]
    assert comment[2] == "7"


def test_fremdes_offenes_issue_wird_nicht_benutzt():
    gh = FakeGh(
        [
            {
                "number": 3,
                "title": "Login schlaegt fehl",
                "createdAt": "2026-11-20T06:23:00Z",
            }
        ]
    )
    action = lsr.report(gh, day=DAY, current=RED)
    assert action == "created"
    assert ("issue", "create") in gh.kinds()


def test_zwei_rote_laeufe_erzeugen_genau_ein_issue():
    """Der kaputte Selektor darf nicht jeden Tag ein neues Issue erzeugen."""
    first = FakeGh()
    lsr.report(first, day=DAY, current=RED)
    created = {
        "number": 42,
        "title": lsr.issue_title(DAY),
        "createdAt": "2026-12-05T06:23:00Z",
    }
    second = FakeGh([created])
    lsr.report(second, day="2026-12-06", current=RED)
    creates = [kind for kind in first.kinds() + second.kinds() if kind == ("issue", "create")]
    comments = [kind for kind in first.kinds() + second.kinds() if kind == ("issue", "comment")]
    assert len(creates) == 1
    assert len(comments) == 1


def test_body_enthaelt_diff_zur_letzten_gruenen_antwort():
    gh = FakeGh()
    lsr.report(gh, day=DAY, current=RED, last_green=GREEN, exit_code="1")
    body = _body_of(gh)
    assert "## Diff zur letzten grünen Antwort" in body
    assert "-Suche nach Bafoeg ergab 3 Treffer" in body
    assert "+Suche nach Bafoeg ergab 0 Treffer" in body
    assert "Selektor '.result' nicht gefunden" in body
    assert "Exit-Code des Smokes: 1" in body


def test_bewusst_kaputter_selektor_meldet_genau_ein_issue(tmp_path):
    """Ein roter Smoke mit kaputtem Selektor erzeugt genau ein Issue."""
    smoke = tmp_path / "live_smoke.py"
    smoke.write_text(
        "import sys\nprint('Selektor .result nicht gefunden')\nsys.exit(1)\n",
        encoding="utf-8",
    )
    lauf = subprocess.run([sys.executable, str(smoke)], capture_output=True, text=True)
    assert lauf.returncode == 1
    assert "Selektor .result nicht gefunden" in lauf.stdout

    first = FakeGh()
    assert lsr.report(first, day=DAY, current=lauf.stdout) == "created"
    created = {
        "number": 42,
        "title": lsr.issue_title(DAY),
        "createdAt": "2026-12-05T06:23:00Z",
    }
    second = FakeGh([created])
    assert lsr.report(second, day=DAY, current=lauf.stdout) == "commented"
    creates = [k for k in first.kinds() + second.kinds() if k == ("issue", "create")]
    assert len(creates) == 1


def test_body_ohne_letzte_gruene_antwort():
    gh = FakeGh()
    lsr.report(gh, day=DAY, current=RED)
    body = _body_of(gh)
    assert "Keine letzte grüne Antwort gespeichert" in body


def test_main_dry_run_ruft_kein_gh(tmp_path, monkeypatch):
    out = tmp_path / "live-smoke.txt"
    out.write_text(RED, encoding="utf-8")
    monkeypatch.setenv("GITHUB_REPOSITORY", "smlfg/bafoeg-cli")
    rc = lsr.main(["--output", str(out), "--date", DAY, "--dry-run"])
    assert rc == 0
