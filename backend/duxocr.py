#!/usr/bin/env python3
"""Entry point: python3 backend/duxocr.py <command> ..."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from duxocr.cli import main  # noqa: E402

sys.exit(main())
