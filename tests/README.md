# SiteHUB browser tests

Headless checks run against the app in demo mode (no sign-in, no cloud), with seeded records.

    pip install playwright && playwright install chromium
    python3 -m http.server 8765        # from the repo root, in another terminal
    python3 tests/nav.py               # Back / phone-back history
    python3 tests/sign.py              # sign-off: saved once, shown as signed, survives refresh
    python3 tests/defects.py           # plant-check defect raised → shown → reported fixed → signed off → history
    python3 tests/autosave.py          # forms save themselves when you leave; ⋯ → Clear form
    python3 tests/defects_report.py    # Plant → defects report for every machine
    python3 tests/pdf_pages.py         # phone PDFs: tables close off and restart with their header on the next page
    python3 tests/plant_use.py         # "was it in use?" for machines with no check
    python3 tests/early_forms.py       # a form saved ahead for another day shows on that day
    python3 tests/closed_days.py       # bank holidays and site shutdowns aren't chased as missed forms
    python3 tests/sweep.py             # every screen and every link on it, phone and desktop

Each prints PASS / FAIL per check. Run from the repo root.
