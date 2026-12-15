#!/usr/bin/env python3
# SPDX-License-Identifier: MIT

"""Resolve latest official PostgreSQL 18/19 Docker Hub tags and check publish status."""

from __future__ import annotations

import argparse
from datetime import datetime
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request


DEFAULT_PG_TAGS: dict[int, str] = {
    18: "18.7-bookworm",
    19: "19.0-bookworm",
}

MIN_PG_MINOR: dict[int, int] = {
    18: 7,
    19: 0,
}


def fetch_json(
    url: str,
    timeout: float = 15.0,
    bearer_token: str = "",
) -> dict[str, object] | None:
    headers = {"Accept": "application/json", "User-Agent": "pggql-ci/1.0"}
    if bearer_token:
        headers["Authorization"] = f"Bearer {bearer_token}"
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            if isinstance(data, dict):
                return data
    except (urllib.error.URLError, TimeoutError, ValueError, OSError):
        return None
    return None


def get_dockerhub_jwt() -> str:
    username = os.environ.get("DOCKERHUB_USER", "").strip()
    secret = os.environ.get("DOCKERHUB_TOKEN", "").strip()
    if not username or not secret:
        return ""
    body = json.dumps({"identifier": username, "secret": secret}).encode("utf-8")
    req = urllib.request.Request(
        "https://hub.docker.com/v2/auth/token",
        data=body,
        headers={
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "pggql-ci/1.0",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=15.0) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            if isinstance(data, dict):
                token = data.get("access_token") or data.get("token")
                if isinstance(token, str):
                    return token
    except (urllib.error.URLError, TimeoutError, ValueError, OSError):
        return ""
    return ""


def resolve_latest_pg_tag(
    major: int,
    distro: str = "bookworm",
    override_tag: str = "",
) -> dict[str, str]:
    if override_tag:
        version = override_tag.split("-", 1)[0]
        return {
            "major": str(major),
            "version": version,
            "tag": override_tag,
            "image": f"docker.io/library/postgres:{override_tag}",
            "digest": "",
            "last_updated": "",
        }

    pattern = re.compile(rf"^{major}\.(\d+)-{re.escape(distro)}$")
    min_minor = MIN_PG_MINOR.get(major, 0)
    best_minor = -1
    best_entry: dict[str, str] | None = None

    url = (
        "https://hub.docker.com/v2/repositories/library/postgres/tags"
        f"?page_size=100&name={major}."
    )
    payload = fetch_json(url)
    results = payload.get("results") if payload else None
    if isinstance(results, list):
        for item in results:
            if not isinstance(item, dict):
                continue
            name = item.get("name")
            if not isinstance(name, str):
                continue
            match = pattern.match(name)
            if not match:
                continue
            minor = int(match.group(1))
            if minor < min_minor:
                continue
            if minor > best_minor:
                best_minor = minor
                best_entry = {
                    "major": str(major),
                    "version": f"{major}.{minor}",
                    "tag": name,
                    "image": f"docker.io/library/postgres:{name}",
                    "digest": str(item.get("digest") or ""),
                    "last_updated": str(item.get("last_updated") or ""),
                }

    if best_entry is not None:
        return best_entry

    fallback_tag = DEFAULT_PG_TAGS[major]
    fallback_version = fallback_tag.split("-", 1)[0]
    return {
        "major": str(major),
        "version": fallback_version,
        "tag": fallback_tag,
        "image": f"docker.io/library/postgres:{fallback_tag}",
        "digest": "",
        "last_updated": "",
    }


def normalize_pggql_version(raw: str) -> str:
    cleaned = raw.strip()
    if cleaned.startswith("refs/tags/"):
        cleaned = cleaned[len("refs/tags/") :]
    if cleaned.startswith("pggql-"):
        cleaned = cleaned[len("pggql-") :]
    elif cleaned.startswith("v") and len(cleaned) > 1 and cleaned[1].isdigit():
        cleaned = cleaned[1:]
    return cleaned


def detect_pggql_version(explicit_version: str = "") -> str:
    if explicit_version:
        return normalize_pggql_version(explicit_version)

    ref_type = os.environ.get("GITHUB_REF_TYPE", "")
    ref_name = os.environ.get("GITHUB_REF_NAME", "")
    if ref_type == "tag" and ref_name:
        return normalize_pggql_version(ref_name)

    git_version_sort = [
        "git",
        "-c",
        "versionsort.suffix=-alpha",
        "-c",
        "versionsort.suffix=-beta",
        "-c",
        "versionsort.suffix=-rc",
    ]

    try:
        out = subprocess.check_output(
            [*git_version_sort, "tag", "--points-at", "HEAD", "--sort=-v:refname"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        if not out:
            out = subprocess.check_output(
                [*git_version_sort, "tag", "--list", "pggql-*", "v*.*.*", "--sort=-v:refname"],
                text=True,
                stderr=subprocess.DEVNULL,
            ).strip()
        if out:
            first_tag = out.splitlines()[0].strip()
            if first_tag:
                return normalize_pggql_version(first_tag)
    except (subprocess.SubprocessError, OSError):
        pass

    try:
        with open("pg_gql.control", "r", encoding="utf-8") as ctrl:
            for line in ctrl:
                if line.strip().startswith("default_version"):
                    parts = line.split("=", 1)[1].strip().strip("'\"")
                    if parts:
                        return parts
    except OSError:
        pass

    return "1.0.0"


def parse_iso_timestamp(value: str) -> datetime | None:
    if not value:
        return None
    normalized = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        return datetime.fromisoformat(normalized)
    except ValueError:
        return None


def check_needs_publish(
    dockerhub_repo: str,
    target_tag: str,
    upstream_last_updated: str,
    force: bool,
    bearer_token: str = "",
) -> bool:
    if force or not dockerhub_repo:
        return True
    encoded_tag = urllib.parse.quote(target_tag, safe="")
    url = f"https://hub.docker.com/v2/repositories/{dockerhub_repo}/tags/{encoded_tag}"
    existing = fetch_json(url, bearer_token=bearer_token)
    if existing is None:
        return True
    existing_updated = parse_iso_timestamp(str(existing.get("last_updated") or ""))
    upstream_updated = parse_iso_timestamp(upstream_last_updated)
    if existing_updated is None:
        return True
    if upstream_updated is not None and upstream_updated > existing_updated:
        return True
    return False


def compute_docker_tags(
    dockerhub_repo: str,
    pggql_version: str,
    pg_major: str,
    pg_version: str,
    is_default_pg_major: bool,
) -> list[str]:
    tags = [
        f"{dockerhub_repo}:{pggql_version}-pg{pg_version}",
        f"{dockerhub_repo}:{pggql_version}-pg{pg_major}",
        f"{dockerhub_repo}:pg{pg_version}",
        f"{dockerhub_repo}:pg{pg_major}",
    ]
    if is_default_pg_major:
        tags.append(f"{dockerhub_repo}:{pggql_version}")
        tags.append(f"{dockerhub_repo}:latest")
    return tags


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Resolve official PostgreSQL 18/19 images and Docker Hub tag matrix."
    )
    parser.add_argument(
        "--dockerhub-repo",
        default=os.environ.get("DOCKERHUB_REPO", "rioriost/pggql"),
        help="Target Docker Hub repository (e.g. rioriost/pggql)",
    )
    parser.add_argument(
        "--pggql-version",
        default="",
        help="Override pggql version string",
    )
    parser.add_argument(
        "--pg18-tag",
        default="",
        help="Override PostgreSQL 18 tag (default: latest 18.x-bookworm on Docker Hub)",
    )
    parser.add_argument(
        "--pg19-tag",
        default="",
        help="Override PostgreSQL 19 tag (default: latest 19.x-bookworm on Docker Hub)",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Mark all matrix entries as requiring build and publish",
    )
    parser.add_argument(
        "--github-output",
        default="",
        help="Optional path to $GITHUB_OUTPUT file",
    )
    args = parser.parse_args()

    pggql_version = detect_pggql_version(args.pggql_version)
    pg18 = resolve_latest_pg_tag(18, override_tag=args.pg18_tag)
    pg19 = resolve_latest_pg_tag(19, override_tag=args.pg19_tag)
    bearer_token = get_dockerhub_jwt() if not args.force else ""

    matrix_items: list[dict[str, object]] = []
    any_publish = False

    for entry in (pg18, pg19):
        pg_major = entry["major"]
        pg_version = entry["version"]
        primary_tag = f"{pggql_version}-pg{pg_version}"
        needs_publish = check_needs_publish(
            args.dockerhub_repo,
            primary_tag,
            entry["last_updated"],
            args.force,
            bearer_token=bearer_token,
        )
        if needs_publish:
            any_publish = True
        tags = compute_docker_tags(
            args.dockerhub_repo,
            pggql_version,
            pg_major,
            pg_version,
            is_default_pg_major=(pg_major == "18"),
        )
        matrix_items.append(
            {
                "pg_major": pg_major,
                "pg_version": pg_version,
                "pg_tag": entry["tag"],
                "pg_image": entry["image"],
                "pg_digest": entry["digest"],
                "pggql_version": pggql_version,
                "needs_publish": needs_publish,
                "docker_tags": ",".join(tags),
            }
        )

    result = {
        "pggql_version": pggql_version,
        "any_publish": any_publish,
        "matrix": {"include": matrix_items},
    }

    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as out_file:
            out_file.write(f"pggql_version={pggql_version}\n")
            out_file.write(f"any_publish={'true' if any_publish else 'false'}\n")
            out_file.write(f"pg18_image={pg18['image']}\n")
            out_file.write(f"pg19_image={pg19['image']}\n")
            out_file.write(f"pg18_version={pg18['version']}\n")
            out_file.write(f"pg19_version={pg19['version']}\n")
            out_file.write(
                f"matrix={json.dumps({'include': matrix_items}, separators=(',', ':'))}\n"
            )

    json.dump(result, sys.stdout, indent=2)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
