// =====================================================================
// SENAT GAMES — função "verificar-jogo" (Supabase Edge Function)
// Confere a autoria (código SG-xxxxxx no <head> do jogo publicado) e
// procura sinais de cópia: marcas, portais de jogos e nomes parecidos.
// Publicar: Supabase > Edge Functions > Deploy a new function > Via editor,
// nome "verificar-jogo", cole este arquivo e clique em Deploy.
// =====================================================================
import { createClient } from 'npm:@supabase/supabase-js@2';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const MARCAS = /\b(mario|luigi|sonic|pok[eé]mon|pikachu|minecraft|roblox|subway ?surfers?|fortnite|free ?fire|among ?us|disney|marvel|barbie|nintendo|zelda|kirby|pac-?man|angry ?birds|fnaf|five nights|geometry dash|candy crush|tetris)\b/i;
const PORTAIS = /(src|href)\s*=\s*["']?[^"'>]*(poki\.com|crazygames\.com|friv\.com|gamedistribution\.com|itch\.io|y8\.com|clickjogos\.com|kizi\.com|miniclip\.com|coolmathgames\.com)/i;

type Alerta = { tipo: string; texto: string };
const responder = (dados: unknown, status = 200) =>
  new Response(JSON.stringify(dados), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
const normal = (s: string) => (s || '').toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]/g, '');
function distancia(a: string, b: string) {
  const m = a.length, n = b.length; if (!m || !n) return Math.max(m, n);
  const d = Array.from({ length: m + 1 }, (_, i) => [i]);
  for (let j = 1; j <= n; j++) d[0][j] = j;
  for (let i = 1; i <= m; i++) for (let j = 1; j <= n; j++)
    d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
  return d[m][n];
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const SUPA = Deno.env.get('SUPABASE_URL')!;
    const ANON = Deno.env.get('SUPABASE_ANON_KEY')!;
    const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const comoUsuario = createClient(SUPA, ANON, { global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } } });
    const { data: { user } } = await comoUsuario.auth.getUser();
    if (!user) return responder({ erro: 'Entre na sua conta.' }, 401);
    const admin = createClient(SUPA, SERVICE);
    const { data: quem } = await admin.from('perfis').select('papel').eq('id', user.id).single();
    const professor = quem?.papel === 'professor';
    const corpo = await req.json().catch(() => ({}));

    // professor: confere de novo todos os jogos por link (rodar 1 vez por semana)
    if (corpo.todos) {
      if (!professor) return responder({ erro: 'Só professor.' }, 403);
      const { data: links } = await admin.from('jogos').select('id').eq('tipo', 'link');
      let n = 0;
      for (const j of links ?? []) { await verificar(admin, j.id, true); n++; }
      return responder({ verificados: n });
    }
    const { data: jogo } = await admin.from('jogos').select('id, dono').eq('id', corpo.jogo_id).maybeSingle();
    if (!jogo || (jogo.dono !== user.id && !professor)) return responder({ erro: 'Jogo não encontrado.' }, 404);
    return responder(await verificar(admin, jogo.id, false));
  } catch (e) {
    return responder({ erro: String(e?.message ?? e) }, 500);
  }
});

// deno-lint-ignore no-explicit-any
async function verificar(admin: any, id: string, semanal: boolean) {
  const { data: j } = await admin.from('jogos').select('*').eq('id', id).single();
  const { data: dono } = await admin.from('perfis').select('codigo_autoria').eq('id', j.dono).single();
  const alertas: Alerta[] = [];
  let html = '', autoria_ok = j.tipo === 'arquivo';

  if (j.tipo === 'link') {
    try {
      const r = await fetch(j.url, { redirect: 'follow', signal: AbortSignal.timeout(10000), headers: { 'User-Agent': 'SenatGames-Verificador/1.0' } });
      if (r.status === 401 || r.status === 403 || /vercel\.com\/(login|sso)/.test(r.url)) {
        alertas.push({ tipo: 'login', texto: 'O link pede login do Vercel. Use o endereço principal do projeto (produção).' });
      } else if (!r.ok) {
        alertas.push({ tipo: 'offline', texto: `O link não abriu (erro ${r.status}).` });
      }
      html = (await r.text()).slice(0, 3_000_000);
      const xfo = r.headers.get('x-frame-options'), csp = r.headers.get('content-security-policy') ?? '';
      if (xfo || /frame-ancestors/i.test(csp)) alertas.push({ tipo: 'iframe', texto: 'O site não deixa abrir o jogo dentro de outra página (X-Frame-Options/CSP).' });
      const tag = html.match(/<meta[^>]*name\s*=\s*["']senat-games["'][^>]*>/i)?.[0] ?? '';
      const codigo = tag.match(/content\s*=\s*["']([^"']+)["']/i)?.[1]?.trim();
      autoria_ok = !!codigo && codigo === dono.codigo_autoria;
      if (!autoria_ok) alertas.push({ tipo: 'autoria', texto: codigo ? `Código no jogo (${codigo}) é de outra conta` : 'Código de autoria não encontrado no <head> do jogo' });
    } catch (_) {
      alertas.push({ tipo: 'offline', texto: 'O link não respondeu em 10 segundos.' });
    }
  } else if (j.arquivo_path) {
    const { data } = await admin.storage.from('senat').download(j.arquivo_path);
    html = data ? (await data.text()).slice(0, 3_000_000) : '';
  }

  // checagem de cópia
  const titulo = html.match(/<title[^>]*>([^<]*)/i)?.[1] ?? '';
  const marca = [j.nome, j.como_jogar, titulo].join(' ').match(MARCAS);
  if (marca) alertas.push({ tipo: 'marca', texto: `Cita "${marca[0]}", marca ou personagem de outra empresa` });
  if (PORTAIS.test(html)) alertas.push({ tipo: 'portal', texto: 'O jogo carrega conteúdo de outro portal de jogos (Poki, CrazyGames, Friv…)' });
  const { data: outros } = await admin.from('jogos').select('nome').neq('id', j.id);
  const n = normal(j.nome);
  const parecido = (outros ?? []).find((o: { nome: string }) => {
    const m = normal(o.nome);
    return m && m !== n && (distancia(m, n) <= 2 || (n.length > 4 && (m.includes(n) || n.includes(m))));
  });
  if (parecido) alertas.push({ tipo: 'nome', texto: `Nome parecido com "${parecido.nome}": o professor vai comparar` });

  const mudanca: Record<string, unknown> = { autoria_ok, alertas, verificado_em: new Date().toISOString() };
  // na conferência semanal, jogo publicado que perdeu o código sai da vitrine
  if (semanal && j.tipo === 'link' && j.situacao === 'publicado' && !autoria_ok) {
    mudanca.situacao = 'oculto';
    mudanca.motivo = 'Conferência semanal: código de autoria sumiu ou o link parou de abrir';
  }
  await admin.from('jogos').update(mudanca).eq('id', j.id);
  return { autoria_ok, alertas };
}
