import logging
import os

from apscheduler.schedulers.asyncio import AsyncIOScheduler

from slack_reporter import post_report
from triage_runner import run_all

log = logging.getLogger(__name__)

_scheduler: AsyncIOScheduler | None = None


def _parse_schedule(s: str) -> tuple[int, int]:
    """Parse 'HH:MM' → (hour, minute)."""
    try:
        h, m = s.strip().split(":")
        return int(h), int(m)
    except (ValueError, AttributeError):
        log.warning("Invalid SLACK_SCHEDULE %r — defaulting to 09:00", s)
        return 9, 0


async def _daily_report_job():
    log.info("Running scheduled cluster scan...")
    try:
        result = run_all()
        ok = post_report(result)
        log.info("Slack report posted: %s", "ok" if ok else "failed (check SLACK_WEBHOOK_URL)")
    except Exception as e:
        log.error("Scheduled scan failed: %s", e)


def start_scheduler():
    global _scheduler

    schedule_str = os.getenv("SLACK_SCHEDULE", "09:00")
    hour, minute = _parse_schedule(schedule_str)

    _scheduler = AsyncIOScheduler()
    _scheduler.add_job(
        _daily_report_job,
        trigger="cron",
        hour=hour,
        minute=minute,
        id="daily_slack_report",
        replace_existing=True,
    )
    _scheduler.start()
    log.info("Scheduler started — daily Slack report at %02d:%02d UTC", hour, minute)


def stop_scheduler():
    if _scheduler and _scheduler.running:
        _scheduler.shutdown(wait=False)
