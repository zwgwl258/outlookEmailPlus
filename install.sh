#!/bin/sh
set -eu
die() { echo "$*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }
[ "$(id -u)" = 0 ] || die "请使用 root"
[ -r /etc/os-release ] || die "缺少 /etc/os-release"
. /etc/os-release
arch=$(uname -m)
echo "系统：${PRETTY_NAME:-$ID} ($arch)"
case "$arch" in
  x86_64) cpu=amd64
    compose_sha=dba9d98e1ba5bfe11d88c99b9bd32fc4a0624a30fafe68eea34d61a3e42fd372
    buildx_sha=7d2d7d6d4680aa349614965aaa33ccec43f1a9a21e908a5ce4cb6adfa5ad5141 ;;
  aarch64) cpu=arm64
    compose_sha=d26373b19e89160546d15407516cc59f453030d9bc5b43ba7faf16f7b4980137
    buildx_sha=50e85c4e290b698908421161c1aee069bcc5d4a65b7b7201bfac3a176b223a7e ;;
  *) die "仅支持 x86_64 / aarch64" ;;
esac
case "$ID" in
  ubuntu|debian) family=apt ;;
  rocky|almalinux|centos|rhel|fedora|alinux|tencentos|amzn)
    family=rpm
    pm=dnf; has dnf || pm=yum ;;
  alpine) family=apk ;;
  *) family=other; has docker || die "未适配 $ID，请先安装 Git 和 Docker" ;;
esac

if [ "$#" -gt 0 ]; then
  echo "$1" | grep -Eq '^[0-9a-f]{40}$' || die "需要完整 Git 提交号"
  if ! has git; then
    case "$family" in
      apt) apt-get update; apt-get install -y git ca-certificates ;;
      rpm) "$pm" install -y git ca-certificates ;;
      apk) apk add --no-cache git ca-certificates ;;
      *) die "请先安装 Git" ;;
    esac
  fi
  src=$(mktemp -d)
  cd "$src"
  git init -q
  git fetch -q --depth=1 https://github.com/zwgwl258/outlookEmailPlus.git "$1"
  git -c core.autocrlf=false checkout -q --detach "$1"
  echo "源码：$src"
else
  cd "$(dirname "$0")"
fi
[ -f compose.git.yml ] || die "缺少 compose.git.yml"
[ -z "${DOCKER_HOST:-}" ] || die "请使用本机 Docker，取消 DOCKER_HOST 后重试"
if ! has curl && ! has wget; then
  case "$family" in
    apt) apt-get update; apt-get install -y curl ;;
    rpm) "$pm" install -y curl ;;
    *) die "请先安装 curl 或 wget" ;;
  esac
fi
new_engine=no
if ! has docker; then
  new_engine=yes
  case "$family" in
    apt) apt-get update; apt-get install -y docker.io ;;
    apk) apk add --no-cache docker docker-cli-compose docker-cli-buildx ;;
    rpm)
      case "$ID" in
        alinux|tencentos|amzn) "$pm" install -y docker ;;
        *)
          repo=centos
          case "$ID" in fedora|rhel) repo=$ID ;; esac
          file=/etc/yum.repos.d/docker-ce.repo
          if [ ! -f "$file" ]; then
            tmp=$(mktemp)
            if has curl; then curl -fsSL "https://download.docker.com/linux/$repo/docker-ce.repo" -o "$tmp"
            else wget -O "$tmp" "https://download.docker.com/linux/$repo/docker-ce.repo"; fi
            install -m 644 "$tmp" "$file"
            unlink "$tmp"
          fi
          "$pm" install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin ;;
      esac ;;
  esac
  if [ "$family" = apk ]; then rc-update add docker default; rc-service docker start
  else systemctl enable --now docker; fi
fi
if [ "$new_engine" = yes ]; then
  for n in 1 2 3 4 5; do docker info >/dev/null 2>&1 && break; sleep 2; done
fi
docker info >/dev/null || die "本机 Docker 未运行，请启动后重试"

# 发行版可能只提供引擎。仅补装缺失的插件，不替换已有版本。
plugin() {
  dir=/usr/local/lib/docker/cli-plugins
  mkdir -p "$dir"
  dest="$dir/docker-$1"
  [ ! -e "$dest" ] || die "$dest 已存在但不可用，请检查"
  tmp=$(mktemp "$dir/.download.XXXXXXXX")
  url="https://github.com/docker/$1/releases/download/$2"
  if has curl; then curl -fsSL --retry 3 "$url" -o "$tmp"
  else wget -O "$tmp" "$url"; fi
  echo "$3  $tmp" | sha256sum -c -
  chmod 755 "$tmp"
  mv "$tmp" "$dest"
}
docker buildx version >/dev/null 2>&1 || plugin buildx "v0.29.1/buildx-v0.29.1.linux-$cpu" "$buildx_sha"
docker compose version >/dev/null 2>&1 || plugin compose "v2.40.3/docker-compose-linux-$arch" "$compose_sha"
docker buildx version
docker compose up --help | grep -q -- '--wait ' || die "请升级 Docker Compose 至支持 --wait 的版本"
state=/opt/outlook-email-plus

umask 077
mkdir -p "$state"
if [ ! -f "$state/.env" ]; then
  if [ -d "$state/data" ]; then echo "已有数据，请先恢复原 .env"; exit 1; fi
  key=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
  password=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  [ "${#key}" = 64 ] && [ "${#password}" = 32 ] || die "随机密钥生成失败"
  tmp=$(mktemp "$state/.env.XXXXXXXX")
  printf 'SECRET_KEY=%s\nLOGIN_PASSWORD=%s\n' "$key" "$password" > "$tmp"
  ln "$tmp" "$state/.env"
  unlink "$tmp"
fi
for field in SECRET_KEY LOGIN_PASSWORD; do
  grep -q "^${field}=." "$state/.env" || { echo "配置缺少 $field"; exit 1; }
done
mkdir -p "$state/data" "$state/runtime"
if [ ! -d "$state/plugins" ]; then cp -R plugins "$state/plugins"; fi
docker compose -p outlook-plus -f compose.git.yml up -d --build --wait --wait-timeout 180
echo "服务已就绪：http://127.0.0.1:5001"
echo "查看初始密码：grep '^LOGIN_PASSWORD=' $state/.env"
