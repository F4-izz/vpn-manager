# VPN Manager

VPN Manager adalah kumpulan script Bash untuk membantu administrator VPS Debian 12 mengelola layanan SSH forwarding dan Xray (VMess, VLESS, Trojan) di server yang dimiliki atau dioperasikan dengan izin.

> **Status proyek: experimental / belum siap produksi.** Script harus ditinjau, diuji di VPS staging, dan disesuaikan dengan kebijakan penyedia VPS serta hukum yang berlaku sebelum digunakan untuk pelanggan.

## Fitur

- Bootstrap dependensi untuk Debian 12.
- Caddy sebagai reverse proxy HTTPS dengan sertifikat otomatis Let's Encrypt.
- Xray WebSocket per akun pada localhost untuk VMess, VLESS, dan Trojan.
- HAProxy TCP listener khusus per akun dengan nilai `connection_limit` yang dapat diatur administrator.
- Pembuatan dan penghapusan akun SSH forwarding-only.
- Pembuatan dan penghapusan klien Xray.
- Masa aktif akun dan pembersihan akun Xray/SSH yang kedaluwarsa melalui cron.
- Backup konfigurasi dan database akun yang dienkripsi dengan passphrase.

## Struktur repository

```text
vpn-manager/
├── README.md
├── .gitignore
├── install/
│   └── bootstrap-debian12.sh
├── scripts/
│   └── account-manager.sh
├── config/
│   └── xray.example.json
├── docs/
│   ├── installation.md
│   ├── operations.md
│   └── security.md
└── backups/
    └── .gitkeep
```

## Persyaratan

- VPS Debian 12 fresh install.
- Akses root/sudo.
- Domain milik Anda dengan DNS A record menuju IPv4 VPS.
- TCP 80 dan 443 dapat dijangkau dari internet untuk penerbitan sertifikat.
- TCP 22 dapat dijangkau untuk administrasi SSH.
- Waktu sistem tersinkronisasi (systemd-timesyncd atau chrony).

Pastikan record AAAA hanya ada bila IPv6 VPS benar-benar dikonfigurasi dan dapat dijangkau.

## Instalasi

1. Buat repository GitHub **Public**. Repository publik hanya boleh berisi source code dan contoh konfigurasi tanpa rahasia. Jangan pernah memasukkan kredensial, database akun, private key, backup, atau konfigurasi server aktual.
2. Upload isi repository ini melalui GitHub: **Add file → Upload files**.
3. Masuk ke VPS Debian 12 dan tinjau source code sebelum menjalankannya.
4. Ambil file bootstrap dari repository Anda atau upload manual ke VPS.
5. Jalankan:

```bash
sudo VPN_DOMAIN=trial.4sep.my.id bash install/bootstrap-debian12.sh
```

Domain yang direncanakan untuk deployment ini adalah `trial.4sep.my.id`; pastikan DNS A record-nya sudah mengarah ke IPv4 VPS. Script menolak menimpa konfigurasi Xray yang sudah ada.

Setelah bootstrap selesai, upload `scripts/account-manager.sh` ke VPS lalu jalankan:

```bash
sudo bash account-manager.sh install
sudo vpn-manager
```

## Port

| Port | Fungsi | Ekspos ke publik |
|---|---|---|
| TCP 22 | SSH | Ya, batasi sumber IP admin jika memungkinkan |
| TCP 80 | ACME HTTP challenge / redirect | Ya |
| TCP 443 | Caddy HTTPS dan WebSocket | Ya |
| TCP 11000–11999 | Xray inbound per akun (loopback) | **Tidak** |
| TCP 12000–12999 | HAProxy listener per akun (loopback) | **Tidak** |
| TCP 19999 | HAProxy stats (loopback) | **Tidak** |

Xray inbounds hanya listen pada `127.0.0.1`. Jangan membuka port 11000–11999, 12000–12999, atau 19999 di firewall maupun security group.

## Catatan fitur dan batasan

- Akun SSH dibuat tanpa shell interaktif (`nologin`) dan diarahkan menjadi forwarding-only. Uji klien SSH yang akan digunakan sebelum dipakai pelanggan.
- SSH `PermitOpen any` memungkinkan forwarding ke tujuan TCP mana pun. Untuk layanan produksi, pertimbangkan membatasi host/port tujuan sesuai kebutuhan.
- VMess/VLESS/Trojan memakai WebSocket melalui Caddy TLS. Format link yang dihasilkan harus diuji dengan aplikasi klien yang Anda dukung.
- Pembersihan akun dijalankan setiap jam melalui cron. Waktu expiry disimpan dalam UTC.
- Masa perpanjangan dihitung dari waktu saat perintah dijalankan, bukan dari tanggal expiry lama.
- Backup dienkripsi dengan passphrase yang dimasukkan saat proses backup. Simpan passphrase secara aman di luar VPS. Kehilangan passphrase berarti backup tidak dapat dipulihkan.
- Restore mengembalikan database dan konfigurasi layanan; akun Linux SSH pada VPS baru tidak otomatis dibuat ulang.
- Batas koneksi per akun kini memiliki implementasi awal melalui listener HAProxy TCP khusus akun. Fitur masih eksperimental dan belum boleh digunakan untuk pelanggan sampai pengujian integrasi N/N+1, isolasi akun, reconnect, restart, expiry, dan rollback berhasil pada staging.
- **Batas sesi SSH per akun belum diimplementasikan sebagai kuota concurrent-session yang terukur.**
- Script ini belum menjalani audit keamanan independen, uji beban, atau uji pemulihan bencana.

## Keamanan repository Public

Jangan commit file berikut:
- `accounts.json`
- password/UUID/token pelanggan
- `/etc/ssl`, private key, sertifikat privat
- `/opt/vpn-manager/backup`
- file `.env` dan kredensial API
- output konfigurasi pelanggan

`.gitignore` membantu mencegah commit tidak sengaja, tetapi bukan pengganti pemeriksaan sebelum push. Jika rahasia pernah ter-commit, menghapus file pada commit berikutnya tidak menghapusnya dari riwayat Git; rotasi rahasia dan pembersihan riwayat mungkin diperlukan.

## Penggunaan yang bertanggung jawab

Gunakan hanya pada server dan jaringan yang Anda miliki atau memiliki izin untuk kelola. Patuhi ketentuan penyedia VPS, operator jaringan, serta peraturan yang berlaku. Jangan gunakan layanan ini untuk menghindari kontrol akses tanpa izin atau aktivitas yang melanggar hukum.

## Dokumentasi

- [Instalasi](docs/installation.md)
- [Operasional akun](docs/operations.md)
- [Keamanan dan batasan](docs/security.md)
