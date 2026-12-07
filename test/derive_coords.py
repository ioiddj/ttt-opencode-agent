#!/usr/bin/env python3
"""Derive 0-based --exec click coordinates from a TTT screenshot text file.

Usage: derive_coords.py <screenshot-file> <label> [fallback-x fallback-y]
Prints "x y" for the cell just inside the label text.
"""
import sys

path, label = sys.argv[1], sys.argv[2]
fallback = sys.argv[3:5] or ["10", "29"]
lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
for row, line in enumerate(lines):
    col = line.find(label)
    if col >= 0:
        print(f"{col + 1} {row}")
        sys.exit(0)
print(" ".join(fallback))
