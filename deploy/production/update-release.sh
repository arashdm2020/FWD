#!/usr/bin/env bash
# Stage a verified candidate on the existing r1 database. Never activates it.
set -Eeuo pipefail
set +x
umask 077
sha=${1:?Pass the full verified commit SHA}
[[ $sha =~ ^[0-9a-f]{40}$ ]] || { echo 'Invalid SHA' >&2; exit 1; }
root=/docker/fwd-production-release
cfg=/root/.config/fwd-production-r1
envfile=$cfg/compose.env
cd "$root"
[[ -f $envfile ]] && grep -qx 'FWD_PRODUCTION_RELEASE_ENABLED=false' "$envfile" ||
  { echo 'Release must be disabled before staging.' >&2; exit 1; }
[[ -z $(git status --porcelain) ]] || { echo 'Checkout has local changes.' >&2; exit 1; }
services=$(docker ps --filter label=com.docker.compose.project=fwd-production-r1 --format '{{.Label "com.docker.compose.service"}}')
while IFS= read -r service; do
  [[ -z $service || $service == postgres ]] || { echo 'Stop active release through the approved procedure first.' >&2; exit 1; }
done <<< "$services"
exec 9>"$cfg/update.lock"
flock -n 9 || { echo 'Another update is running.' >&2; exit 1; }
old=$(git rev-parse HEAD)
candidate=$(mktemp "$cfg/compose.candidate.XXXXXXXX")
changed=0
finished=0
cleanup() {
  rc=$?
  rm -f -- "$candidate"
  if (( rc != 0 && changed == 1 && finished == 0 )); then
    git checkout --detach "$old" >/dev/null 2>&1 || echo 'Checkout rollback requires review.' >&2
  fi
}
trap cleanup EXIT
git fetch --no-tags origin "$sha"
[[ $(git rev-parse "$sha^{commit}") == "$sha" ]]
git checkout --detach "$sha"
changed=1
docker build -f backend/Dockerfile -t "fwd-production-api:$sha" .
python3 - "$envfile" "$candidate" "$sha" <<'PY'
import pathlib, re, sys
src, dst, sha = sys.argv[1:]
text, n = re.subn(r'^FWD_API_IMAGE=.*$', 'FWD_API_IMAGE=fwd-production-api:' + sha,
                  pathlib.Path(src).read_text(), flags=re.M)
if n != 1:
    raise SystemExit('Expected exactly one API image setting')
pathlib.Path(dst).write_text(text)
PY
dc() {
  docker compose --env-file "$candidate" -p fwd-production-r1 -f compose.production.yaml "$@"
}
dc config --quiet
dc run --rm --no-deps migrate --check
dc run --rm --no-deps preflight
cp -p -- "$envfile" "$cfg/compose.env.before-$sha-$(date -u +%Y%m%dT%H%M%SZ)"
mv -f -- "$candidate" "$envfile"
finished=1
echo "Candidate $sha staged. Database, secrets and financial gate unchanged."
echo 'Sign a reviewed readiness checklist before the separate activation procedure.'
