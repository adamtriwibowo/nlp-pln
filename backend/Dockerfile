# API image. Build context is the repository root (configs/ lives outside backend/):
#   docker build -f backend/Dockerfile -t k2rag-api .
# The app resolves data/, configs/, runs/ and docs/ relative to /srv, so keep that layout.
FROM ghcr.io/astral-sh/uv:0.11.18 AS uv

FROM python:3.12-slim
COPY --from=uv /uv /usr/local/bin/uv
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    PYTHONUNBUFFERED=1 \
    PATH=/srv/backend/.venv/bin:$PATH

WORKDIR /srv/backend
# dependencies first, so code changes do not reinstall them
COPY backend/pyproject.toml backend/uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project

COPY backend/ ./
RUN uv sync --frozen --no-dev
COPY configs/ /srv/configs/

# data/ and runs/ are bind-mounted in production; docs/ receives the regenerated ingest report
RUN useradd --uid 1000 --create-home app \
    && mkdir -p /srv/data /srv/runs /srv/docs \
    && chown app:app /srv/data /srv/runs /srv/docs
USER app

EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=10s --start-period=20s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/api/health', timeout=8)"]
# one worker: the rate limiter and the admin job queue are in memory
CMD ["uvicorn", "app.api.main:app", "--host", "0.0.0.0", "--port", "8000"]
