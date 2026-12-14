window.sonicReady = (async function () {
  const response = await fetch('/api/config');
  if (!response.ok) throw new Error('Konfigurasi Supabase tidak tersedia.');
  const config = await response.json();
  window.sonicSupabase = window.supabase.createClient(config.supabaseUrl, config.supabaseAnonKey);
})();
