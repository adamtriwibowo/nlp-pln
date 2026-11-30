# Deploy ke VPS

Semua perintah di server dijalankan oleh pemilik. Isi `<IP>`, `<user>`, dan domain sesuai VPS Anda.
Jangan menempelkan isi `.env`, token, atau kata sandi ke chat atau ke berkas yang di-commit.

## Cara cepat (skrip)

Setelah record **A** domain mengarah ke VPS (Ubuntu 24.04):

1. Di laptop (PowerShell, dari folder repo, Docker Desktop menyala):

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\infra\kirim-ke-vps.ps1 -Ip <IP>
   ```

   Mengirim PDF, dump database, nama model, dan skrip pemasang. Kunci API dan token tidak dikirim.

2. Di VPS sebagai `root`:

   ```bash
   bash ~/k2-upload/vps-setup.sh
   ```

   Skrip meminta domain dan kunci OpenRouter, membuat kata sandi serta token baru, mengatur Docker,
   firewall, swap, cadangan harian, lalu memverifikasi. Aman dijalankan ulang: `.env` yang ada
   dipertahankan dan database berisi tidak ditimpa.

Bagian di bawah adalah langkah manual yang setara, serta cara memperbarui dan memulihkan.

## 0. Yang perlu disiapkan

| Hal | Keterangan |
|---|---|
| VPS | Ubuntu 24.04, minimal 2 vCPU, 4 GB RAM, 40 GB SSD (embedding dan LLM lewat OpenRouter) |
| Akses | SSH ke VPS; port 22, 80, 443 terbuka (cek juga firewall di panel penyedia) |
| Domain | Record **A** mengarah ke IP VPS. Tanpa domain: pakai `<IP-dengan-tanda-minus>.sslip.io`, mis. `203-0-113-7.sslip.io` |
| Dari laptop | PDF di `data/raw/` (tidak ada di git) dan kunci OpenRouter |

Hanya Caddy yang membuka port ke internet. PostgreSQL, API, dan web ada di jaringan internal Compose.

## 1. Siapkan server

```bash
ssh <user>@<IP>
sudo apt update && sudo apt upgrade -y && sudo apt install -y git
curl -fsSL https://get.docker.com -o get-docker.sh && sudo sh get-docker.sh
sudo usermod -aG docker $USER        # lalu keluar dan masuk SSH lagi
sudo ufw allow OpenSSH
sudo ufw allow 80,443/tcp
sudo ufw allow 443/udp
sudo ufw enable
```

Build web butuh memori. Bila RAM 4 GB atau kurang, tambahkan swap:

```bash
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

## 2. Ambil kode dan isi `.env`

```bash
git clone https://github.com/adamtriwibowo/nlp-pln.git k2-rag
cd k2-rag
cp .env.production.example .env
chmod 600 .env
openssl rand -hex 24      # jalankan 4 kali: POSTGRES_PASSWORD, ADMIN_TOKEN, REVIEW_TOKEN, JWT_SECRET
nano .env                 # isi APP_DOMAIN, rahasia, kunci OpenRouter, LLM_MODEL, JUDGE_MODEL
```

`APP_DOMAIN` diisi nama domain saja, tanpa `https://`. `JUDGE_MODEL` harus berbeda dari `LLM_MODEL`.

## 3. Salin PDF korpus (dari laptop)

Di PowerShell laptop, dari folder repo:

```powershell
scp data/raw/*.pdf <user>@<IP>:k2-rag/data/raw/
```

Bila pernah mengunggah dokumen lewat admin, salin juga `data/manifest.uploads.yaml`.

Di server, beri hak tulis kepada pengguna di dalam kontainer (UID 1000) dan kepada Anda
sendiri (agar `git pull` tetap bisa memperbarui `data/`):

```bash
sudo chown -R 1000:$(id -g) data runs
sudo chmod -R g+rwX data runs
sudo find data runs -type d -exec chmod g+s {} +
```

## 4. Isi database

Agar perintah berikutnya pendek:

```bash
echo "alias k2dc='docker compose --env-file .env -f infra/docker-compose.yml'" >> ~/.bashrc
source ~/.bashrc
```

Pilih salah satu.

### Cara A: pindahkan database dari laptop (disarankan)

Membawa embedding, antrean review beserta skornya, dan riwayat pertanyaan.

Di laptop (PowerShell). Berkas dump jangan disimpan di dalam repo dan jangan di-commit:

```powershell
docker exec infra-db-1 pg_dump -U k2 -d k2rag -Fc -f /tmp/k2rag.dump
docker cp infra-db-1:/tmp/k2rag.dump $HOME\k2rag.dump
scp $HOME\k2rag.dump <user>@<IP>:
```

Di server:

```bash
k2dc up -d --wait db
k2dc exec -T db pg_restore -U k2 -d k2rag --no-owner --exit-on-error < ~/k2rag.dump
k2dc up -d --build
```

Hapus dump setelah berhasil: `rm ~/k2rag.dump` di server dan `Remove-Item $HOME\k2rag.dump` di laptop.

### Cara B: database baru

```bash
k2dc up -d --build
k2dc exec api k2 ingest      # PDF -> chunk -> database
k2dc exec api k2 index       # embedding lewat OpenRouter (hanya chunk api_allowed)
```

Antrean review kosong sampai ada run evaluasi dan `k2 review-seed`.

## 5. Verifikasi

```bash
k2dc ps                                   # caddy, web, api, db: running/healthy; migrate: exited (0)
curl -s https://<domain>/api/health       # {"status":"ok","db":"ok","llm":"ok"}
curl -s -o /dev/null -w '%{http_code}\n' https://<domain>/api/review/items   # 401
k2dc exec api k2 ask "Apa itu SLO?"
```

Lalu dari peramban:

1. Buka `https://<domain>`, ajukan pertanyaan, klik sitasi, pastikan PDF terbuka dengan sorotan.
2. Buka `/masuk`, masuk dengan token reviewer dan nama, buka `/review`.
3. Masuk dengan token admin, buka `/admin`.
4. Dari laptop, pastikan database tidak terbuka: `Test-NetConnection <IP> -Port 5432` harus gagal.

Sertifikat HTTPS dibuat Caddy otomatis pada permintaan pertama. Bila gagal, lihat `k2dc logs caddy`
(penyebab umum: DNS belum mengarah ke VPS atau port 80/443 tertutup).

## 6. Memperbarui

Cadangkan dulu (bagian 7), lalu:

```bash
cd ~/k2-rag
git pull
k2dc up -d --build        # migrasi Alembic berjalan otomatis sebelum API menyala
docker image prune -f
```

Tindakan admin (reindex, ubah flag, ubah dataset) mengubah berkas di `data/` pada server. Bila
`git pull` menolak karena itu:

```bash
git stash push -- data && git pull && git stash pop
```

Selesaikan konflik bila muncul; jangan membuang perubahan `data/eval` tanpa memeriksanya.

## 7. Cadangan dan pemulihan

```bash
mkdir -p ~/backups
k2dc exec -T db pg_dump -U k2 -d k2rag -Fc > ~/backups/k2rag-$(date +%F).dump
tar czf ~/backups/data-$(date +%F).tar.gz data .env
chmod 600 ~/backups/*
```

Cadangan harian (`crontab -e`, ganti `<user>`):

```cron
15 2 * * * cd /home/<user>/k2-rag && docker compose --env-file .env -f infra/docker-compose.yml exec -T db pg_dump -U k2 -d k2rag -Fc > /home/<user>/backups/k2rag-$(date +\%F).dump && find /home/<user>/backups -name 'k2rag-*.dump' -mtime +14 -delete
```

Simpan salinan di luar VPS. Memulihkan (menimpa isi database saat ini):

```bash
k2dc stop api
k2dc exec -T db pg_restore -U k2 -d k2rag --clean --if-exists --no-owner < ~/backups/<berkas>.dump
k2dc up -d
```

## 8. Kembali ke versi sebelumnya

Bila versi baru membawa migrasi, turunkan dulu skema memakai kode yang baru
(`k2dc run --rm api alembic downgrade <revisi-lama>`), kemudian:

```bash
git checkout <commit-lama>
k2dc up -d --build
```

## 9. Pemecahan masalah

| Gejala | Periksa |
|---|---|
| `isi APP_DOMAIN di .env` | `--env-file .env` terpakai dan variabel sudah diisi |
| `api` tidak healthy | `k2dc logs api migrate`; kata sandi database harus sama dengan saat volume dibuat |
| `llm: error` pada health | Kunci OpenRouter dan koneksi keluar server |
| Reindex gagal `Permission denied` | Ulangi perintah hak tulis di bagian 3 |
| Login berhasil tetapi tetap diminta masuk | Situs harus diakses lewat HTTPS (cookie `Secure`) |
| Build berhenti tanpa pesan jelas | Memori habis; tambahkan swap (bagian 1) |
| Jawaban 429 | Rate limit per IP atau `DAILY_COST_LIMIT_USD` tercapai |

## 10. Catatan keamanan

- `.env` hanya ada di server (`chmod 600`). Pakai token dan kata sandi baru, bukan dari laptop.
- `/api/documents/{id}/file` bersifat publik untuk **semua** dokumen di manifest. Jangan mengunggah
  SOP internal atau dokumen rahasia ke server ini.
- Rate limit dan antrean job disimpan di memori, jadi API dijalankan dengan satu proses.
- `TRUST_PROXY=true` aman hanya karena API tidak membuka port dan semua permintaan lewat Caddy.
- Disarankan: login SSH dengan kunci, nonaktifkan login kata sandi, aktifkan pembaruan keamanan otomatis.
- Belum diterapkan dari PRD: preferensi provider tanpa penyimpanan data di OpenRouter dan log JSON
  terstruktur. Atur privasi akun OpenRouter lewat dasbornya.
