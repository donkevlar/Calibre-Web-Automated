# -*- coding: utf-8 -*-
# Calibre-Web Automated – fork of Calibre-Web
# Copyright (C) 2024-2026 Calibre-Web Automated contributors
# SPDX-License-Identifier: GPL-3.0-or-later

"""Regression tests for runtime, database, and dependency optimizations."""

import os
import re
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

pytestmark = pytest.mark.unit

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))


def test_order_authors_uses_loaded_authors_without_sql_queries():
    """order_authors() must sort in memory without issuing per-author SQL queries."""
    from cps import db

    calibre = db.CalibreDB()
    # Explicitly ensure session is None so any SQL query attempt would fail loudly
    calibre.session = None

    a1 = SimpleNamespace(id=1, sort="Tolkien, J. R. R.")
    a2 = SimpleNamespace(id=2, sort="Lee, Alan")
    a3 = SimpleNamespace(id=3, sort="Unlisted, Author")

    book = SimpleNamespace(author_sort="Lee, Alan & Tolkien, J. R. R.", authors=[a1, a2, a3])
    entry = SimpleNamespace(Books=book)

    result = calibre.order_authors([entry], list_return=True, combined=True)
    assert [a.id for a in result[0].Books.authors] == [2, 1, 3]

    # Single-entry return mode with missing sort token
    book2 = SimpleNamespace(author_sort="Lee, Alan & Ghost, Author & Tolkien, J. R. R.", authors=[a1, a2])
    ordered = calibre.order_authors([book2], list_return=False, combined=False)
    assert [a.id for a in ordered] == [2, 1]


def test_ub_hot_tables_define_composite_indexes():
    """Frequently queried app.db tables must define composite lookup indexes."""
    from cps import ub

    expected = {
        ub.User_Sessions: "ix_user_session_user_key",
        ub.ReadBook: "ix_book_read_link_user_book",
        ub.ArchivedBook: "ix_archived_book_user_book",
        ub.KoboSyncedBooks: "ix_kobo_synced_books_user_book",
        ub.Thumbnail: "ix_thumbnail_lookup",
    }
    for model, index_name in expected.items():
        names = {idx.name for idx in model.__table__.indexes}
        assert index_name in names, f"Missing index {index_name} on {model.__tablename__}"


def test_cwa_db_reuses_schema_init_and_recovers_on_file_recreation(tmp_path, monkeypatch):
    """CWA_DB should reconcile schema once per DB inode and re-init if recreated."""
    from cwa_db import CWA_DB

    monkeypatch.setenv("CWA_DB_PATH", str(tmp_path))

    with CWA_DB() as db1:
        db1.update_cwa_settings({"auto_convert_target_format": "kepub"})

    # Second open on the same DB file should reuse cached init and read updated value
    with CWA_DB() as db2:
        assert db2.cwa_settings["auto_convert_target_format"] == "kepub"

    # Deleting the DB file must trigger full re-initialization
    for db_file in tmp_path.glob("cwa.db*"):
        db_file.unlink()

    with CWA_DB() as db3:
        assert db3.cwa_settings["auto_convert_target_format"] == "epub"


def test_requirements_match_dep_check_parser_without_duplicates():
    """requirements.txt lines must be unique and parseable by cps/dep_check.py."""
    dep_re = re.compile(
        r"(.*?)([<=>\s]+)([\d\.]+),?\s?([<=>\s]+)?([\d\.]+)?"
        r"(?:\s?;\s?(?:(python_version)\s?([<=>]+)\s?'([\d\.]+)'|"
        r"(sys_platform)\s?([\!=]+)\s?'([\w]+)'))?"
    )
    seen = {}
    req_lines = (REPO_ROOT / "requirements.txt").read_text(encoding="utf-8").splitlines()
    for idx, raw in enumerate(req_lines, 1):
        line = raw.strip()
        if not line or line.startswith("#") or line.startswith("git"):
            continue
        match = dep_re.match(line)
        assert match and match.group(1) and match.group(2) and match.group(3), (
            f"dep_check regex failed on line {idx}: {line}"
        )
        pkg = match.group(1).strip().lower()
        assert pkg not in seen, f"Duplicate package '{pkg}' on lines {seen[pkg]} and {idx}"
        seen[pkg] = idx
