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
- Caddy menerima HTTPS pada port publik 443 dan meneruskan WebSocket ke listener HAProxy khusus akun; HAProxy meneruskan stream ke inbound Xray loopback.
- Port Xray internal tidak boleh diekspos.
- Kredensial klien disimpan di database root-only dan konfigurasi Xray root-only.
- Link konfigurasi adalah rahasia; jangan tempelkan ke tiket publik, chat grup, atau repository.

## Fitur yang belum tersedia

Pembatasan koneksi bersamaan per akun Xray memiliki implementasi awal melalui HAProxy TCP `maxconn` per akun. Pemeriksaan otomatis CI telah lulus, tetapi implementasi ini belum diuji integrasi pada VPS staging, sehingga belum boleh dianggap siap produksi. Batas ini menghitung koneksi TCP/WebSocket aktif, bukan jumlah perangkat fisik. Pembatasan SSH concurrent-session per pengguna belum dibangun sebagai fitur kuota yang tervalidasi.

## Backup

Backup format VMBK2 menggunakan AES-256-CBC dengan PBKDF2 dan HMAC-SHA256 (encrypt-then-MAC). HMAC diverifikasi sebelum dekripsi, sehingga passphrase salah atau perubahan byte pada backup ditolak sebelum ekstraksi. Passphrase harus kuat (minimal 16 karakter) dan disimpan di password manager terpisah. File backup mengandung credential Xray; perlakukan sebagai rahasia. Backup format lama yang hanya menggunakan AES-CBC tanpa autentikasi tidak diterima oleh helper baru; buat backup baru setelah memperbarui sistem dan jangan menghapus salinan lama sampai backup baru diuji. Sebelum ekstraksi, restore memvalidasi daftar anggota arsip, menolak symlink/hardlink dan file khusus, membatasi ukuran, serta memeriksa skema dan keunikan data akun. Restore tetap mengubah konfigurasi layanan, sehingga harus diuji pada staging terlebih dahulu.

## Public GitHub

Repository publik hanya boleh berisi source code dan contoh konfigurasi tanpa rahasia. Jangan commit file konfigurasi aktual, database akun, backup, token, private key, atau file hasil generate untuk pelanggan.
