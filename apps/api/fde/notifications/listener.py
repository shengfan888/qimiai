import asyncio
import logging

import psycopg

from fde.core.config import settings
from fde.notifications.routes import wakeup


async def listen():
    """One LISTEN connection per API process; durable polling always remains authoritative."""
    dsn = settings.database_url.replace("postgresql+psycopg://", "postgresql://", 1)
    while True:
        try:
            async with await psycopg.AsyncConnection.connect(dsn, autocommit=True) as conn:
                await conn.execute("LISTEN fde_events")
                async for _ in conn.notifies():
                    wakeup.set()
        except asyncio.CancelledError:
            raise
        except Exception:
            logging.getLogger(__name__).warning("event_listener_disconnected")
            await asyncio.sleep(5)
