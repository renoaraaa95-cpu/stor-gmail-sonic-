require('dotenv').config();
const express = require('express');
const helmet = require('helmet');
const rateLimit = require('express-rate-limit');
const path = require('path');
const { createClient } = require('@supabase/supabase-js');

const app = express();
const PORT = Number(process.env.PORT) || 3000;
const URL = process.env.SUPABASE_URL;
const KEY = process.env.SUPABASE_ANON_KEY || process.env.SUPABASE_PUBLISHABLE_KEY;
if (!URL || !KEY) throw new Error('SUPABASE_URL dan SUPABASE_ANON_KEY wajib diatur di .env');
const rootClient = createClient(URL, KEY, { auth: { persistSession: false, autoRefreshToken: false } });

app.disable('x-powered-by');
app.use(helmet({ contentSecurityPolicy: { directives: { defaultSrc: ["'self'"], scriptSrc: ["'self'", 'https://cdn.jsdelivr.net'], styleSrc: ["'self'", "'unsafe-inline'", 'https://fonts.googleapis.com'], fontSrc: ["'self'", 'https://fonts.gstatic.com', 'data:'], imgSrc: ["'self'", 'data:', 'https:'], connectSrc: ["'self'", 'https://*.supabase.co', 'wss://*.supabase.co'] } } }));
app.use(express.json({ limit: '100kb' }));
app.use('/api', rateLimit({ windowMs: 60_000, limit: 120, standardHeaders: 'draft-7', legacyHeaders: false }));
app.get('/api/config', (_req, res) => res.json({ supabaseUrl: URL, supabaseAnonKey: KEY }));

function clientFor(token) {
  return createClient(URL, KEY, { auth: { persistSession: false, autoRefreshToken: false }, global: { headers: { Authorization: `Bearer ${token}` } } });
}
async function auth(req, res, next) {
  const token = String(req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  if (!token) return res.status(401).json({ error: 'Silakan login terlebih dahulu.' });
  const { data, error } = await rootClient.auth.getUser(token);
  if (error || !data.user) return res.status(401).json({ error: 'Sesi login tidak valid atau sudah berakhir.' });
  req.user = data.user; req.token = token; req.supabase = clientFor(token); next();
}
async function admin(req, res, next) {
  const { data, error } = await req.supabase.from('profiles').select('role,status').eq('id', req.user.id).maybeSingle();
  if (error || data?.role !== 'admin' || data?.status !== 'active') return res.status(404).send('Not Found');
  req.adminProfile = data; next();
}
const fail = (res, error, status = 400) => res.status(status).json({ error: error?.message || 'Permintaan gagal.' });
const roomShape = r => ({ ...r, price: r.price_per_email });

app.get('/api/me', auth, async (req, res) => {
  const [p, b] = await Promise.all([
    req.supabase.from('profiles').select('id,username,display_name,avatar_url,referral_code,role,status').eq('id', req.user.id).single(),
    req.supabase.from('balances').select('available,reserved,lifetime_earned').eq('user_id', req.user.id).single()
  ]);
  if (p.error || b.error) return fail(res, p.error || b.error, 500);
  if (p.data.status !== 'active') return res.status(403).json({ error: 'Akun sedang dinonaktifkan.' });
  res.json({ user: { ...p.data, email: req.user.email, ...b.data } });
});

app.get('/api/dashboard', auth, async (req, res) => {
  const [ds, activity, balance, announcement, rooms] = await Promise.all([
    req.supabase.from('deposits').select('status').eq('user_id', req.user.id),
    req.supabase.from('deposits').select('id,status,total_amount,created_at').eq('user_id', req.user.id).order('created_at', { ascending: false }).limit(5),
    req.supabase.from('balances').select('*').eq('user_id', req.user.id).single(),
    req.supabase.from('announcements').select('title,body,published_at').eq('published', true).order('id', { ascending: false }).limit(1).maybeSingle(),
    req.supabase.from('rooms').select('id,name,price_per_email,description,active,daily_limit,generator_quota,pw').order('id')
  ]);
  const err = [ds, activity, balance, announcement, rooms].find(x => x.error); if (err) return fail(res, err.error, 500);
  const counts = {}; for (const d of ds.data) counts[d.status] = (counts[d.status] || 0) + 1;
  const stats = Object.entries(counts).map(([status, count]) => ({ status, count }));
  res.json({ stats, activity: activity.data, balance: balance.data, announcement: announcement.data && { ...announcement.data, created_at: announcement.data.published_at }, rooms: rooms.data.map(roomShape) });
});
app.get('/api/community-link', auth, async (req,res)=>{const {data,error}=await req.supabase.from('website_settings').select('value').eq('key','community_whatsapp').maybeSingle();if(error)return fail(res,error);res.json({url:typeof data?.value?.url==='string'?data.value.url:''});});
app.get('/api/rooms', auth, async (req, res) => { const { data, error } = await req.supabase.from('rooms').select('*').order('id'); if (error) return fail(res,error); res.json({ rooms: data.map(roomShape) }); });

app.get('/api/leaderboard', auth, async (req, res) => {
  const period = req.query.period === 'month' ? 'month' : 'week';
  const since = new Date(Date.now() - (period === 'month' ? 30 : 7) * 86400000).toISOString();
  const { data, error } = await req.supabase.from('deposits').select('user_id,profiles!deposits_user_id_fkey(username),deposit_emails(id)').eq('status','approved').gte('reviewed_at', since);
  if (error) return fail(res,error);
  const counts = new Map(); for (const d of data) { const name = d.profiles?.username || 'User'; const v = counts.get(d.user_id) || { username:name, acc:0 }; v.acc += (d.deposit_emails || []).length; counts.set(d.user_id,v); }
  res.json({ period, rows: [...counts.values()].sort((a,b)=>b.acc-a.acc || a.username.localeCompare(b.username)).slice(0,10) });
});

app.post('/api/deposits', auth, async (req, res) => {
  const emails = Array.isArray(req.body.emails) ? req.body.emails.map(x=>String(x).trim().toLowerCase()).filter(Boolean) : [];
  if (!req.body.confirmed || emails.length !== (req.body.emails || []).length) return res.status(400).json({error:'Konfirmasi wajib dan alamat Gmail harus diisi.'});
  const { data, error } = await req.supabase.rpc('submit_deposit', { p_room_id: Number(req.body.roomId), p_emails: emails });
  if (error) return fail(res,error); res.json({ ok:true, id:data });
});
app.get('/api/deposits', auth, async (req,res) => {
  const { data, error } = await req.supabase.from('deposits').select('id,room_id,status,total_amount,email_count,created_at,reviewed_at,note,rooms(name,description),deposit_emails(email)').eq('user_id',req.user.id).order('created_at',{ascending:false}).limit(100);
  if(error) return fail(res,error); res.json({deposits:data.map(d=>({...d,room_name:d.rooms?.name || 'Room',room_description:d.rooms?.description||'',email_preview:(d.deposit_emails||[]).map(x=>x.email).join(', '),rooms:undefined,deposit_emails:undefined}))});
});
app.get('/api/deposits/:id', auth, async (req,res) => {
  const {data,error}=await req.supabase.from('deposits').select('id,status,total_amount,email_count,created_at,reviewed_at,note,rooms(name,description),deposit_emails(email)').eq('id',req.params.id).eq('user_id',req.user.id).maybeSingle();
  if(error)return fail(res,error); if(!data)return res.status(404).json({error:'Detail setoran tidak ditemukan.'});
  res.json({deposit:{...data,room_name:data.rooms?.name||'Room',room_description:data.rooms?.description||'',emails:(data.deposit_emails||[]).map(x=>x.email),rooms:undefined,deposit_emails:undefined}});
});
app.post('/api/withdrawals', auth, async (req,res) => {
  const {method,ownerName,accountNumber,amount}=req.body;
  const n=Number(amount); if(!Number.isSafeInteger(n)) return res.status(400).json({error:'Nominal penarikan tidak valid.'});
  const {data,error}=await req.supabase.rpc('request_withdrawal',{p_method:method,p_owner_name:String(ownerName||''),p_account_number:String(accountNumber||''),p_amount:n});
  if(error) return fail(res,error); res.json({ok:true,id:data});
});
app.get('/api/ledger', auth, async (req,res)=>{const {data,error}=await req.supabase.from('balance_transactions').select('*').eq('user_id',req.user.id).order('created_at',{ascending:false}).limit(100);if(error)return fail(res,error);res.json({items:data});});
app.post('/api/generate', auth, async (req,res)=>{const {data,error}=await req.supabase.rpc('generate_reservation_codes',{p_room_id:Number(req.body.roomId),p_quantity:Number(req.body.quantity)});if(error)return fail(res,error);res.json({ok:true,codes:data,notice:'Kode reservasi internal. Bukan akun atau alamat Gmail.'});});
app.get('/api/profile', auth, async(req,res)=>{
  try {
    const {data:profile,error:profileError}=await req.supabase.from('profiles')
      .select('username,display_name,referral_code')
      .eq('id',req.user.id).single();
    if(profileError) throw profileError;

    const [refsResult,rewardsResult]=await Promise.all([
      req.supabase.from('referrals')
        .select('id,status,created_at')
        .eq('inviter_id',req.user.id)
        .order('created_at',{ascending:false}),
      req.supabase.from('referral_rewards')
        .select('amount')
        .eq('user_id',req.user.id)
    ]);

    if(refsResult.error) throw refsResult.error;
    if(rewardsResult.error) throw rewardsResult.error;

    const refs=refsResult.data||[];
    const rewards=rewardsResult.data||[];

    res.json({
      profile:{...profile,email:req.user.email},
      referrals:refs,
      stats:{
        joined:refs.length,
        qualified:refs.filter(x=>x.status==='qualified'||x.status==='rewarded').length,
        reward:rewards.reduce((sum,x)=>sum+Number(x.amount||0),0)
      }
    });
  } catch(e) { fail(res,e,500); }
});
app.put('/api/profile', auth, async(req,res)=>{const name=String(req.body.displayName||'').trim().slice(0,40);if(name.length<2)return res.status(400).json({error:'Nama minimal 2 karakter.'});const {error}=await req.supabase.from('profiles').update({display_name:name}).eq('id',req.user.id);if(error)return fail(res,error);res.json({ok:true});});
app.put('/api/profile/avatar',auth,async(req,res)=>{const avatar=String(req.body.avatar||'');if(!/^data:image\/(jpeg|png|webp);base64,/.test(avatar)||avatar.length>95000)return res.status(400).json({error:'Foto tidak valid atau terlalu besar. Pilih foto lain.'});const {error}=await req.supabase.from('profiles').update({avatar_url:avatar}).eq('id',req.user.id);if(error)return fail(res,error);res.json({ok:true});});

// Admin API: semua endpoint diperiksa role di server dan juga dibatasi RLS.
app.get('/api/admin/overview',auth,admin,async(req,res)=>{
  const count = async (table, filters=[]) => { let q=req.supabase.from(table).select('*',{count:'exact',head:true}); for(const [k,v] of filters) q=q.eq(k,v); const r=await q; if(r.error) throw r.error; return r.count||0; };
  try { const [users,active,deposits,pending,approved,rejected,withdrawals]=await Promise.all([count('profiles',[['role','user']]),count('profiles',[['role','user'],['status','active']]),count('deposits'),count('deposits',[['status','pending']]),count('deposits',[['status','approved']]),count('deposits',[['status','rejected']]),count('withdrawals')]);res.json({users,active,deposits,pending,approved,rejected,withdrawals}); } catch(e){fail(res,e,500);}
});

app.get('/api/admin/referral',auth,admin,async(req,res)=>{
  try {
    const [setting,refs,rewards] = await Promise.all([
      req.supabase.from('website_settings').select('value').eq('key','referral_reward_amount').maybeSingle(),
      req.supabase.from('referrals').select('id,inviter_id,invited_id,status,created_at,qualified_at,rewarded_at').order('created_at',{ascending:false}).limit(300),
      req.supabase.from('referral_rewards').select('amount').limit(10000)
    ]);
    if(setting.error) throw setting.error;
    if(refs.error) throw refs.error;
    if(rewards.error) throw rewards.error;

    const ids = [...new Set((refs.data||[]).flatMap(x=>[x.inviter_id,x.invited_id]))];
    let profiles = [];
    if(ids.length) {
      const result = await req.supabase.from('profiles').select('id,username').in('id',ids);
      if(result.error) throw result.error;
      profiles = result.data||[];
    }
    const names = Object.fromEntries(profiles.map(x=>[x.id,x.username]));
    const rows = refs.data||[];
    const paid = rewards.data||[];

    res.json({
      amount:Number(setting.data?.value||0),
      stats:{
        joined:rows.length,
        qualified:rows.filter(x=>x.status==='qualified'||x.status==='rewarded').length,
        rewarded:rows.filter(x=>x.status==='rewarded').length,
        paid:paid.reduce((sum,x)=>sum+Number(x.amount||0),0)
      },
      referrals:rows.map(x=>({
        ...x,
        inviter_name:names[x.inviter_id]||'Pengguna',
        invited_name:names[x.invited_id]||'Pengguna'
      }))
    });
  } catch(e) { fail(res,e,500); }
});

app.put('/api/admin/referral',auth,admin,async(req,res)=>{
  const amount = Number(req.body.amount);
  if(!Number.isSafeInteger(amount)||amount<0||amount>1000000000)
    return res.status(400).json({error:'Nominal reward harus berupa bilangan bulat Rp0 sampai Rp1.000.000.000.'});
  const {error} = await req.supabase.rpc('admin_set_referral_reward',{p_amount:amount});
  if(error) return fail(res,error,409);
  res.json({ok:true});
});
app.get('/api/admin/users',auth,admin,async(req,res)=>{const {data,error}=await req.supabase.from('profiles').select('id,email,username,status,created_at,balances(available)').eq('role','user').order('created_at',{ascending:false}).limit(300);if(error)return fail(res,error);res.json({users:data.map(u=>({...u,available:u.balances?.available||0}))});});
app.get('/api/admin/deposits',auth,admin,async(req,res)=>{const {data,error}=await req.supabase.from('deposits').select('*,profiles!deposits_user_id_fkey(username),rooms(name),deposit_emails(email)').order('created_at',{ascending:false}).limit(300);if(error)return fail(res,error);res.json({deposits:data.map(d=>({...d,username:d.profiles?.username||'User',room_name:d.rooms?.name||'Room',emails:(d.deposit_emails||[]).map(x=>x.email).join('\n'),profiles:undefined,rooms:undefined,deposit_emails:undefined}))});});
app.post('/api/admin/deposits/:id/review',auth,admin,async(req,res)=>{const {status,note}=req.body;const {error}=await req.supabase.rpc('review_deposit',{p_deposit_id:req.params.id,p_status:status,p_note:String(note||'')});if(error)return fail(res,error,409);res.json({ok:true});});
app.get('/api/admin/withdrawals',auth,admin,async(req,res)=>{const {data,error}=await req.supabase.from('withdrawals').select('*,profiles!withdrawals_user_id_fkey(username)').order('created_at',{ascending:false}).limit(300);if(error)return fail(res,error);res.json({withdrawals:data.map(w=>({...w,username:w.profiles?.username||'User',profiles:undefined}))});});
app.post('/api/admin/withdrawals/:id/review',auth,admin,async(req,res)=>{const {error}=await req.supabase.rpc('review_withdrawal',{p_withdrawal_id:req.params.id,p_status:req.body.status,p_note:String(req.body.note||'')});if(error)return fail(res,error,409);res.json({ok:true});});
app.get('/api/admin/rooms',auth,admin,async(req,res)=>{const {data,error}=await req.supabase.from('rooms').select('*').order('id');if(error)return fail(res,error);res.json({rooms:data.map(roomShape)});});
app.put('/api/admin/rooms/:id',auth,admin,async(req,res)=>{const {price,active,dailyLimit,quota,pw}=req.body;const p=Number(price),d=Math.max(1,Math.min(500,Number(dailyLimit)||50)),q=Math.max(0,Math.min(10000,Number(quota)||0));if(!Number.isSafeInteger(p)||p<0)return res.status(400).json({error:'Tarif tidak valid.'});const {error}=await req.supabase.from('rooms').update({price_per_email:p,active:!!active,daily_limit:d,generator_quota:q,pw:String(pw||'').slice(0,100)}).eq('id',req.params.id);if(error)return fail(res,error);res.json({ok:true});});
app.get('/api/admin/community-link',auth,admin,async(req,res)=>{const {data,error}=await req.supabase.from('website_settings').select('value').eq('key','community_whatsapp').maybeSingle();if(error)return fail(res,error);res.json({url:typeof data?.value?.url==='string'?data.value.url:''});});
app.put('/api/admin/community-link',auth,admin,async(req,res)=>{const url=String(req.body.url||'').trim();if(url&&!/^https:\/\/(t\.me\/|telegram\.me\/)[A-Za-z0-9_+/?=&.-]+$/i.test(url))return res.status(400).json({error:'Masukkan link grup atau saluran Telegram yang valid (https://t.me/... atau https://telegram.me/...).'});const {error}=await req.supabase.from('website_settings').upsert({key:'community_whatsapp',value:{url},updated_at:new Date().toISOString()},{onConflict:'key'});if(error)return fail(res,error);res.json({ok:true});});
app.get('/api/admin/announcement',auth,admin,async(req,res)=>{const {data,error}=await req.supabase.from('announcements').select('*').order('id',{ascending:false}).limit(1).maybeSingle();if(error)return fail(res,error);res.json({announcement:data});});
app.put('/api/admin/announcement',auth,admin,async(req,res)=>{const title=String(req.body.title||'').trim().slice(0,100),body=String(req.body.body||'').trim().slice(0,1000);if(!title||!body)return res.status(400).json({error:'Judul dan isi wajib diisi.'});const {data,error:readErr}=await req.supabase.from('announcements').select('id').order('id',{ascending:false}).limit(1).maybeSingle();if(readErr)return fail(res,readErr);const result=data?await req.supabase.from('announcements').update({title,body,published_at:new Date().toISOString()}).eq('id',data.id):await req.supabase.from('announcements').insert({title,body,published:true});if(result.error)return fail(res,result.error);res.json({ok:true});});

const adminPage = (_req,res)=>res.sendFile(path.join(__dirname,'../public/admin/index.html'));
app.get(['/admin','/admin/','/admin/setoran','/admin/penarikan','/admin/pengguna','/admin/room-tarif','/admin/pengumuman','/admin/referral'],adminPage);
app.use('/admin-assets',express.static(path.join(__dirname,'../public/admin')));
app.use(express.static(path.join(__dirname,'../public')));
app.get('*',(_req,res)=>res.sendFile(path.join(__dirname,'../public/index.html')));
app.use((err,_req,res,_next)=>{console.error(err);res.status(500).json({error:'Terjadi kesalahan server.'});});
app.listen(PORT,'0.0.0.0',()=>console.log(`STOR GMAIL SONIC aktif di http://localhost:${PORT} — Supabase PostgreSQL`));
