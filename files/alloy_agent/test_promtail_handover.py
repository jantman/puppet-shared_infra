"""Tests for promtail-handover.sh, the one-time Promtail -> Alloy position hand-over.

Author: Jason Antman, 2026.

The script exists because Alloy v1.23.0's own journal conversion files the cursor under
labels "{}" while the tailer reads it under "", so the cursor is never used and Alloy
re-reads 12 hours of journal. These tests pin the exact file Alloy needs (verified against
a real Alloy run when the script was written), that an Alloy positions file already present
is never overwritten, and that the copy that guards the Puppet exec is written last.

Stdlib only, run under sh, so these never skip.
"""

import os
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).with_name("promtail-handover.sh")
CURSOR = (
    "s=fbac8590e00f426f94f748c54be02e59;i=4688877;b=3dd0c72ee51b4d6699d9ad44e292d8f7;"
    "m=22f08daa975;t=6638a4c7f1c60;x=95f2a296544acf2b"
)
EXPECTED_JOURNAL = (
    "positions:\n"
    "  ? path: cursor-loki.source.journal.journal\n"
    '    labels: ""\n'
    f"  : {CURSOR}\n"
)


def run(legacy: Path, storage: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["sh", str(SCRIPT), str(legacy), str(storage)],
        capture_output=True,
        text=True,
    )


def journal_pos(storage: Path) -> Path:
    return storage / "loki.source.journal.journal" / "positions.yml"


@pytest.mark.parametrize(
    "line",
    [f"  cursor-journal: {CURSOR}", f'  cursor-journal: "{CURSOR}"'],
    ids=["plain", "quoted"],
)
def test_writes_journal_cursor_in_alloy_format(tmp_path: Path, line: str) -> None:
    legacy = tmp_path / "positions.yaml"
    legacy.write_text(f"positions:\n  /var/log/syslog.log: \"1234\"\n{line}\n")
    storage = tmp_path / "data"
    res = run(legacy, storage)
    assert res.returncode == 0, res.stderr
    assert journal_pos(storage).read_text() == EXPECTED_JOURNAL
    assert (storage / "promtail-positions.yaml").read_bytes() == legacy.read_bytes()


def test_no_cursor_writes_no_journal_file(tmp_path: Path) -> None:
    legacy = tmp_path / "positions.yaml"
    legacy.write_text('positions:\n  /var/log/syslog.log: "1234"\n')
    storage = tmp_path / "data"
    res = run(legacy, storage)
    assert res.returncode == 0, res.stderr
    assert not journal_pos(storage).exists()
    assert (storage / "promtail-positions.yaml").exists()


def test_existing_alloy_journal_positions_untouched(tmp_path: Path) -> None:
    legacy = tmp_path / "positions.yaml"
    legacy.write_text(f"positions:\n  cursor-journal: {CURSOR}\n")
    storage = tmp_path / "data"
    journal_pos(storage).parent.mkdir(parents=True)
    journal_pos(storage).write_text("alloy's own\n")
    res = run(legacy, storage)
    assert res.returncode == 0, res.stderr
    assert journal_pos(storage).read_text() == "alloy's own\n"


def test_other_job_cursor_is_not_taken(tmp_path: Path) -> None:
    legacy = tmp_path / "positions.yaml"
    legacy.write_text(f"positions:\n  cursor-journal-other: {CURSOR}\n")
    storage = tmp_path / "data"
    assert run(legacy, storage).returncode == 0
    assert not journal_pos(storage).exists()


def test_missing_legacy_fails_without_guard_file(tmp_path: Path) -> None:
    storage = tmp_path / "data"
    res = run(tmp_path / "absent.yaml", storage)
    assert res.returncode != 0
    assert not (storage / "promtail-positions.yaml").exists()
    assert not [p for p in storage.rglob("*") if p.is_file()]


def test_script_is_executable() -> None:
    assert os.access(SCRIPT, os.X_OK)
