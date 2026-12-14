# STOR GMAIL SONIC v2 — Supabase Edition

Backend SQLite telah diganti dengan Supabase Auth + PostgreSQL. UI portal dan panel admin dipertahankan.

## Instalasi
1. Extract ZIP dan masuk folder `stor-gmail-sonic`.
2. Jalankan `cp .env.example .env`, lalu isi `SUPABASE_URL` dan `SUPABASE_ANON_KEY` (publishable key `sb_publishable_...` atau anon JWT lama).
3. Di Supabase SQL Editor, schema awal `supabase/schema.sql` sudah dijalankan. Jalankan file tambahan `supabase/002_transaction_functions.sql` satu kali.
4. Jalankan `npm install`, lalu `npm start`.
5. Buka `http://localhost:3000`.

## Membuat admin
1. Daftarkan akun admin lewat halaman Register.
2. Buka Supabase Dashboard > Authentication > Users, salin UUID akun tersebut.
3. Di SQL Editor jalankan `update public.profiles set role = 'admin' where id = 'UUID-AKUN-ADMIN';`.
4. Logout lalu login lagi. Jangan pernah memberi role admin dari frontend.

## Catatan autentikasi
- Supabase Auth mengelola password dan sesi di browser.
- API mengirim access token sebagai Bearer; backend memvalidasi token dengan Supabase Auth.
- RLS membatasi data per pemilik. Operasi saldo/setoran/penarikan yang sensitif dijalankan melalui PostgreSQL RPC atomik.
- Jika Supabase mengaktifkan email confirmation, pengguna harus mengonfirmasi email sebelum dapat login. Untuk pendaftaran tanpa email confirmation, ubah pengaturan Confirm email di Supabase Auth sesuai kebijakan project.
- Jangan pernah menaruh service_role/secret key di browser. Versi ini hanya memerlukan URL dan publishable/anon key.

## Batasan versi migrasi
- Kode generator hanya menghasilkan kode reservasi internal, bukan akun Gmail.
- Referral ditampilkan sebagai data dasar; sistem reward referral dan pengaturan komunitas belum diimplementasikan.
- Sebelum produksi, lakukan uji signup, login, admin, setoran, penarikan, dan RLS di project staging.

### Update admin panel (12-12-2026)
- Query relasi profil pada setoran dan leaderboard kini memakai FK `deposits_user_id_fkey`; penarikan memakai `withdrawals_user_id_fkey` agar PostgREST tidak ambigu.
- Admin panel dirapikan menjadi navigasi halaman per bagian dan tampilan responsif.
- Logo Sonic berupa SVG lokal di `public/assets/sonic-mark.svg`.
- Tambahan kolom `PW` di Room & Tarif: jalankan `supabase/003_room_pw.sql` setelah `002_transaction_functions.sql` pada Supabase SQL Editor.

### Update fitur riwayat, PW room, dan tampilan (13-12-2026)
- Riwayat setoran anggota dilengkapi pencarian Gmail, filter status/tanggal/room, dan tampilan detail dengan timeline serta catatan admin. Endpoint detail hanya mengembalikan setoran milik anggota yang sedang login.
- PW tiap room yang diatur admin ditampilkan pada kartu room anggota. Pilihan Room 1/Room 2 membuka room terpilih secara fokus; anggota dapat kembali untuk memilih room lain.
- Panel admin Room & Tarif memakai tab terpisah per room agar pengaturan Room 1 dan Room 2 dibuka dan disimpan masing-masing.
- Aksen putih dipakai pada elemen form, PW, dan detail untuk kontras dengan tema dasar biru-hitam.
- Jika belum dilakukan, jalankan `supabase/003_room_pw.sql` satu kali di Supabase SQL Editor. File ini menambahkan kolom PW room yang dipakai fitur tersebut.


### Update komunitas WhatsApp dan penarikan (13-12-2026)
- Tombol Join Komunitas tampil di kanan atas portal anggota. Admin mengatur tautan grup/saluran melalui Admin > Pengumuman > Link Join Komunitas WhatsApp. Terima format undangan `https://chat.whatsapp.com/...` atau saluran `https://whatsapp.com/channel/...`.
- Pengajuan penarikan menampilkan spinner selama 3 detik setelah permintaan berhasil disimpan, lalu konfirmasi bahwa pengajuan berhasil dan menunggu persetujuan admin.
- Admin harus mentransfer dana secara manual terlebih dahulu, lalu klik “Sudah transfer & setujui”. Status penarikan berubah menjadi disetujui. Tombol penolakan mengembalikan saldo cadangan sesuai fungsi transaksi yang sudah ada.
- Tidak ada transfer bank/e-wallet otomatis; aplikasi tidak terhubung ke API penyedia pembayaran.
- Tidak memerlukan migrasi SQL tambahan: pengaturan komunitas memakai tabel `website_settings` yang sudah ada pada `schema.sql`.


## Pembaruan fitur portal
- Filter riwayat Gmail/status/tanggal/room dan reset filter tersedia pada halaman Setoran.
- Login mendukung email atau username. Untuk login username, jalankan migrasi `supabase/004_final_features.sql` agar RPC `resolve_login_email` tersedia.
- Foto profil dapat dipilih dari galeri; gambar diperkecil di browser dan disimpan pada kolom `profiles.avatar_url` sebagai data URL.
- Link komunitas default: https://t.me/+f02JVNZ4zdM0OTk1. Logo memakai URL GitHub yang diminta.
- Room ditampilkan dua kolom; pemilihan room meminta password room. Setiap harga ditampilkan per Gmail.
- Pengajuan setoran dan penarikan menampilkan jeda spinner 3 detik sebelum konfirmasi berhasil.

### Admin dan perubahan email/password login
Role `admin` lama tetap memiliki akses admin penuh. Migrasi menambahkan `admin_level` (1 atau 2), tetapi akun admin perlu ditetapkan manual di SQL Editor, misalnya:
```sql
update public.profiles set admin_level=1 where id='UUID_ADMIN_UTAMA';
update public.profiles set admin_level=2 where id='UUID_ADMIN_OPERATOR';
```
Alamat email admin pada pesan awal sama dua kali; gunakan dua akun Auth/UUID yang berbeda untuk memisahkan admin utama dan operator.

**Penting:** alur persetujuan perubahan email/password akun login memerlukan implementasi server dengan Supabase Service Role Key dan penyimpanan rahasia terenkripsi. Versi ZIP ini tidak menyimpan password baru atau mengklaim perubahan akun telah dilakukan; jangan memasukkan password ke catatan/pengumuman. Lakukan perubahan kredensial melalui Supabase Auth setelah persetujuan admin sampai alur aman tersebut diaktifkan.

### Migrasi database
Setelah tiga SQL awal dijalankan, jalankan `supabase/004_final_features.sql` satu kali.


## Perbaikan login & tema (paket perbaikan)
- Endpoint `/api/me` tidak lagi meminta kolom `admin_level` saat login. Ini mencegah login berhasil di Supabase tetapi portal kembali tertahan di form login jika migrasi level admin belum dijalankan.
- Login memakai email tetap bisa tanpa migrasi username. Login memakai username memerlukan `supabase/004_final_features.sql`.
- Parameter `email` dan `password` lama pada URL otomatis dibersihkan dari address bar; jangan pernah membagikan kredensial melalui URL.
- Tema anggota dan panel admin diperbarui menjadi biru, hijau, dan putih.

### Urutan SQL yang harus dijalankan
Di Supabase Dashboard → SQL Editor, jalankan satu per satu sesuai urutan:
1. `supabase/schema.sql` (sekali untuk database baru).
2. `supabase/002_transaction_functions.sql`.
3. `supabase/003_room_pw.sql`.
4. `supabase/004_final_features.sql`.

Jika schema awal dan SQL 002/003 sudah pernah dijalankan, jangan mengulang schema awal; jalankan migrasi yang belum ada saja.

### Jika login masih gagal
1. Pastikan `.env` berada sejajar dengan `package.json` dan memuat `SUPABASE_URL` serta `SUPABASE_ANON_KEY`.
2. Hentikan server (Ctrl+C), lalu jalankan `npm start` kembali setelah mengubah `.env`.
3. Coba login dengan email terlebih dahulu. Setelah itu uji username setelah migrasi 004 selesai.
4. Periksa terminal server dan Supabase → Authentication → Users. Pastikan akun memang terdaftar dan email sudah dikonfirmasi bila Confirm Email aktif.
5. Jangan kirim password ke chat atau memasukkannya ke URL.


## Penyesuaian tema dan pemilihan room
- Navigasi bawah aktif kini memakai latar biru muda dan ikon/teks biru tua agar label tetap terbaca.
- Kartu kode referral, statistik referral, kode generator, notifikasi, dan komponen lain yang sebelumnya gelap kini memakai latar terang dan teks kontras.
- Pemilihan Room 1/Room 2 tidak lagi meminta password. Pengguna cukup mengetuk room yang aktif; pilihan room dipakai untuk pengajuan setoran.
- Password room tidak ditampilkan pada halaman anggota. Kolom password lama di database boleh tetap ada dan tidak digunakan oleh alur pemilihan room.
