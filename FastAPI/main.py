"""Self-hosted CQUT schedule notice service."""

from contextlib import asynccontextmanager

from fastapi import FastAPI

from FastAPI.exam_queries import ExamWorkerPool
from FastAPI.jwxt_automation import router as jwxt_router
from FastAPI.service_common import install_service_common


@asynccontextmanager
async def lifespan(app: FastAPI):
    workers = ExamWorkerPool()
    app.state.exam_workers = workers
    try:
        yield
    finally:
        workers.close()


app = FastAPI(title="CQUT Helper API", version="1.0.0", lifespan=lifespan)
install_service_common(app)
app.include_router(jwxt_router)


@app.get("/health")
def health() -> dict[str, object]:
    return {"status": "ok", "ready": True}
