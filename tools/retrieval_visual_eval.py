#!/usr/bin/env python3
"""Build and score blinded visual judgements for a preregistered retrieval holdout.

This tool deliberately separates collection from judgement.  ``build`` reads two
already-collected result files, pools and de-duplicates their top three assets per
query, then produces one stable-random anonymous label per image.  The public
sheet never contains provider, title, rank, or version.  Do not open the private
map until all P/N/U labels have been recorded.

Expected input is JSON with a ``queries`` array (or a top-level array). Each item
has ``id``/``query`` and a ranked ``results``/``items`` array. Image fields may be
``preview_url``, ``previewUrl``, ``thumbnail``, ``thumbnail_url``, ``image_url``,
or ``url``. Other fields are retained only in the private map.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import html
import json
import os
import random
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_HOLDOUT = ROOT / "docs" / "experiments" / "retrieval-policy-holdout.json"
TRUSTED_THUMBNAIL_HOSTS = {
    "search.pstatic.net", "mblogthumb-phinf.pstatic.net", "phinf.pstatic.net",
    "ssl.pstatic.net", "blogthumb.pstatic.net",
}
MAX_IMAGE_BYTES = 3 * 1024 * 1024
TIMEOUT_SECONDS = 8


def read_json(path: Path) -> Any:
    with path.open(encoding="utf-8") as f:
        return json.load(f)


def rows(doc: Any) -> list[dict[str, Any]]:
    if isinstance(doc, list):
        return [x for x in doc if isinstance(x, dict)]
    for key in ("queries", "results", "runs"):
        value = doc.get(key) if isinstance(doc, dict) else None
        if isinstance(value, list):
            return [x for x in value if isinstance(x, dict)]
    raise ValueError("expected a top-level array or an object containing queries/results/runs")


def get_results(row: dict[str, Any]) -> list[dict[str, Any]]:
    for key in ("top3", "results", "items", "assets", "ranked", "top_results"):
        value = row.get(key)
        if isinstance(value, list):
            return [x for x in value if isinstance(x, dict)]
    return []


def get_image(item: dict[str, Any]) -> str | None:
    for key in ("preview_url", "previewUrl", "thumbnail_url", "thumbnail", "image_url", "imageUrl", "url"):
        value = item.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    return None


def record_evidence(item: dict[str, Any]) -> str | None:
    """Return contextual record text, never a provider/title field.

    This is intentionally a narrow, opt-in fallback for holdout rubrics that
    specifically allow caption/source confirmation. It avoids fields such as
    title, source, URL, rank and provider so it cannot reveal run identity.
    """
    for key in ("evidence", "caption", "snippet", "description", "source_context", "provenance"):
        value = item.get(key)
        if isinstance(value, str) and value.strip():
            return re.sub(r"https?://\\S+", "[link removed]", value.strip())[:500]
    return None


def canonical_url(value: str) -> str:
    p = urllib.parse.urlsplit(value)
    # Fragment never identifies the image. Keep query parameters because many
    # thumbnail endpoints require them and can return different crops.
    return urllib.parse.urlunsplit((p.scheme.lower(), p.netloc.lower(), p.path, p.query, ""))


def row_id(row: dict[str, Any]) -> str | None:
    for key in ("id", "query_id", "queryId"):
        value = row.get(key)
        if value is not None:
            return str(value)
    return None


def provider_status(row: dict[str, Any]) -> str:
    """Normalize replay provider status without inferring availability."""
    for key in ("providerStatus", "provider_status", "status"):
        value = row.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip().lower()
    return "unknown"


def safe_image_name(label: str, url: str) -> str:
    ext = Path(urllib.parse.urlsplit(url).path).suffix.lower()
    if ext not in {".jpg", ".jpeg", ".png", ".gif", ".webp"}:
        ext = ".img"
    return f"{label}{ext}"


def download_trusted(url: str, target: Path) -> str:
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != "https" or (parsed.hostname or "").lower() not in TRUSTED_THUMBNAIL_HOSTS:
        return "not-downloaded: untrusted-host"
    request = urllib.request.Request(url, headers={"User-Agent": "meme-searcher-eval/1.0"})
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as response:
            length = response.headers.get("Content-Length")
            if length and int(length) > MAX_IMAGE_BYTES:
                return "not-downloaded: too-large"
            content = response.read(MAX_IMAGE_BYTES + 1)
            if len(content) > MAX_IMAGE_BYTES:
                return "not-downloaded: too-large"
            content_type = response.headers.get_content_type()
            if not content_type.startswith("image/"):
                return "not-downloaded: non-image"
            target.write_bytes(content)
            return "downloaded"
    except (urllib.error.URLError, TimeoutError, ValueError, OSError) as exc:
        return f"not-downloaded: {type(exc).__name__}"


def slug(text: str) -> str:
    return re.sub(r"[^a-zA-Z0-9_-]+", "-", text).strip("-") or "query"


def rasterize_sheets(out: Path, edge_value: str) -> None:
    """Rasterize existing public query pages; never reads the private map."""
    edge = Path(edge_value)
    if not edge.is_file():
        raise ValueError(f"Edge executable not found: {edge}")
    pages = sorted(out.glob("q*.html"))
    if len(pages) != 12:
        raise ValueError(f"expected 12 public q*.html pages, found {len(pages)}")
    for page in pages:
        target = page.with_suffix(".png")
        profile = out / ".edge-raster-profile" / page.stem
        profile.mkdir(parents=True, exist_ok=True)
        completed = subprocess.run([str(edge), "--headless=new", "--no-first-run", "--disable-gpu", "--hide-scrollbars", f"--user-data-dir={profile}", "--window-size=1100,900", f"--screenshot={target.resolve()}", page.resolve().as_uri()], capture_output=True, text=False, timeout=60)
        if completed.returncode:
            detail = (completed.stderr or b"").decode("utf-8", errors="replace")[-500:]
            raise RuntimeError(f"Edge rasterization failed for {page.stem}: {detail}")
    print(f"Rasterized {len(pages)} local query sheets.")


def build(args: argparse.Namespace) -> None:
    holdout = read_json(Path(args.holdout))
    criteria = {str(q["id"]): q for q in holdout["queries"]}
    baseline_rows = {row_id(x): x for x in rows(read_json(Path(args.baseline))) if row_id(x)}
    candidate_rows = {row_id(x): x for x in rows(read_json(Path(args.candidate))) if row_id(x)}
    expected = set(criteria)
    for name, supplied in (("baseline", baseline_rows), ("candidate", candidate_rows)):
        missing, unexpected = expected - set(supplied), set(supplied) - expected
        if missing or unexpected:
            raise ValueError(f"{name} query IDs do not match preregistered holdout; missing={sorted(missing)}, unexpected={sorted(unexpected)}")

    out = Path(args.output)
    images = out / "images"
    out.mkdir(parents=True, exist_ok=True)
    images.mkdir(exist_ok=True)
    seed = args.seed or os.urandom(24).hex()
    pool: dict[str, list[dict[str, Any]]] = {}
    private: dict[str, Any] = {"seed": seed, "holdout": str(Path(args.holdout)), "labels": {}, "arms": {}}
    public: list[dict[str, Any]] = []

    for qid, criterion in criteria.items():
        unique: dict[str, dict[str, Any]] = {}
        private["arms"][qid] = {}
        for version, row in (("baseline", baseline_rows[qid]), ("candidate", candidate_rows[qid])):
            top3 = get_results(row)[:3]
            arm = {"provider_status": provider_status(row), "result_count": len(top3), "missing_preview_count": 0, "empty": not top3}
            private["arms"][qid][version] = arm
            for rank, item in enumerate(top3, start=1):
                image = get_image(item)
                if not image:
                    arm["missing_preview_count"] += 1
                    continue
                key = canonical_url(image)
                entry = unique.setdefault(key, {"url": image, "origins": [], "evidence": []})
                entry["origins"].append({"version": version, "rank": rank, "title": item.get("title"), "source": item.get("source")})
                evidence = record_evidence(item)
                if evidence and evidence not in entry["evidence"]:
                    entry["evidence"].append(evidence)
        entries = list(unique.values())
        # Stable per-query shuffle prevents run order and output order from
        # becoming a proxy for a version or rank.
        random.Random(hashlib.sha256(f"{seed}:{qid}".encode()).digest()).shuffle(entries)
        public_items: list[dict[str, str]] = []
        for i, entry in enumerate(entries, start=1):
            label = f"{qid.upper()}-{i:02d}"
            local = None
            status = "remote"
            if args.download:
                filename = safe_image_name(label, entry["url"])
                status = download_trusted(entry["url"], images / filename)
                if status == "downloaded":
                    local = f"images/{filename}"
            # Offline judging never falls back to a remote request. A local
            # SVG preserves the anonymous label and makes absence explicit.
            src = local or "images/unavailable.svg" if args.download else entry["url"]
            public_item = {"label": label, "src": src, "status": status}
            if args.include_rubric_provenance and ("캡션" in criterion["positive"] or "출처" in criterion["positive"]):
                public_item["evidence"] = entry["evidence"]
            public_items.append(public_item)
            private["labels"][label] = {"query_id": qid, "url": entry["url"], "origins": entry["origins"], "download": status}
        public.append({"id": qid, "intent": criterion["intent"], "query": criterion["query"],
                       "positive": criterion["positive"], "negative": criterion["negative"],
                       "allows_record_evidence": ("캡션" in criterion["positive"] or "출처" in criterion["positive"]),
                       "items": public_items})

    # Do not place source/title/origin/version/rank into either HTML or its data.
    public_json = json.dumps(public, ensure_ascii=False).replace("</", "<\\/")
    unavailable = '''<svg xmlns="http://www.w3.org/2000/svg" width="520" height="360"><rect width="100%" height="100%" fill="#e5e7eb"/><text x="50%" y="50%" text-anchor="middle" dominant-baseline="middle" font-family="sans-serif" fill="#4b5563">unavailable asset</text></svg>'''
    (images / "unavailable.svg").write_text(unavailable, encoding="utf-8")
    html_rows = []
    for query in public:
        cards = []
        for item in query["items"]:
            evidence = ""
            if args.include_rubric_provenance and query["allows_record_evidence"] and item.get("evidence"):
                evidence = "<details><summary>Anonymous record evidence</summary>" + "<br>".join(html.escape(x) for x in item["evidence"]) + "</details>"
            cards.append(f'''<figure><img loading="lazy" src="{html.escape(item["src"], quote=True)}" alt="{item["label"]}"><figcaption>{item["label"]} <small>{html.escape(item["status"])}</small></figcaption>{evidence}</figure>''')
        html_rows.append(f'''<section><h2>{html.escape(query["id"])} · {html.escape(query["query"])}</h2><p><b>Positive:</b> {html.escape(query["positive"])}</p><p><b>Negative:</b> {html.escape(query["negative"])}</p><div class="grid">{''.join(cards) or '<p>No visual asset available.</p>'}</div></section>''')
    header = '''<!doctype html><meta charset="utf-8"><title>Blinded retrieval visual evaluation</title>
<style>body{font-family:system-ui,sans-serif;margin:24px;background:#f4f5f7}section{background:white;padding:18px;margin:20px 0;border-radius:10px}h2{margin-top:0}.grid{display:flex;gap:16px;flex-wrap:wrap}figure{margin:0;width:260px}img{width:260px;height:180px;object-fit:contain;background:#eee}figcaption{font-weight:700}small{font-weight:400;color:#666}</style>
<h1>Blinded visual evaluation</h1><p>Label every asset P (acceptable), N (not acceptable), or U (unjudgeable). Do not inspect <code>blind_map.json</code> until labels are complete.</p>'''
    page = header + ''.join(html_rows)
    (out / "index.html").write_text(page, encoding="utf-8")
    # Individual pages make each query independently rasterizable and prevent
    # visual fatigue/scrolling from changing what the judge sees.
    for query, row_html in zip(public, html_rows):
        (out / f"{slug(query['id'])}.html").write_text(header + row_html, encoding="utf-8")
    (out / "public_sheet.json").write_text(json.dumps(public, ensure_ascii=False, indent=2), encoding="utf-8")
    (out / "blind_map.json").write_text(json.dumps(private, ensure_ascii=False, indent=2), encoding="utf-8")
    with (out / "labels.csv").open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f); writer.writerow(["label", "judgement", "reason"])
        for query in public:
            for item in query["items"]: writer.writerow([item["label"], "", ""])
    print(f"Wrote blinded sheet for {len(public)} queries / {len(private['labels'])} unique assets: {out / 'index.html'}")
    print("Keep blind_map.json closed until all labels.csv judgements are final.")
    if args.edge:
        rasterize_sheets(out, args.edge)


def score(args: argparse.Namespace) -> None:
    out = Path(args.output)
    private = read_json(out / "blind_map.json")
    with (out / "labels.csv").open(encoding="utf-8", newline="") as f:
        labels = {r["label"]: r for r in csv.DictReader(f)}
    per_query: dict[str, dict[str, Any]] = {}
    for label, info in private["labels"].items():
        judgement = labels.get(label, {}).get("judgement", "").strip().upper()
        if judgement not in {"P", "N", "U"}: judgement = "U"
        q = per_query.setdefault(info["query_id"], {"baseline": [], "candidate": [], "unjudgeable": 0})
        if judgement == "U": q["unjudgeable"] += 1
        for origin in info["origins"]:
            q[origin["version"]].append(judgement)
    report = []
    for qid, arms in sorted(private["arms"].items()):
        values = per_query.get(qid, {"baseline": [], "candidate": [], "unjudgeable": 0})
        arm_status = {}
        for arm_name in ("baseline", "candidate"):
            judgements, meta = values[arm_name], arms[arm_name]
            # H = one or more acceptable visual assets, M = complete observed
            # set with no acceptable asset, U = unavailable/partially unseen.
            if "P" in judgements:
                arm_status[arm_name] = "H"
            elif meta.get("provider_status", "unknown") != "ok":
                arm_status[arm_name] = "U"
            elif meta["empty"]:
                arm_status[arm_name] = "M"
            elif meta["missing_preview_count"] or not judgements or "U" in judgements:
                arm_status[arm_name] = "U"
            else:
                arm_status[arm_name] = "M"
        b, c = arm_status["baseline"], arm_status["candidate"]
        outcome = "unavailable" if "U" in (b, c) else ("tie" if b == c else ("candidate-win" if c == "H" else "baseline-win"))
        report.append({"query_id": qid, "baseline": b, "candidate": c, "paired": f"{b}/{c}",
                       "outcome": outcome, "arms": arms, "unjudgeable_assets": values["unjudgeable"]})
    counts = {key: sum(x["outcome"] == key for x in report) for key in ("candidate-win", "baseline-win", "tie", "unavailable")}
    result = {"metric": "Per-query one or more visually acceptable assets among first 3", "codes": {"H": "at least one acceptable", "M": "complete observed no acceptable", "U": "unavailable or unjudgeable"}, "counts": counts, "queries": report}
    (out / "scored.json").write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=2))


def rasterize(args: argparse.Namespace) -> None:
    rasterize_sheets(Path(args.output), args.edge)


def refresh_arm_status(args: argparse.Namespace) -> None:
    """Update only private arm availability metadata after frozen labelling."""
    out = Path(args.output)
    private_path = out / "blind_map.json"
    private = read_json(private_path)
    for version, path in (("baseline", Path(args.baseline)), ("candidate", Path(args.candidate))):
        supplied = {row_id(x): x for x in rows(read_json(path)) if row_id(x)}
        expected = set(private["arms"])
        if set(supplied) != expected:
            raise ValueError(f"{version} query IDs do not match existing blind map")
        for qid, row in supplied.items():
            top3 = get_results(row)[:3]
            private["arms"][qid][version] = {"provider_status": provider_status(row), "result_count": len(top3), "missing_preview_count": sum(1 for item in top3 if not get_image(item)), "empty": not top3}
    private_path.write_text(json.dumps(private, ensure_ascii=False, indent=2), encoding="utf-8")
    print("Refreshed provider-status arm metadata; labels and anonymous asset mapping unchanged.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(required=True)
    p = sub.add_parser("build", help="pool, anonymize, and render a contact sheet")
    p.add_argument("--baseline", required=True, help="pre-collected baseline JSON")
    p.add_argument("--candidate", required=True, help="pre-collected candidate JSON")
    p.add_argument("--holdout", default=str(DEFAULT_HOLDOUT))
    p.add_argument("--output", default=str(ROOT / "build" / "retrieval-policy-eval" / "blind"))
    p.add_argument("--seed", help="recorded randomization seed (default: secure random)")
    p.add_argument("--download", action="store_true", help="download only HTTPS thumbnails from allowlisted public Naver hosts; sheet then uses no remote images")
    p.add_argument("--include-rubric-provenance", action="store_true", help="show anonymous record context only for rubrics explicitly permitting caption/source evidence")
    p.add_argument("--edge", help="optional msedge.exe path; rasterize each local blinded query page to PNG")
    p.set_defaults(func=build)
    p = sub.add_parser("score", help="unblind only after labels.csv is final")
    p.add_argument("--output", default=str(ROOT / "build" / "retrieval-policy-eval" / "blind"))
    p.set_defaults(func=score)
    p = sub.add_parser("rasterize", help="rasterize existing public blinded query pages only")
    p.add_argument("--output", default=str(ROOT / "build" / "retrieval-policy-eval" / "blind"))
    p.add_argument("--edge", required=True, help="msedge.exe path")
    p.set_defaults(func=rasterize)
    p = sub.add_parser("refresh-arm-status", help="refresh only provider-status arm metadata after frozen labels")
    p.add_argument("--baseline", required=True)
    p.add_argument("--candidate", required=True)
    p.add_argument("--output", default=str(ROOT / "build" / "retrieval-policy-eval" / "blind"))
    p.set_defaults(func=refresh_arm_status)
    args = parser.parse_args(); args.func(args)


if __name__ == "__main__":
    main()
