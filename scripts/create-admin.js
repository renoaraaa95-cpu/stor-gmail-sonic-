// Admin dibuat melalui Supabase Auth, lalu role dinaikkan satu kali via SQL Editor.
console.log(`1) Daftarkan akun admin melalui halaman Register website.
2) Buka Supabase Dashboard > Authentication > Users dan salin UUID akun tersebut.
3) Jalankan di SQL Editor:
   update public.profiles set role = 'admin' where id = 'UUID-AKUN-ADMIN';
4) Logout lalu login kembali. Jangan pernah memberi role admin dari frontend.`);
