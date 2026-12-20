# Rencana pengujian VPS staging

Dokumen ini adalah runbook pengujian integrasi untuk branch
`feature/v2.2-connection-limiter`. Jalankan hanya pada VPS staging Debian 12
yang bersih dan berada di bawah kendali administrator. Jangan gunakan VPS
produksi atau akun pelanggan pada tahap ini.

## 1. Gerbang sebelum instalasi

Pastikan seluruh butir berikut benar:

- [ ] VPS staging baru / bersih; tidak ada konfigurasi Xray, Caddy, atau HAProxy
  yang perlu dipertahankan.
- [ ] Debian 12 x86_64 dan akses root/sudo tersedia.
- [ ] DNS A untuk subdomain staging menunjuk ke IPv4 publik VPS staging yang
  benar. Periksa dari VPS dan panel DNS; bootstrap hanya memeriksa bahwa DNS
  resolve, bukan mencocokkan IP dengan alamat VPS.
- [ ] Jika ada AAAA record, IPv6 benar-benar diarahkan dan firewall-nya siap;
  jika tidak, hapus AAAA yang keliru.
- [ ] Firewall provider dan firewall OS mengizinkan TCP 22, 80, 443. Jangan
  membuka TCP 11000–11999 atau 12000–12999 ke publik.
- [ ] Akses SSH administrator kedua sudah diuji sebelum perubahan firewall.
- [ ] Snapshot VPS diambil jika provider mendukungnya.

Jika salah satu butir belum terpenuhi, hentikan proses. Jangan jalankan
bootstrap pada VPS yang berisi konfigurasi atau layanan yang harus dipertahankan.

## 2. Pemeriksaan sebelum bootstrap

Dari direktori checkout branch yang akan diuji:

```bash
git status --short
git branch --show-current
git log -1 --oneline
```

Pastikan branch adalah `feature/v2.2-connection-limiter`, working tree bersih,
dan commit yang diuji adalah commit terbaru yang CI-nya lulus.

Tinjau script bootstrap sebelum menjalankannya. Jalankan hanya setelah
memastikan domain staging dan alamat VPS benar:

```bash
sudo VPN_DOMAIN=trial.example.com bash install/bootstrap-debian12.sh
```

Ganti domain contoh dengan subdomain staging yang benar. Bootstrap memasang
paket dan mengubah konfigurasi layanan pada VPS; tindakan ini bukan dry-run.

## 3. Verifikasi dasar setelah bootstrap

```bash
sudo systemctl --no-pager --full status xray caddy haproxy ssh
sudo ss -lntp
sudo xray run -test -config /usr/local/etc/xray/config.json
sudo haproxy -c -f /etc/haproxy/haproxy.cfg
sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
curl -I https://trial.example.com
```

Pastikan listener internal Xray, HAProxy, dan statistik HAProxy hanya bind ke
127.0.0.1. Port publik yang diharapkan adalah 22, 80, dan 443. Respons HTTP
untuk path yang belum terdaftar dapat berupa 404; yang penting TLS/Caddy dapat
dijangkau dan layanan sehat.

Kemudian salin `scripts/account-manager.sh` dari commit yang sama ke VPS dan
pasang menu:

```bash
sudo bash account-manager.sh install
sudo vpn-manager
```

Jangan buat akun pelanggan nyata. Gunakan nama dan kredensial uji saja.

## 4. Uji batas koneksi per akun

Buat dua akun uji Xray dengan batas yang berbeda, misalnya akun A = 2 dan
akun B = 3. Simpan link uji secara rahasia; jangan tempelkan ke issue publik,
chat grup, atau log yang dibagikan.

Lakukan pengujian dengan klien WebSocket yang dapat mempertahankan koneksi
bersamaan dan mengonfirmasi koneksi benar-benar aktif:

1. Buka dua koneksi aktif untuk akun A; keduanya harus berhasil.
2. Buka koneksi ketiga untuk akun A; amati apakah menunggu dalam antrean lalu
   gagal setelah `timeout queue 5s`. Jangan menganggapnya berhasil ditolak
   tanpa mengamati perilaku aktual.
3. Pastikan akun B masih dapat membuka koneksi sesuai limitnya.
4. Putuskan satu koneksi A, lalu coba koneksi A baru; koneksi baru harus bisa
   masuk setelah slot tersedia.
5. Ubah limit A melalui menu 11 ketika ada sesi aktif. Catat apakah restart
   layanan memutus sesi aktif dan apakah limit baru berlaku.
6. Uji restart Xray, HAProxy, dan Caddy, lalu pastikan akun A dan B dapat
   tersambung kembali.
7. Hapus akun A dan pastikan route Caddy, listener HAProxy, inbound Xray, dan
   record database A hilang; akun B tetap bekerja.

Jangan gunakan sekadar jumlah perangkat sebagai ukuran. Satu perangkat dapat
membuka beberapa koneksi WebSocket; fitur ini membatasi koneksi TCP aktif,
bukan jumlah perangkat fisik.

## 5. Uji expiry, backup, dan restore

- Buat akun uji dengan masa aktif singkat dan jalankan expiry cleanup secara
  manual; pastikan hanya akun kedaluwarsa yang dihapus.
- Buat backup terenkripsi baru, simpan salinan di luar VPS, dan pisahkan
  passphrase dari file backup.
- Uji decrypt dengan passphrase benar, passphrase salah, dan file yang diubah.
- Uji restore hanya pada staging dan pastikan database serta konfigurasi
  layanan tervalidasi sebelum layanan dimuat ulang.
- Catat bahwa akun Linux SSH tidak otomatis direkonstruksi pada VPS baru dari
  backup database.

## 6. Kriteria lulus / gagal

Pengujian staging dinyatakan lulus hanya jika:

- Semua layanan aktif dan konfigurasi valid.
- Listener internal tidak terbuka pada interface publik.
- N koneksi untuk satu akun berhasil; koneksi N+1 mengikuti antrean/timeout
  yang telah ditetapkan.
- Limit akun lain tidak terpengaruh.
- Slot tersedia kembali setelah koneksi ditutup.
- Perubahan limit, restart, expiry, dan delete tidak merusak akun lain.
- Backup dapat dipulihkan di staging dan file rusak/passphrase salah ditolak.
- Tidak ada kredensial atau file konfigurasi sensitif masuk ke repository.

Catat output perintah, versi paket, waktu pengujian, serta log layanan. Redaksi
credential, token path, alamat IP publik, dan data pribadi sebelum membagikan
hasil.

## 7. Rollback dan penghentian

Jika layanan gagal, jangan lanjut membuat akun. Simpan log dan snapshot,
hentikan pengujian, lalu pulihkan snapshot VPS staging atau lakukan rollback
terencana. Jangan menyalin konfigurasi staging ke produksi.

Belum boleh membuat PR/merge ke `main` atau memindahkan layanan ke produksi
sampai hasil pengujian runtime ditinjau dan disetujui.
