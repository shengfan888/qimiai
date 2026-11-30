import argparse
import logging
import signal
import threading

from fde.core.db import SessionLocal, load_models
from fde.core.errors import Problem
from fde.processing.service import claim, complete, fail, heartbeat

log = logging.getLogger(__name__)


def run_once(queue="general"):
    with SessionLocal.begin() as db:
        job = claim(db, queue)
    if not job:
        return False
    done = threading.Event()

    def renew():
        while not done.wait(20):
            try:
                with SessionLocal.begin() as db:
                    if not heartbeat(db, job["id"], job["lease_token"]):
                        return
            except Exception:
                log.warning("job_heartbeat_failed job_id=%s", job["id"])
                return

    thread = threading.Thread(target=renew, daemon=True)
    thread.start()
    try:
        with SessionLocal.begin() as db:
            # Computation must not hold the project policy lock and delay revocation.
            # complete() reauthorizes all accessed resources under locks before commit.
            db.info["write"] = False
            db.info["job_id"] = job["id"]
            db.info["job_token"] = job["lease_token"]
            if job["kind"].startswith("maintenance."):
                from fde.processing.maintenance import handle_job
            elif job["kind"].startswith("plugin."):
                from fde.plugins.service import handle_job
            else:
                from fde.ingestion.service import handle_job
            result = handle_job(db, job)
            complete(db, job["id"], job["lease_token"], result)
    except Exception as exc:
        code = exc.code if isinstance(exc, Problem) else "processing_failed"
        permanent = isinstance(exc, Problem) and exc.status in {401, 403, 404, 409, 410, 422}
        with SessionLocal.begin() as db:
            fail(db, job["id"], job["lease_token"], code, permanent=permanent)
        # Never log parser inputs, provider bodies, credential values or document text.
        log.warning("job_failed job_id=%s code=%s", job["id"], code)
    finally:
        done.set()
        thread.join(timeout=1)
    return True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--queue", default="general")
    parser.add_argument("--once", action="store_true")
    args = parser.parse_args()
    load_models()
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    while not stop.is_set():
        worked = run_once(args.queue)
        if args.once:
            return
        if not worked:
            stop.wait(1)


if __name__ == "__main__":
    main()
