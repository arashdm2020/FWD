#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
preview_sha=a7d870cc398de6404261b3d2f6a6fe13a48a53aa
preview_root=/docker/fwd-ui-preview
preview_name=fwd-ui-preview
preview_image=fwd-ui-preview:${preview_sha:0:12}
preview_build=fwd-ui-preview-build:${preview_sha:0:12}
mkdir -p "$preview_root"
exec 9>"$preview_root/deploy.lock"
flock -n 9 || { echo 'Preview deployment is already running.' >&2; exit 1; }
if docker container inspect "$preview_name" >/dev/null 2>&1; then
  [[ $(docker inspect -f '{{index .Config.Labels "com.fwd.preview"}}' "$preview_name") == true ]] || { echo 'Container name is already in use.' >&2; exit 1; }
fi
if [[ ! -d "$preview_root/src/.git" ]]; then
  git clone --no-checkout https://github.com/arashdm2020/FWD.git "$preview_root/src"
fi
git -C "$preview_root/src" fetch --no-tags origin "$preview_sha"
git -C "$preview_root/src" checkout --detach "$preview_sha"
[[ $(git -C "$preview_root/src" rev-parse HEAD) == "$preview_sha" ]]
docker network inspect fwd-production-r1-ingress >/dev/null
docker build -t "$preview_build" "$preview_root/src/web"
cat > "$preview_root/nginx.conf" <<'NGINX'
server {
    listen 8080;
    server_name _;
    server_tokens off;
    location /fwd-preview/ {
        alias /usr/share/nginx/html/production/;
        index index.html;
        add_header X-Content-Type-Options nosniff always;
        add_header Referrer-Policy no-referrer always;
        add_header Cache-Control no-store always;
        add_header Content-Security-Policy "default-src 'self'; script-src 'self' https://telegram.org/js/telegram-web-app.js; style-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'self'; object-src 'none'; connect-src 'self'" always;
    }
}
NGINX
cat > "$preview_root/Dockerfile" <<DOCKERFILE
FROM $preview_build
RUN sed -i 's|/production/|/fwd-preview/|g' /usr/share/nginx/html/production/index.html /usr/share/nginx/html/production/style.css && chmod -R a+rX /usr/share/nginx/html/production
COPY nginx.conf /etc/nginx/conf.d/default.conf
DOCKERFILE
docker build -t "$preview_image" "$preview_root"
old=""
if docker container inspect "$preview_name" >/dev/null 2>&1; then
  old="$preview_name-previous"
  if docker container inspect "$old" >/dev/null 2>&1; then
    [[ $(docker inspect -f '{{index .Config.Labels "com.fwd.preview"}}' "$old") == true ]] || { echo 'Previous name is in use.' >&2; exit 1; }
    docker rm -f "$old" >/dev/null
  fi
  docker stop "$preview_name" >/dev/null
  docker rename "$preview_name" "$old"
fi
if ! docker run -d --name "$preview_name" --restart unless-stopped --network fwd-production-r1-ingress \
  --label com.fwd.preview=true \
  --label traefik.enable=true \
  --label traefik.docker.network=fwd-production-r1-ingress \
  --label 'traefik.http.routers.fwd-ui-preview.rule=Host(`fwd.foxwd.tech`) && PathPrefix(`/fwd-preview/`)' \
  --label traefik.http.routers.fwd-ui-preview.priority=1000 \
  --label traefik.http.routers.fwd-ui-preview.entrypoints=websecure \
  --label traefik.http.routers.fwd-ui-preview.tls=true \
  --label traefik.http.routers.fwd-ui-preview.tls.certresolver=letsencrypt \
  --label traefik.http.routers.fwd-ui-preview.service=fwd-ui-preview \
  --label traefik.http.services.fwd-ui-preview.loadbalancer.server.port=8080 \
  "$preview_image" >/dev/null; then
  docker rm -f "$preview_name" >/dev/null 2>&1 || true
  if [[ -n $old ]]; then docker rename "$old" "$preview_name"; docker start "$preview_name" >/dev/null; fi
  exit 1
fi
if ! docker exec "$preview_name" nginx -t >/dev/null 2>&1; then
  docker rm -f "$preview_name" >/dev/null
  if [[ -n $old ]]; then docker rename "$old" "$preview_name"; docker start "$preview_name" >/dev/null; fi
  echo 'Preview server failed validation.' >&2
  exit 1
fi
if [[ -n $old ]]; then docker rm "$old" >/dev/null; fi
echo "Preview image: $preview_image"
echo 'Preview URL: https://fwd.foxwd.tech/fwd-preview/'
echo 'Preview uses the live production API on the same origin.'
