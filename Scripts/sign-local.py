#!/usr/bin/python3
"""Select a personal development signer for the installed build only.

All identity metadata stays in memory. Keep the console quiet even on errors
because codesign and security can include personal details in their output.
"""

import hashlib
import os
from pathlib import Path
import pwd
import re
import ssl
import subprocess
import sys

CODESIGN = "/usr/bin/codesign"
SECURITY = "/usr/bin/security"
IDENTIFIER = b"app.lumadeck.local"


def run(*args, data=b""):
    return subprocess.run(args, input=data, capture_output=True, check=True)


def choose(person, valid, certificates):
    # Apple Development certificates for an organization can carry the
    # developer's own name in CN. Match the subject organization instead.
    matches = set()
    for pem in re.findall(rb"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----",
                          certificates, re.S):
        # SHA-1 is the exact selector accepted by security and codesign.
        digest = hashlib.sha1(ssl.PEM_cert_to_DER_cert(pem.decode("ascii"))).hexdigest().upper()
        if digest not in valid:
            continue
        info = run("/usr/bin/openssl", "x509", "-noout", "-subject", "-enddate",
                   "-nameopt", "sep_multiline", data=pem + b"\n").stdout
        fields = dict(re.findall(rb"^[ \t]*([A-Z]+|notAfter)[ \t]*=[ \t]*(.+?)[ \t]*$", info, re.M))
        if not person or fields.get(b"O", b"").decode().casefold() != person.casefold():
            continue
        team = fields.get(b"OU")
        if not team:
            continue
        expiry = ssl.cert_time_to_seconds(fields[b"notAfter"].decode("ascii"))
        matches.add((expiry, digest, team))

    if len({item[2] for item in matches}) != 1:
        raise SystemExit("A unique personal Apple Development team is required for installation.")
    # Prefer the longest-lived valid certificate. Resolve ties independently
    # of the order in which the user's keychains are searched.
    _, digest, team = max(matches)
    return digest, team


def select_identity():
    person = pwd.getpwuid(os.getuid()).pw_gecos.split(",")[0].strip()
    identities = run(SECURITY, "find-identity", "-v", "-p", "codesigning").stdout
    valid = {digest.decode().upper() for digest in re.findall(
        rb'^\s*\d+\)\s+([A-Fa-f0-9]{40})\s+"Apple Development:', identities, re.M)}
    public = run(SECURITY, "find-certificate", "-a", "-c", "Apple Development", "-p").stdout
    return choose(person, valid, public)


def requirement(app, team, previous=False):
    run(CODESIGN, "--verify", "--deep", "--strict", app)
    info = run(CODESIGN, "-dvv", app).stderr.splitlines()
    if b"Identifier=" + IDENTIFIER not in info:
        raise SystemExit("Unexpected application identifier.")
    if previous and b"Signature=adhoc" in info:
        return None  # One-time migration from a hash-bound preview.
    if b"TeamIdentifier=" + team not in info:
        raise SystemExit("Unexpected signing team. The installed application was left in place.")
    text = run(CODESIGN, "-d", "-r-", app).stdout
    designated = re.search(rb"^designated => (.+)$", text, re.M)
    if not designated:
        raise SystemExit("Could not read the designated requirement.")
    return designated[1].strip()


def sign_package(candidate, installed, digest, team):
    if candidate.is_symlink() or installed.is_symlink():
        raise SystemExit("An app bundle cannot be a symbolic link.")
    old = requirement(installed, team, previous=True) if installed.exists() else None
    # Never sign an arbitrary path or invoke a signer over an active session.
    run(CODESIGN, "--verify", "--deep", "--strict", candidate)
    if b"Identifier=" + IDENTIFIER not in run(CODESIGN, "-dvv", candidate).stderr.splitlines():
        raise SystemExit("Unexpected package identifier.")
    if subprocess.run(["/usr/bin/pgrep", "-x", "LumaDeck"], capture_output=True).returncode != 1:
        raise SystemExit("Quit LumaDeck before upgrading.")
    run(CODESIGN, "--force", "--sign", digest, "--timestamp=none", candidate)
    new = requirement(candidate, team)
    if old is not None:
        # Feed requirements through stdin to keep team metadata out of argv.
        run(CODESIGN, "--verify", "-R", "-", candidate, data=old)
        run(CODESIGN, "--verify", "-R", "-", installed, data=new)


def main(args):
    if args not in (["--dry-run"], ["--sign-package"]):
        raise SystemExit("Use --dry-run to check local signing availability or install with Scripts/install.sh.")
    try:
        digest, team = select_identity()
        if args == ["--dry-run"]:
            print("Personal development signing identity available.")
            return
        root = Path(__file__).resolve().parent.parent
        sign_package(root / ".build" / "LumaDeck.app", Path.home() / "Applications" / "LumaDeck.app",
                     digest, team)
    except (OSError, KeyError, ValueError, subprocess.SubprocessError):
        raise SystemExit("Local signing or verification failed. Check the personal development certificate "
                         "and Keychain access. The installed application was left in place.") from None


if __name__ == "__main__":
    main(sys.argv[1:])
