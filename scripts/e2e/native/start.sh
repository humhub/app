#!/usr/bin/env bash
# Runs the e2e HumHub backend natively: PHP's built-in server and MariaDB on
# the host. Used for iOS (see ../lib.sh). Safe to re-run.
#
# HumHub itself is copied out of the same humhub/humhub image the Docker
# backend uses (no Docker needed), so both platforms test the same build.
#
# Requires: php 8.2+ (exif, intl, zip, pdo_mysql, gd, mbstring, curl),
# mariadb, crane.
#
# Env:
#   HUMHUB_IMAGE_TAG  humhub/humhub image tag (default: 1.19, like docker-compose.yml)
#   E2E_PORT          port to serve on (default: 8080)
set -euo pipefail

native_dir="$(cd "$(dirname "$0")" && pwd)"
e2e_dir="$(dirname "$native_dir")"
humhub_dir="$native_dir/.humhub"
cache_dir="$native_dir/.cache"
logs_dir="$e2e_dir/logs/humhub"
image="humhub/humhub:${HUMHUB_IMAGE_TAG:-1.19}"
image_tar="$cache_dir/humhub-${HUMHUB_IMAGE_TAG:-1.19}.tar"
port="${E2E_PORT:-8080}"
server_pid_file="$native_dir/.server.pid"

mkdir -p "$cache_dir" "$logs_dir"

# Pristine copy of HumHub, kept (and cached in CI) so a fresh install never
# sees the state of a previous one. The release images have it in /opt/humhub
# (their /app only holds wrappers), the nightly ones in /app, with the
# node_modules of the build, which HumHub doesn't need to run.
if [ ! -f "$image_tar" ]; then
  echo "Copying HumHub out of $image..."
  tmp="$(mktemp -d)"
  crane export --platform linux/amd64 "$image" "$tmp/image.tar"
  if tar -t -f "$tmp/image.tar" | grep -x 'opt/humhub/protected/yii' > /dev/null; then
    source_dir=opt/humhub
  else
    source_dir=app
  fi
  tar -x -f "$tmp/image.tar" -C "$tmp" --exclude "$source_dir/node_modules" "$source_dir"
  rm "$tmp/image.tar"
  if [ ! -f "$tmp/$source_dir/protected/yii" ]; then
    echo "No HumHub in /opt/humhub or /app of $image" >&2
    exit 1
  fi
  # Named humhub/ either way, as the extraction below strips that component.
  mv "$tmp/$source_dir" "$tmp/humhub"
  tar -c -f "$image_tar" -C "$tmp" humhub
  rm -rf "$tmp"
fi

if [ ! -f "$humhub_dir/protected/yii" ]; then
  echo "Extracting HumHub..."
  mkdir -p "$humhub_dir"
  tar -x -f "$image_tar" -C "$humhub_dir" --strip-components 1
  mkdir -p "$humhub_dir/assets" "$humhub_dir/uploads" "$humhub_dir/protected/runtime" "$humhub_dir/protected/modules"
  # The test fixtures module, like the volume in docker-compose.yml.
  ln -sfn "$e2e_dir/seed_module" "$humhub_dir/protected/modules/e2e"
fi

# Same settings as the Docker image and docker-compose.yml; HumHub reads them
# from .env for both the web app and the console.
cat > "$humhub_dir/.env" <<'EOF'
HUMHUB_CONFIG__COMPONENTS__DB__DSN="mysql:host=127.0.0.1;port=3306;dbname=humhub_e2e"
HUMHUB_CONFIG__COMPONENTS__DB__USERNAME=humhub_e2e
HUMHUB_CONFIG__COMPONENTS__DB__PASSWORD=e2e
HUMHUB_CONFIG__COMPONENTS__URL_MANAGER__SHOW_SCRIPT_NAME=false
HUMHUB_CONFIG__COMPONENTS__URL_MANAGER__ENABLE_PRETTY_URL=true
EOF

if ! mariadb-admin ping > /dev/null 2>&1; then
  echo "Starting MariaDB..."
  brew services start mariadb > /dev/null
  for _ in $(seq 60); do
    mariadb-admin ping > /dev/null 2>&1 && break
    sleep 1
  done
fi
# A dedicated database and user, as this may be a developer's MariaDB that
# also holds a local HumHub (stop.sh drops the database).
# Per local host, not '%': Homebrew's MariaDB has anonymous ''@'localhost'
# accounts, which would match before 'humhub_e2e'@'%' and deny the login.
mariadb <<'EOF'
CREATE DATABASE IF NOT EXISTS humhub_e2e CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'humhub_e2e'@'localhost' IDENTIFIED BY 'e2e';
CREATE USER IF NOT EXISTS 'humhub_e2e'@'127.0.0.1' IDENTIFIED BY 'e2e';
GRANT ALL PRIVILEGES ON humhub_e2e.* TO 'humhub_e2e'@'localhost';
GRANT ALL PRIVILEGES ON humhub_e2e.* TO 'humhub_e2e'@'127.0.0.1';
EOF

if [ -f "$server_pid_file" ] && kill -0 "$(cat "$server_pid_file")" 2> /dev/null; then
  echo "HumHub server already running."
else
  echo "Starting HumHub on http://127.0.0.1:$port..."
  # Since 1.20 HumHub serves from public/; before, from its root.
  doc_root="$humhub_dir"
  [ ! -f "$humhub_dir/public/index.php" ] || doc_root="$humhub_dir/public"
  # Several workers, as the WebView loads assets in parallel.
  PHP_CLI_SERVER_WORKERS=4 nohup php \
    -d memory_limit=512M -d post_max_size=64M -d upload_max_filesize=64M \
    -S "127.0.0.1:$port" -t "$doc_root" "$native_dir/router.php" \
    > "$logs_dir/server.log" 2>&1 &
  echo $! > "$server_pid_file"
fi

for _ in $(seq 60); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/" || true)"
  if [ "$code" != "000" ]; then
    exit 0
  fi
  sleep 1
done
echo "HumHub did not respond on port $port, see $logs_dir/server.log" >&2
exit 1
