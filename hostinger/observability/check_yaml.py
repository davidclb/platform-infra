#!/usr/bin/env python3
"""Syntax-check every YAML/JSON config the observability stack mounts.

Run by CI (observability:yaml-lint) and locally:
    python3 hostinger/observability/check_yaml.py
"""
import glob
import json
import sys

import yaml

bad = 0
for f in glob.glob("hostinger/observability/**/*.y*ml", recursive=True) + glob.glob(
    "secrets/hostinger-observability/*.yaml"
):
    try:
        yaml.safe_load(open(f))
    except Exception as e:
        print("YAML FAIL", f, e)
        bad = 1
for f in glob.glob("hostinger/observability/**/*.json", recursive=True):
    try:
        json.load(open(f))
    except Exception as e:
        print("JSON FAIL", f, e)
        bad = 1
print("ALL OK" if not bad else "FAILURES")
sys.exit(bad)
