// Mantém o Supabase "acordado".
// O plano grátis do Supabase pausa o projeto depois de 7 dias sem uso do banco.
// A Vercel chama este endereço 1 vez por dia (veja vercel.json) e ele escreve no banco.
// Também dá para abrir na mão: https://senatgames.vercel.app/api/acordar
const URL_SUPABASE = process.env.SUPABASE_URL || 'https://jwqlpkgjowvhhllbtdcc.supabase.co';
// chave pública (a mesma que já está no index.html)
const CHAVE = process.env.SUPABASE_ANON_KEY || 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imp3cWxwa2dqb3d2aGhsbGJ0ZGNjIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTYxMzQ3NDUsImV4cCI6MjExMTcxMDc0NX0.8V3HAORtxI5pXjPvDx4l8pIND05rVRFGtKPpEVZwQg8';

module.exports = async (req, res) => {
  const origem = req.headers['user-agent'] && req.headers['user-agent'].includes('vercel-cron') ? 'vercel-cron' : 'manual';
  try {
    const r = await fetch(URL_SUPABASE + '/rest/v1/rpc/acordar', {
      method: 'POST',
      headers: { apikey: CHAVE, Authorization: 'Bearer ' + CHAVE, 'Content-Type': 'application/json' },
      body: JSON.stringify({ p_origem: origem })
    });
    const texto = await r.text();
    res.setHeader('Cache-Control', 'no-store');
    res.status(r.ok ? 200 : 502).json({ ok: r.ok, banco: r.ok ? 'acordado' : 'erro', ultimo: texto.replace(/"/g, ''), origem });
  } catch (e) {
    res.status(500).json({ ok: false, erro: String(e) });
  }
};
