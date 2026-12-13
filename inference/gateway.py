"""Private, CPU-only inference gateway for the first deployment gate."""

import hashlib
import hmac
import os
import re
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Annotated

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from starlette.responses import JSONResponse


def load_token_digest() -> bytes:
    path = os.environ.get("RESPEAK_TOKEN_DIGEST_FILE")
    if not path:
        raise RuntimeError("RESPEAK_TOKEN_DIGEST_FILE is required")
    try:
        value = Path(path).read_text(encoding="ascii").removesuffix("\n")
    except (OSError, UnicodeError):
        raise RuntimeError("Could not read the gateway token digest file") from None
    if not re.fullmatch(r"[0-9a-fA-F]{64}", value):
        raise RuntimeError("Gateway token digest must be 64 hexadecimal characters")
    return bytes.fromhex(value)


@asynccontextmanager
async def lifespan(app: FastAPI):
    app.state.token_digest = load_token_digest()
    yield


bearer = HTTPBearer(auto_error=False)


async def require_token(
    request: Request,
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)],
) -> None:
    if credentials and len(request.headers.getlist("authorization")) == 1:
        presented = hashlib.sha256(credentials.credentials.encode("utf-8")).digest()
        if hmac.compare_digest(presented, request.app.state.token_digest):
            return
    raise HTTPException(
        status_code=401,
        detail="Unauthorized",
        headers={"WWW-Authenticate": "Bearer"},
    )


app = FastAPI(
    lifespan=lifespan,
    dependencies=[Depends(require_token)],
    docs_url=None,
    redoc_url=None,
    openapi_url=None,
    redirect_slashes=False,
)


@app.get("/health/live")
async def live():
    return {"status": "live"}


@app.get("/health/ready")
async def ready():
    return JSONResponse(status_code=503, content={"status": "unavailable", "reason": "no_models_ready"})


@app.get("/v1/models")
async def models():
    return {"object": "list", "data": []}
