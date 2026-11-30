import signal
import threading

from fde.core.db import SessionLocal, load_models
from fde.notifications.service import dispatch_batch


def main():
    load_models()
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    while not stop.is_set():
        with SessionLocal.begin() as db:
            count = dispatch_batch(db)
        if not count:
            stop.wait(0.5)


if __name__ == "__main__":
    main()
