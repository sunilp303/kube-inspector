import os
from datetime import datetime, timezone

import httpx

SLACK_WEBHOOK_URL = os.getenv("SLACK_WEBHOOK_URL", "")
WEB_UI_URL = os.getenv("WEB_UI_URL", "")


def _severity_emoji(crit: int, warn: int) -> str:
    if crit > 0:
        return ":red_circle:"
    if warn > 0:
        return ":warning:"
    return ":white_check_mark:"


def _layer_label(name: str) -> str:
    return name.replace("-", " ").title()


def build_blocks(scan: dict) -> list:
    summary = scan["summary"]
    layers  = scan["layers"]

    date_str  = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    live_str  = ":satellite: Live" if summary["live_mode"] else ":zzz: Guide-only (no cluster)"
    overall   = _severity_emoji(summary["crit"], summary["warn"])

    blocks = [
        {
            "type": "header",
            "text": {"type": "plain_text", "text": f"🩺 K8s Cluster Health  {overall}"},
        },
        {
            "type": "context",
            "elements": [{"type": "mrkdwn", "text": f"{date_str}  |  {live_str}"}],
        },
        {"type": "divider"},
        {
            "type": "section",
            "fields": [
                {"type": "mrkdwn", "text": f"*Total OK*\n:white_check_mark: {summary['ok']}"},
                {"type": "mrkdwn", "text": f"*Warnings*\n:warning: {summary['warn']}"},
                {"type": "mrkdwn", "text": f"*Critical*\n:red_circle: {summary['crit']}"},
            ],
        },
        {"type": "divider"},
    ]

    # Per-layer status row
    layer_fields = []
    for layer, result in layers.items():
        emoji = _severity_emoji(result["crit"], result["warn"])
        label = _layer_label(layer)
        counts = f"✓{result['ok']} ⚠{result['warn']} ✗{result['crit']}"
        layer_fields.append({"type": "mrkdwn", "text": f"*{label}* {emoji}\n{counts}"})

    blocks.append({"type": "section", "fields": layer_fields})

    # Top issues
    top_issues = summary["crit_lines"] + summary["warn_lines"]
    if top_issues:
        blocks.append({"type": "divider"})
        issue_text = "*Top issues:*\n" + "\n".join(f"• `{line}`" for line in top_issues[:5])
        blocks.append({"type": "section", "text": {"type": "mrkdwn", "text": issue_text}})

    # Link to web UI
    if WEB_UI_URL:
        blocks.append({"type": "divider"})
        blocks.append({
            "type": "actions",
            "elements": [{
                "type": "button",
                "text": {"type": "plain_text", "text": "View Full Report →"},
                "url": WEB_UI_URL,
                "style": "primary",
            }],
        })

    return blocks


def post_report(scan: dict) -> bool:
    if not SLACK_WEBHOOK_URL:
        return False

    payload = {"blocks": build_blocks(scan)}

    try:
        resp = httpx.post(SLACK_WEBHOOK_URL, json=payload, timeout=10)
        return resp.status_code == 200
    except httpx.RequestError:
        return False
