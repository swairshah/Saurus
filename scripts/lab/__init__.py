"""Shared helpers for the end-to-end checks in scripts/.

The checks are plain scripts run as ``python3 scripts/check_x.py``, which puts
``scripts/`` first on ``sys.path``, so ``from lab.server import endpoint`` works
without installation. Nothing here asserts product behaviour.

    lab.server   binary locations, the disposable server, skip/require_rex
    lab.bridge   the ``saurus bridge`` JSON-lines client
    lab.net      a delaying, metering Unix-socket proxy
    lab.desktop  disposable copies of the Mac apps and their windows
    lab.wait     the polling helper

``compare``, ``reverse``, ``check_remote_latency``, ``check_rex_desktop`` and
``check_session_traffic`` re-export these names for existing imports.
"""
