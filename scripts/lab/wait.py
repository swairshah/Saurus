"""One polling helper for the checks."""

import time


def wait_for(pred, timeout=8, interval=.06, desc=None):
    """Return the first truthy ``pred()``; raise TimeoutError after ``timeout`` seconds.

    An exception raised by ``pred`` propagates, so a probe can fail fast.
    """
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = pred()
        if result:
            return result
        time.sleep(interval)
    raise TimeoutError(desc or f"condition not met within {timeout}s")
