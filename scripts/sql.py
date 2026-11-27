#!/usr/bin/env python3
"""Tiny sqlite3 query helper: scripts/sql.py [--public] "SELECT ..." """
import sqlite3, sys
args = sys.argv[1:]
db = "data/catalog/catalog.sqlite" if args and args[0] == "--public" else ".local/catalog.sqlite"
if args and args[0] == "--public":
    args = args[1:]
con = sqlite3.connect(db)
for row in con.execute(" ".join(args)):
    print(" | ".join("" if v is None else str(v) for v in row))
