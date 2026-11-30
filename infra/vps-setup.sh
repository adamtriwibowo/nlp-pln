#!/usr/bin/env bash
# One-command install of K2-RAG on an Ubuntu VPS. Run as root:
#   bash /root/k2-upload/vps-setup.sh
# The folder holding this script is filled by infra/kirim-ke-vps.ps1 (PDFs, database dump,
# model names). Safe to run again: it keeps an existing .env and never overwrites a database.
set -euo pipefail

REPO_URL="https://github.com/adamtriwibowo/nlp-pln.git"
APP_DIR="${APP_DIR:-/root/k2-rag}"
BACKUP_DIR="${BACKUP_DIR:-/root/backups}"
UPLOAD="$(cd "$(dirname "$0")" && pwd)"

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33mPERHATIAN: %s\033[0m\n' "$*"; }
die() { printf '\033[31mGAGAL: %s\033[0m\n' "$*" >&2; exit 1; }
trap 'die "perintah pada baris $LINENO berhenti dengan galat. Perbaiki, lalu jalankan skrip ini lagi."' ERR

[ "$(id -u)" -eq 0 ] || die "jalankan sebagai root."
command -v apt-get >/dev/null || die "skrip ini untuk Ubuntu/Debian."

dc() { (cd "$APP_DIR" && docker compose --env-file .env -f infra/docker-compose.yml "$@"); }
env_get() { sed -n "s/^$1=//p" "$2" | tail -1 | tr -d '\r'; }
env_set() { # file key value
  grep -v "^$2=" "$1" >"$1.tmp" || true
  printf '%s=%s\n' "$2" "$3" >>"$1.tmp"
  mv "$1.tmp" "$1"
}
ask() { # variable, prompt, [secret]
  local value=""
  while [ -z "$value" ]; do
    if [ "${3:-}" = secret ]; then
      read -rsp "$2: " value || die "masukan terputus."
      echo
    else
      read -rp "$2: " value || die "masukan terputus."
    fi
    value="$(printf '%s' "$value" | tr -d ' \r\t')"
  done
  printf -v "$1" '%s' "$value"
}

step "1/8 Paket dasar"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq </dev/null
apt-get install -y -qq git curl openssl ca-certificates ufw iproute2 </dev/null >/dev/null

step "2/8 Docker"
if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
  sh /tmp/get-docker.sh </dev/null
fi
systemctl enable --now docker >/dev/null 2>&1 || true
docker info >/dev/null 2>&1 || die "layanan Docker tidak berjalan (cek: systemctl status docker)."
docker compose version >/dev/null 2>&1 || die "plugin 'docker compose' tidak tersedia."

step "3/8 Firewall dan memori"
# keep the SSH port that is actually in use, otherwise enabling the firewall would lock us out
ssh_ports="$({
  sshd -T 2>/dev/null | awk '$1 == "port" {print $2}'
  echo "${SSH_CONNECTION:-}" | awk '{print $4}'
} | grep -E '^[0-9]+$' | sort -u || true)"
[ -n "$ssh_ports" ] || ssh_ports=22
if {
  for p in $ssh_ports; do ufw allow "$p/tcp" >/dev/null; done
  ufw allow 80/tcp >/dev/null && ufw allow 443/tcp >/dev/null && ufw allow 443/udp >/dev/null
  ufw --force enable >/dev/null
}; then
  echo "Firewall aktif. Port SSH:" $ssh_ports "- ditambah 80 dan 443."
else
  warn "firewall (ufw) tidak bisa diaktifkan; atur firewall di panel penyedia VPS."
fi
mem_mb="$(awk '/MemTotal/ {print int($2 / 1024)}' /proc/meminfo)"
if [ "$mem_mb" -lt 6000 ] && [ "$(wc -l </proc/swaps)" -le 1 ]; then
  if [ ! -f /swapfile ]; then
    fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null
  fi
  if swapon /swapfile; then
    grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
    echo "Swap 2 GB aktif (RAM ${mem_mb} MB)."
  else
    warn "swap tidak bisa dibuat; build bisa kehabisan memori."
  fi
fi

step "4/8 Kode aplikasi"
if [ -d "$APP_DIR/.git" ]; then
  git -C "$APP_DIR" pull --ff-only </dev/null || warn "git pull dilewati (ada perubahan lokal); lihat docs/DEPLOY.md bagian 6."
else
  git clone -q "$REPO_URL" "$APP_DIR" </dev/null
fi
cd "$APP_DIR"

step "5/8 Konfigurasi (.env)"
if [ -f .env ]; then
  echo ".env sudah ada, dipakai apa adanya."
else
  models="$UPLOAD/models.env"
  domain="" api_key="" llm="" judge="" embed=""
  if [ -f "$models" ]; then
    llm="$(env_get LLM_MODEL "$models")"
    judge="$(env_get JUDGE_MODEL "$models")"
    embed="$(env_get EMBEDDING_MODEL "$models")"
  fi
  ask domain "Domain yang sudah diarahkan ke VPS ini (contoh: k2.domainanda.com)"
  domain="${domain#http://}"
  domain="${domain#https://}"
  domain="${domain%%/*}"
  [[ "$domain" =~ ^[A-Za-z0-9.-]+$ ]] || die "nama domain tidak valid: $domain"
  ask api_key "Kunci API OpenRouter (tidak tampil saat ditempel)" secret
  [ -n "$llm" ] || ask llm "LLM_MODEL (model penjawab)"
  [ -n "$judge" ] || ask judge "JUDGE_MODEL (juri, harus berbeda)"
  [ "$llm" != "$judge" ] || die "JUDGE_MODEL harus berbeda dari LLM_MODEL."
  (
    umask 077
    cp .env.production.example .env.new
    env_set .env.new APP_DOMAIN "$domain"
    env_set .env.new POSTGRES_PASSWORD "$(openssl rand -hex 24)"
    env_set .env.new ADMIN_TOKEN "$(openssl rand -hex 24)"
    env_set .env.new REVIEW_TOKEN "$(openssl rand -hex 24)"
    env_set .env.new JWT_SECRET "$(openssl rand -hex 32)"
    env_set .env.new OPENROUTER_API_KEY "$api_key"
    env_set .env.new LLM_MODEL "$llm"
    env_set .env.new JUDGE_MODEL "$judge"
    [ -z "$embed" ] || env_set .env.new EMBEDDING_MODEL "$embed"
    mv .env.new .env
  )
  unset api_key
  echo ".env dibuat dengan kata sandi dan token baru."
fi
chmod 600 .env
DOMAIN="$(env_get APP_DOMAIN .env)"
[ -n "$DOMAIN" ] || die "APP_DOMAIN kosong di $APP_DIR/.env"

domain_ip="$(getent ahostsv4 "$DOMAIN" | awk 'NR == 1 {print $1}' || true)"
if [ -z "$domain_ip" ]; then
  warn "domain $DOMAIN belum bisa ditemukan di DNS. HTTPS baru berfungsi setelah record A mengarah ke VPS ini."
elif ! hostname -I 2>/dev/null | tr ' ' '\n' | grep -qx "$domain_ip" && [ "${domain_ip%%.*}" != 127 ]; then
  warn "domain $DOMAIN mengarah ke $domain_ip, bukan alamat antarmuka server ($(hostname -I 2>/dev/null)). Abaikan bila VPS memakai NAT."
fi

step "6/8 Dokumen korpus"
shopt -s nullglob
pdfs=("$UPLOAD"/*.pdf)
[ ${#pdfs[@]} -eq 0 ] || cp -f "${pdfs[@]}" data/raw/
[ ! -f "$UPLOAD/manifest.uploads.yaml" ] || cp -n "$UPLOAD/manifest.uploads.yaml" data/ || true
missing=""
for f in $(sed -n 's/^ *file: *\([^ #]*\).*/\1/p' data/manifest.yaml | tr -d '\r'); do
  [ -f "data/raw/$f" ] || missing="$missing $f"
done
[ -z "$missing" ] || die "PDF belum ada:$missing. Jalankan infra/kirim-ke-vps.ps1 di laptop, lalu ulangi."
echo "PDF lengkap."
# the API container runs as UID 1000; root keeps group access so git pull still works
chown -R 1000:0 data runs
chmod -R g+rwX data runs
find data runs -type d -exec chmod g+s {} +

others="$(ss -ltnpH '( sport = :80 or sport = :443 )' 2>/dev/null || true)"
if [ -n "$others" ] && [ -z "$(dc ps -q caddy 2>/dev/null)" ]; then
  echo "$others"
  die "port 80/443 sudah dipakai program lain (mis. nginx/apache). Hentikan dulu, lalu ulangi."
fi

step "7/8 Build dan jalankan (pertama kali bisa 5-15 menit)"
dc build </dev/null
dc up -d --wait db </dev/null
sql() { dc exec -T db psql -U k2 -d k2rag -tAc "$1" </dev/null | tr -d '\r'; }
dump="$UPLOAD/k2rag.dump"
if [ "$(sql "select to_regclass('public.alembic_version') is null")" = t ] && [ -f "$dump" ]; then
  echo "Memindahkan database dari laptop..."
  dc exec -T db pg_restore -U k2 -d k2rag --no-owner --exit-on-error --single-transaction <"$dump"
  rm -f "$dump"
  echo "Database dipulihkan; berkas dump di server dihapus."
elif [ -f "$dump" ]; then
  warn "database sudah berisi data, dump tidak dipakai. Hapus bila tidak perlu: rm $dump"
fi
dc up -d --wait --wait-timeout 300 </dev/null
if [ "$(sql 'select count(*) from chunks')" = 0 ]; then
  echo "Database kosong: ingest dan index..."
  dc exec -T api k2 ingest </dev/null
  dc exec -T api k2 index </dev/null
fi

cat >/usr/local/bin/k2dc <<EOF
#!/bin/sh
cd "$APP_DIR" && exec docker compose --env-file .env -f infra/docker-compose.yml "\$@"
EOF
chmod 755 /usr/local/bin/k2dc

mkdir -p "$BACKUP_DIR" && chmod 700 "$BACKUP_DIR"
if [ -d /etc/cron.daily ]; then
  cat >/etc/cron.daily/k2rag-backup <<EOF
#!/bin/sh
set -e
umask 077
out="$BACKUP_DIR/k2rag-\$(date +%F).dump"
k2dc() { /usr/local/bin/k2dc "\$@"; }
k2dc exec -T db pg_dump -U k2 -d k2rag -Fc >"\$out.tmp" && mv "\$out.tmp" "\$out"
find "$BACKUP_DIR" -name 'k2rag-*.dump' -mtime +14 -delete
EOF
  chmod 755 /etc/cron.daily/k2rag-backup
fi

step "8/8 Verifikasi"
curl_opts=(-sS --max-time 15 --resolve "$DOMAIN:443:127.0.0.1")
[ "$DOMAIN" != localhost ] || curl_opts+=(-k) # local test only: self-signed certificate
health=""
for _ in $(seq 1 18); do
  health="$(curl "${curl_opts[@]}" "https://$DOMAIN/api/health" 2>/dev/null || true)"
  [ -z "$health" ] || break
  sleep 5
done
dc ps --format 'table {{.Service}}\t{{.State}}\t{{.Status}}' </dev/null
if [ -z "$health" ]; then
  warn "aplikasi menyala, tetapi HTTPS belum menjawab. Pastikan DNS mengarah ke VPS dan port 80/443 terbuka,"
  warn "lalu cek: k2dc logs caddy"
  exit 1
fi
echo "health: $health"
case "$health" in
  *'"llm":"ok"'*) ;;
  *) warn "LLM belum 'ok'. Periksa kunci OpenRouter di $APP_DIR/.env lalu jalankan: k2dc up -d --force-recreate api" ;;
esac
code="$(curl "${curl_opts[@]}" -o /dev/null -w '%{http_code}' "https://$DOMAIN/api/review/items")"
[ "$code" = 401 ] || die "halaman review tanpa login seharusnya ditolak (401), didapat $code."

cat <<EOF

Selesai. Situs: https://$DOMAIN
  Penilai : https://$DOMAIN/masuk   (token REVIEW_TOKEN + nama)
  Admin   : https://$DOMAIN/masuk   (token ADMIN_TOKEN)
Lihat token (jangan dibagikan di chat):
  grep -E '^(ADMIN|REVIEW)_TOKEN=' $APP_DIR/.env
Perintah harian: k2dc ps | k2dc logs api | k2dc restart
Cadangan database otomatis tiap hari di $BACKUP_DIR (simpan 14 hari).
EOF
