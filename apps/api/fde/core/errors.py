from fastapi import Request
from fastapi.responses import JSONResponse


class Problem(Exception):
    def __init__(self, status: int, code: str, detail: str, *, headers=None, **extra):
        self.status = status
        self.code = code
        self.detail = detail
        self.extra = extra
        self.headers = headers or {}
        super().__init__(detail)


async def problem_handler(request: Request, exc: Problem):
    correlation_id = getattr(request.state, "correlation_id", None)
    return JSONResponse(
        status_code=exc.status,
        media_type="application/problem+json",
        headers={"Cache-Control": "no-store", **exc.headers,
                 **({"X-Correlation-ID": correlation_id} if correlation_id else {})},
        content={"type": f"urn:fde:problem:{exc.code}", "status": exc.status,
                 "code": exc.code, "detail": exc.detail,
                 "correlation_id": correlation_id, **exc.extra},
    )
