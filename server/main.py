import asyncio
import logging
import os
from contextlib import asynccontextmanager
from pathlib import Path

from dotenv import load_dotenv
from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

load_dotenv()  # loads .env if present

from scheduler import start_scheduler, stop_scheduler
from slack_reporter import post_report
from triage_runner import get_cache, run_all, run_layer

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger(__name__)

STATIC_DIR = Path(__file__).parent / "static"


@asynccontextmanager
async def lifespan(app: FastAPI):
    # Warm cache in background so first web UI load is instant
    asyncio.get_event_loop().run_in_executor(None, run_all)

    if os.getenv("SLACK_WEBHOOK_URL"):
        start_scheduler()
    else:
        log.info("SLACK_WEBHOOK_URL not set — Slack scheduler disabled")

    yield

    stop_scheduler()


app = FastAPI(title="k8s-triage", lifespan=lifespan)
app.mount("/static", StaticFiles(directory=STATIC_DIR), name="static")


@app.get("/", include_in_schema=False)
def index():
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/api/scan")
def scan(
    layer: str = Query(default="all", description="all | control-plane | nodes | workloads | network"),
    namespace: str = Query(default=None, description="Scope to a specific namespace"),
):
    if layer == "all":
        return run_all(namespace=namespace)
    if layer not in ("control-plane", "nodes", "workloads", "network"):
        raise HTTPException(status_code=400, detail=f"Unknown layer: {layer}")
    return run_layer(layer, namespace=namespace)


@app.get("/api/cache")
def cache():
    result = get_cache()
    if result is None:
        # Nothing cached yet — run synchronously
        return run_all()
    return result


@app.post("/api/slack/trigger")
def slack_trigger():
    if not os.getenv("SLACK_WEBHOOK_URL"):
        raise HTTPException(status_code=503, detail="SLACK_WEBHOOK_URL not configured")
    result = get_cache() or run_all()
    ok = post_report(result)
    if not ok:
        raise HTTPException(status_code=502, detail="Slack webhook POST failed")
    return {"status": "sent"}


if __name__ == "__main__":
    import uvicorn
    uvicorn.run("main:app", host="0.0.0.0", port=8000, reload=False)
