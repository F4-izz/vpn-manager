# Panduan instalasi

## 1. DNS

Buat DNS A record:
- Host/name: subdomain yang dipilih (contoh `vpn`)
- Value: IPv4 publik VPS

Tunggu propagasi dan verifikasi dari terminal:

```bash
getent ahostsv4 vpn.example.com
```

Jika ada AAAA record, pastikan IPv6 benar-benar aktif pada VPS dan firewall. Hapus AAAA yang salah.

## 2. Firewall

Izinkan TCP 22, 80, dan 443. Jangan membuka rentang TCP 11000–11999 (Xray) atau 12000–12999 (HAProxy) ke publik. Semua listener tersebut hanya bind ke loopback. Jika menggunakan UFW:

```bash
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw status
```

Periksa juga firewall di panel penyedia VPS.

## 3. Bootstrap

Tinjau script terlebih dahulu, lalu jalankan dari root:

```bash
sudo VPN_DOMAIN=vpn.example.com bash install/bootstrap-debian12.sh
```

Script memasang Caddy, HAProxy, serta Xray. Xray dan HAProxy hanya menerima koneksi pada loopback; Caddy merutekan jalur WebSocket akun ke listener HAProxy terkait. Script menggunakan repository paket resmi Caddy dan installer upstream Xray pada revisi yang dipatok. Versi Xray Core juga dipatok ke `v26.11.9`; installer upstream memverifikasi checksum SHA-256 arsip rilis sebelum memasangnya. Perbarui pin versi secara terencana setelah memeriksa rilis dan checksum upstream.

## 4. Pasang menu akun

Upload `scripts/account-manager.sh` ke VPS, lalu:

```bash
sudo bash account-manager.sh install
sudo vpn-manager
```

## 5. Verifikasi layanan

```bash
systemctl is-active xray
systemctl is-active caddy
systemctl is-active ssh
curl -I https://vpn.example.com
```

TLS hanya berhasil jika DNS mengarah ke VPS dan TCP 80/443 dapat dijangkau.
