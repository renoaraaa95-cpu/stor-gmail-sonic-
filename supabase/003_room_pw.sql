-- STOR GMAIL SONIC: kolom PW tambahan untuk pengaturan Room & Tarif.
-- Jalankan SATU KALI setelah schema.sql dan 002_transaction_functions.sql.
alter table public.rooms add column if not exists pw text not null default '';
