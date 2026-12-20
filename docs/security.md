# Keamanan, model ancaman, dan batasan

## Lindungi akses administrator

- Gunakan SSH key untuk akun administrator VPS.
- Pertimbangkan membatasi SSH admin berdasarkan IP dan menonaktifkan login root berbasis password setelah akses key teruji.
- Simpan akses root hanya untuk administrator tepercaya.
- Perbarui Debian, Caddy, dan Xray secara berkala.
- Pantau `journalctl -u xray`, `journalctl -u caddy`, dan log expiry.
- Terapkan firewall pada VPS dan panel penyedia cloud.

## Akun SSH forwarding

Akun pelanggan dibuat dengan shell `nologin`, `MaxSessions 0`, dan forwarding TCP lokal. Pengaturan `PermitOpen any` bersifat luas dan berpotensi disalahgunakan sebagai relay terbuka oleh pemegang kredensial. Untuk produksi, batasi host/port tujuan berdasarkan layanan yang memang diizinkan dan monitor penggunaan.

Jangan mengubah aturan SSH tanpa memastikan sesi administrator tetap dapat masuk. Uji konfigurasi dengan `sshd -t` sebelum reload.

## Xray

- Xray hanya bind ke loopback (`127.0.0.1`).
- Caddy menerima HTTPS pada port publik 443 dan meneruskan WebSocket ke Xray.
- Port Xray internal tidak boleh diekspos.
- Kredensial klien disimpan di database root-only dan konfigurasi Xray root-only.
- Link konfigurasi adalah rahasia; jangan tempelkan ke tiket publik, chat grup, atau repository.

## Fitur yang belum tersedia

Tidak ada implementasi pembatasan concurrent connection per akun Xray pada versi ini. Statistik trafik atau jumlah byte tidak sama dengan jumlah koneksi aktif. Pembatasan SSH concurrent-session per pengguna juga belum dibangun sebagai fitur kuota yang tervalidasi.

## Backup

Backup dienkripsi dengan OpenSSL PBKDF2. Passphrase harus kuat dan disimpan di password manager terpisah. File backup mengandung credential Xray; perlakukan sebagai rahasia. Restore mengubah konfigurasi layanan, sehingga harus diuji pada staging terlebih dahulu.

## Public GitHub

Repository publik hanya boleh berisi source code dan contoh konfigurasi tanpa rahasia. Jangan commit file konfigurasi aktual, database akun, backup, token, private key, atau file hasil generate untuk pelanggan.
