# Live-Smoke: der Vertrag fuer Werkzeug-Repos

Der Live-Smoke beweist, dass ein Werkzeug heute noch funktioniert. Ein gruenes
Badge ist das erste Vertrauenssignal fuer fremde Nutzer; ein stilles Verrotten
(Stud.IP aendert sein HTML) faellt sonst erst beim Nutzer auf.

## Was der Workflow macht

`.github/workflows/live-smoke.yml` laeuft taeglich (`schedule`) und auf
`workflow_dispatch`:

1. Installation des Werkzeugs (`pip install -e ".[dev]"`).
2. `python tests/live/live_smoke.py` - nur lesende Aufrufe gegen die echte
   Website. Exit 0 heisst gruen.
3. Bei gruen: die Ausgabe wird als Snapshot der letzten gruenen Antwort
   gespeichert (Actions-Cache, Key `live-smoke-last-green-`).
4. Bei rot: `scripts/live_smoke_report.py` legt genau ein offenes Issue
   `live-smoke kaputt: <datum>` an. Weitere rote Laeufe kommentieren dieses
   Issue, statt neue zu eroeffnen. Der Body enthaelt die Ausgabe des Smokes und
   den Diff zur letzten gruenen Antwort.

Fehlt `tests/live/live_smoke.py`, endet der Lauf grün mit dem Hinweis
„Live-Smoke übersprungen“: das ist ein Aufbau-Fehler, kein Website-Bruch, also
gibt es kein Issue. Der Badge wird erst gesetzt, wenn es den Smoke auch gibt.

## Was das Repo beitragen muss

Ein Skript `tests/live/live_smoke.py` mit:

- nur lesenden Aufrufen (suchen, listen, anzeigen). Nichts abbuchen, nichts
  senden, nichts bestaetigen. Ein `--confirm`-Aufruf gehoert nicht hinein.
- Exit 0, wenn alle Pruefungen gruen sind; Exit != 0, wenn eine Pruefung
  rot ist (kaputter Selektor, geaenderte Seite, Timeout).
- einer kurzen Ausgabe auf stdout: was geprueft wurde und was zurueckkam. Die
  Ausgabe landet im Issue und im Diff.

Beispiel:

```python
#!/usr/bin/env python3
"""Live-Smoke: liest die Startseite und sucht nach einem Begriff. Nur lesend."""

import sys

import bafoeg_cli


def main() -> int:
    if not bafoeg_cli.health():
        print("Startseite liefert keine Treffer")
        return 1
    treffer = bafoeg_cli.suche("BAföG")
    if not treffer:
        print("Selektor '.result' nicht gefunden")
        return 1
    print(f"{len(treffer)} Treffer")
    return 0


if __name__ == "__main__":
    sys.exit(main())
```

## Zugangsdaten

Der Smoke laeuft ohne Login, wenn das so geht. Braucht er ein Testkonto, kommen
die Zugangsdaten aus den Repo-Secrets, nie aus dem Repo:

| Secret | Meaning |
|---|---|
| `LIVE_SMOKE_USERNAME` | Testkonto, wenn noetig |
| `LIVE_SMOKE_PASSWORD` | Passwort zum Testkonto |
| `LIVE_SMOKE_TOKEN` | Token, wenn die Seite einen will |

Die Basis-URL gehoert als Repository-Variable `LIVE_SMOKE_BASE_URL` ins Repo,
nicht als Secret.

## Badge

Im README des Werkzeugs:

```markdown
[![live-smoke](https://github.com/smlfg/<repo>/actions/workflows/live-smoke.yml/badge.svg)](https://github.com/smlfg/<repo>/actions/workflows/live-smoke.yml)
```

Der Badge wird nur gesetzt, wenn es den Smoke auch gibt. Ein gruener Badge ohne
Smoke waere eine Behauptung ohne Beleg.

## Nachruecken

`pipeline/backfill-ci.sh` im Repo [software-factory](https://github.com/smlfg/software-factory)
spielt beide Workflows per PR in bestehende Werkzeug-Repos ein.
