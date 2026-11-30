"""Load the committed corpus (data/processed) into an EMPTY database, for CI where the PDFs are
not available. No text is generated: chunks and document reports are read as committed.

Usage (from backend/):  uv run python -m tests.seed_db
"""

import asyncio

from sqlalchemy import func, select

from app.db.models import Chunk
from app.db.session import SessionLocal, engine
from app.ingest.pipeline import DocReport, corpus_version, load_manifest
from app.services import ingest_service as ing


async def main() -> None:
    chunks = ing.read_jsonl()
    reports = [DocReport.model_validate(r) for r in ing.read_reports_json().values()]
    entries = load_manifest(ing.MANIFEST)
    async with SessionLocal() as session:
        existing = await session.scalar(select(func.count()).select_from(Chunk))
        if existing:
            await engine.dispose()
            raise SystemExit(f"database already holds {existing} chunks; refusing to overwrite")
        await ing.persist(session, entries, reports, chunks, corpus_version(chunks))
    await engine.dispose()
    print(f"seeded {len(chunks)} chunks from {len(entries)} documents")


if __name__ == "__main__":
    asyncio.run(main())
