#!/bin/sh
set -eu
die() { echo "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "请使用 root"
. /etc/os-release
base=/opt/outlook-email-plus
service=outlook-plus
echo "原生安装：${PRETTY_NAME:-$ID} / $(uname -m)"
if [ -d "$base/data" ] && [ ! -d "$base/releases" ]; then
  die "检测到旧部署。为防止两个服务共用数据库，请先停服、备份并迁移；未修改原数据。"
fi
case "$(uname -m)" in
  x86_64) cpu=x64; digest=d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2 ;;
  aarch64) cpu=arm64; digest=2c80687029b236cb3db838be270e061391b6cee0bf32ac9aa303a3f15c405152 ;;
  *) die "仅支持 x86_64 / aarch64" ;;
esac
if [ "$ID" != alpine ]; then
  [ -d /run/systemd/system ] || die "需要运行中的 systemd"
fi
umask 022
py=python3
case "$ID" in
  ubuntu|debian)
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y git ca-certificates wget tar xz-utils python3 python3-venv libstdc++6 ;;
  rocky|almalinux|centos|rhel|fedora|alinux|tencentos|amzn)
    pm=dnf; command -v dnf >/dev/null || pm=yum
    "$pm" install -y git ca-certificates wget tar xz python3 python3-pip libstdc++ shadow-utils
    if ! python3 -c 'import sys;sys.exit(sys.version_info < (3,10))'; then
      "$pm" install -y python3.11 python3.11-pip
      py=python3.11
    fi ;;
  alpine)
    command -v rc-service >/dev/null || die "需要 OpenRC"
    apk add --no-cache git wget ca-certificates python3 py3-pip py3-virtualenv nodejs npm ;;
  *) die "尚未适配 $ID" ;;
esac
"$py" -c 'import sys;sys.exit(sys.version_info < (3,10))' || die "需要 Python 3.10+"
mkdir -p "$base/releases"
chmod 755 "$base" "$base/releases"
if ! id "$service" >/dev/null 2>&1; then
  if [ "$ID" = alpine ]; then
    addgroup -S "$service"
    adduser -S -D -H -G "$service" -h "$base/data" -s /sbin/nologin "$service"
  else
    useradd -r -U -M -d "$base/data" -s /sbin/nologin "$service"
  fi
fi
release=$(mktemp -d "$base/releases/app.XXXXXXXX")
chmod 755 "$release"
if [ "$#" -gt 0 ]; then
  echo "$1" | grep -Eq '^[0-9a-f]{40}$' || die "无效 Git 提交"
  git -C "$release" init -q
  git -C "$release" fetch -q --depth=1 https://github.com/zwgwl258/outlookEmailPlus.git "$1"
  git -C "$release" -c core.autocrlf=false checkout -q --detach "$1"
else
  git -C "$(dirname "$0")" archive -o "$release/source.tar" HEAD
  tar xf "$release/source.tar" -C "$release"
  unlink "$release/source.tar"
fi
cd "$release"
if [ "$ID" != alpine ]; then
  node_dir="$base/node-v22.24.0-linux-$cpu"
  if [ ! -x "$node_dir/bin/node" ] || [ ! -x "$node_dir/bin/npm" ]; then
    wget -O node.tar.xz "https://nodejs.org/dist/v22.24.0/node-v22.24.0-linux-$cpu.tar.xz"
    echo "$digest  node.tar.xz" | sha256sum -c -
    tar -xJf node.tar.xz -C "$base"
    unlink node.tar.xz
  fi
  node_bin="$node_dir/bin"
else
  node_bin=/usr/bin
fi
ln -s "$node_bin" .node-bin
# 不以 root 身份执行第三方依赖和前端构建脚本。
mkdir venv build-home
chown -R "$service:$service" venv build-home ant-design-pro
if [ "$ID" = alpine ]; then
  su -s /bin/sh "$service" -c 'HOME="$PWD/build-home" python3 -m virtualenv venv'
else
  su -s /bin/sh "$service" -c "$py -m venv venv"
fi
su -s /bin/sh "$service" -c '
  set -eu
  export HOME="$PWD/build-home" HUSKY=0 CI=true PATH="$PWD/.node-bin:$PATH"
  node --version
  npm --version
  node -e "process.exit(parseInt(process.versions.node, 10) < 22 ? 1 : 0)" || { echo "需要 Node 22+"; exit 1; }
  venv/bin/python -m pip install --upgrade pip
  venv/bin/python -m pip install -r requirements.txt
  cd ant-design-pro
  npm install --no-audit --no-fund --include=dev
  NODE_ENV=production npm run build
  test -s dist/index.html
'
if [ ! -f "$base/.env" ]; then
  [ ! -d "$base/data" ] || die "检测到数据但缺少 .env，请恢复原密钥"
  umask 077
  tmp=$(mktemp "$base/.env.XXXXXXXX")
  "$py" -c 'import secrets; print("SECRET_KEY="+secrets.token_hex(32)); print("LOGIN_PASSWORD="+secrets.token_hex(16))' > "$tmp"
  chgrp "$service" "$tmp"
  chmod 640 "$tmp"
  mv "$tmp" "$base/.env"
  umask 022
fi
for field in SECRET_KEY LOGIN_PASSWORD; do
  grep -q "^${field}=." "$base/.env" || die "配置缺少 $field"
done
mkdir -p "$base/data"
if [ ! -d "$base/data/plugins" ]; then cp -R plugins "$base/data/plugins"; fi
chown -R "$service:$service" "$base/data"
chmod 700 "$base/data"
ln -s "$base/.env" .env
ln -s "$base/data" data
"$py" -c 'import socket; s=socket.socket(); s.settimeout(1); raise SystemExit(s.connect_ex(("127.0.0.1",5001))==0)' || [ -L "$base/current" ] || die "端口 5001 已被占用"
previous=$(readlink "$base/current" || true)
activate() {
  ln -s "$1" "$base/next.$$"
  mv -Tf "$base/next.$$" "$base/current"
}
if [ "$ID" = alpine ]; then
  cp scripts/outlook-plus.openrc /etc/init.d/outlook-plus
  chmod 755 /etc/init.d/outlook-plus
  rc-update add outlook-plus default
  restart() { rc-service outlook-plus restart; }
  stop() { rc-service outlook-plus stop; }
else
  install -m 644 scripts/outlook-plus.service /etc/systemd/system/outlook-plus.service
  systemctl daemon-reload
  systemctl enable outlook-plus
  restart() { systemctl restart outlook-plus; }
  stop() { systemctl stop outlook-plus; }
fi
activate "$release"
if restart; then
  for n in $(seq 1 45); do
    if wget --no-proxy -q -T 2 -t 1 -O /dev/null http://127.0.0.1:5001/healthz; then
      echo "已启动：http://127.0.0.1:5001"
      echo "查看初始密码：grep '^LOGIN_PASSWORD=' $base/.env"
      exit 0
    fi
    sleep 2
  done
fi
stop || true
if [ -n "$previous" ]; then activate "$previous"; restart; fi
die "新版本未通过健康检查，请检查服务日志。"
