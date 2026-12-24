#!/usr/bin/env python3
"""Write the Flarestore / AltStore source.json for GR Transfer."""
import argparse
import datetime
import json
import os
import plistlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", required=True, help="GitHub owner/repo")
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--ipa", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--notes", default="Copies JPEGs from a Ricoh GR III to Photos.")
    args = parser.parse_args()

    icon = f"https://raw.githubusercontent.com/{args.repo}/main/docs/icon.png"
    with open(ROOT / "Config/AppInfo.plist", "rb") as f:
        privacy = {k: v for k, v in plistlib.load(f).items() if k.endswith("UsageDescription")}
    with open(ROOT / "Config/GRTransfer.entitlements", "rb") as f:
        entitlements = sorted(plistlib.load(f))

    source = {
        "name": "GR Transfer",
        "identifier": "com.aguoguoguo.grtransfer.source",
        "subtitle": "Photos from a Ricoh GR III to your iPhone",
        "description": "Look through the JPEGs on a Ricoh GR III, pick the ones you want, and copy them to Photos.",
        "iconURL": icon,
        "website": f"https://github.com/{args.repo}",
        "tintColor": "#007AFF",
        "apps": [{
            "name": "GR Transfer",
            "bundleIdentifier": "com.aguoguoguo.GRTransfer",
            "developerName": "Austin Guo",
            "subtitle": "Photos from a Ricoh GR III to your iPhone",
            "localizedDescription": (
                "Copies JPEGs from a Ricoh GR III to a GR album in Photos.\n\n"
                "- See everything on the camera by day, and what's already transferred\n"
                "- Open a photo, zoom, and see its shutter, aperture and ISO\n"
                "- Pick many at once, in XS (1920 x 1280) or full size\n"
                "- Keep browsing during a transfer, or with the camera off\n"
                "- Favourites, skipped photos, sharing, dark mode\n"
                "- Carries on with the rest if the connection drops\n"
                "- Never deletes or changes photos on the camera\n\n"
                "Not made by or connected with Ricoh."
            ),
            "iconURL": icon,
            "tintColor": "#007AFF",
            "category": "photo-video",
            "versions": [{
                "version": args.version,
                "buildVersion": args.build,
                "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "localizedDescription": args.notes,
                "downloadURL": f"https://github.com/{args.repo}/releases/download/{args.tag}/GRTransfer.ipa",
                "size": os.path.getsize(args.ipa),
                "minOSVersion": "17.0",
            }],
            "appPermissions": {"entitlements": entitlements, "privacy": privacy},
        }],
        "news": [],
    }
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(source, f, indent=2)
        f.write("\n")
    print(f"Wrote {args.output}")


if __name__ == "__main__":
    main()
