#!/usr/bin/env bash
# SPDX-FileCopyrightText: Miuno
# SPDX-License-Identifier: AGPL-3.0-only
# Forced SSH command for the production Docker Compose installation.
set -euo pipefail
umask 077
read -r action version commit checksum extra <<< "${SSH_ORIGINAL_COMMAND:-}"
[[ $action == deploy && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-(beta|rc)\.[0-9]+)?$ &&
   $commit =~ ^[0-9a-f]{40}$ && $checksum =~ ^[0-9a-f]{64}$ && -z $extra ]]
cd "$HOME/miuno"
exec 9>ops/deploy.lock
flock -n 9 || { echo "Deployment already running" >&2; exit 1; }
work=$(mktemp -d "$PWD/incoming/cd.XXXXXXXX")
candidate="$PWD/.compose-cd.yaml"
trap 'rm -rf -- "$work"; rm -f -- "$candidate"' EXIT
limit=$((256 * 1024 * 1024))
timeout 10m head -c "$((limit + 1))" > "$work/release.tar.gz"
test "$(stat -c %s "$work/release.tar.gz")" -le "$limit"
echo "$checksum  $work/release.tar.gz" | sha256sum --check --status
current=$(docker compose exec -T web /app/miuno --build-info)
decision=$(python3 - "$version" "$commit" "$current" <<'PY'
import json, re, sys
def release_key(value):
    number = r"(0|[1-9][0-9]*)"
    match = re.fullmatch(rf"{number}\.{number}\.{number}(?:-(beta|rc)\.{number})?", value)
    if not match:
        raise SystemExit("Unsupported version; operator review required")
    major, minor, patch, channel, revision = match.groups()
    rank = {"beta": 0, "rc": 1, None: 2}
    return int(major), int(minor), int(patch), rank[channel], int(revision or 0)

live = json.loads(sys.argv[3])
if sys.argv[1] == live["version"] and sys.argv[2] != live["commit"]:
    raise SystemExit("Same version with a different commit")
print("deploy" if release_key(sys.argv[1]) > release_key(live["version"]) else "skip")
PY
)
python3 - "$work/release.tar.gz" "$work/bundle" <<'PY'
import tarfile, sys
size = 0
with tarfile.open(sys.argv[1]) as tar:
    for item in tar:
        if item.name in ("config.example.yaml", "compose.example.yaml"):
            continue
        if not (item.isfile() or item.isdir()) or ".." in item.name.split("/"):
            raise SystemExit("Unsafe archive entry")
        if item.name.split("/")[0] not in ("bin", "frontend"):
            raise SystemExit("Unexpected archive entry")
        size += item.size
        if size > 1024**3:
            raise SystemExit("Bundle exceeds the release size limit")
        tar.extract(item, sys.argv[2], filter="data")
PY
test -f "$work/bundle/frontend/vite/manifest.json"
test -f "$work/bundle/frontend/vite/loader/boot.js"
if [ "$decision" = skip ]; then
  bash ops/check.sh 3000
  echo "Verified bundle for $version ($commit); live version is equal or newer, no restart"
  exit 0
fi
release="releases/v$version-$checksum"
mkdir "$work/image"
cp "$work/bundle/bin/miuno" "$work/image/miuno"
cp -L /lib/x86_64-linux-gnu/{libc.so.6,libdl.so.2,libpthread.so.0} /lib64/ld-linux-x86-64.so.2 "$work/image/"
image="local/miuno:cd-$checksum"
docker build --network=none -t "$image" -f ops/Dockerfile "$work/image" >/dev/null
docker run --rm --network none "$image" --build-info | python3 -c 'import json,sys; x=json.load(sys.stdin); assert x["version"]==sys.argv[1] and x["commit"]==sys.argv[2]' "$version" "$commit"
python3 - "$image" "$release" <<'PY'
import pathlib, re, sys
s = pathlib.Path("compose.yaml").read_text()
s, n = re.subn(r"(?m)^(    image: )local/miuno:[^\s]+$", lambda m: m[1]+sys.argv[1], s)
assert n == 1
s, n = re.subn(r"\./releases/[^/:]+/frontend:/app/frontend:ro", "./"+sys.argv[2]+"/frontend:/app/frontend:ro", s)
assert n == 1
pathlib.Path(".compose-cd.yaml").write_text(s)
PY
docker compose -f "$candidate" config --quiet
if [ ! -e "$release" ]; then
  mv -T "$work/bundle" "$release"
fi
backup=$(mktemp "$PWD/backup/pre-cd-XXXXXXXX.dump")
docker compose exec -T db pg_dump -U miuno -d Miuno -Fc --no-owner --no-privileges > "$backup"
docker compose exec -T db pg_restore -l < "$backup" >/dev/null
# Preflight may apply schema migrations. Never restore the database automatically.
test -z "$(ss -lntH 'sport = :3100')"
preflight=$(docker compose -f "$candidate" run --no-deps -d --rm -p 127.0.0.1:3100:3000 web)
trap 'docker stop -t 30 "$preflight" >/dev/null 2>&1 || :; rm -rf -- "$work"; rm -f -- "$candidate"' EXIT
bash ops/check.sh 3100
docker stop -t 30 "$preflight"
trap 'rm -rf -- "$work"; rm -f -- "$candidate"' EXIT
cp compose.yaml "${backup%.dump}.compose.yaml"
if ! docker compose -f "$candidate" up -d --no-deps web || ! bash ops/check.sh 3000 || ! mv "$candidate" compose.yaml; then
  docker compose up -d --no-deps web
  bash ops/check.sh 3000
  echo "Web deployment failed; previous container restored. Database backup: $backup" >&2
  exit 1
fi
echo "Deployed $version ($commit); database backup: $backup"
