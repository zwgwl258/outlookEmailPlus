#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
state=/opt/outlook-email-plus
if (( EUID != 0 )); then echo "请用 root 运行"; exit 1; fi
if ! command -v docker >/dev/null; then
  command -v apt-get >/dev/null || { echo "请先安装 Docker 和 Compose v2"; exit 1; }
  apt-get update
  apt-get install -y docker.io
  systemctl enable --now docker
fi
if ! docker compose version >/dev/null 2>&1; then
  command -v apt-get >/dev/null || { echo "请先安装 Compose v2"; exit 1; }
  apt-get update
  for pkg in docker-compose-v2 docker-compose-plugin docker-compose; do
    if apt-cache show "$pkg" 2>/dev/null | grep '^Version: [2-9]\.' >/dev/null; then
      apt-get install -y "$pkg"
      break
    fi
  done
fi
docker compose up --help | grep -- '--wait ' >/dev/null || { echo "需要支持 --wait 的 Docker Compose v2"; exit 1; }
docker info >/dev/null
umask 077
mkdir -p "$state"
if [[ ! -f "$state/.env" ]]; then
  if [[ -d "$state/data" ]]; then echo "已有数据，请先恢复原 .env"; exit 1; fi
  key=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
  password=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  tmp=$(mktemp "$state/.env.XXXXXXXX")
  printf 'SECRET_KEY=%s\nLOGIN_PASSWORD=%s\n' "$key" "$password" > "$tmp"
  ln "$tmp" "$state/.env"
  unlink "$tmp"
fi
for field in SECRET_KEY LOGIN_PASSWORD; do
  grep -q "^${field}=." "$state/.env" || { echo "配置缺少 $field"; exit 1; }
done
mkdir -p "$state/data" "$state/runtime"
if [[ ! -d "$state/plugins" ]]; then cp -R plugins "$state/plugins"; fi
docker compose -p outlook-plus -f compose.git.yml up -d --build --wait --wait-timeout 180
echo "服务已就绪：http://127.0.0.1:5001"
echo "查看初始密码：grep '^LOGIN_PASSWORD=' $state/.env"
