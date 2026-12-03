-- =====================================================================
-- SENAT GAMES — banco de dados (Supabase / Postgres)
-- Como usar: Supabase > SQL Editor > New query > cole tudo > Run.
-- Pode rodar de novo sem problema (cria só o que falta).
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- PERFIS (um por conta) ----------
create table if not exists public.perfis (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  nome_criador text unique check (char_length(nome_criador) between 2 and 30),
  turma text,
  papel text not null default 'aluno' check (papel in ('aluno', 'professor')),
  bloqueado boolean not null default false,
  codigo_autoria text not null unique default ('SG-' || upper(substr(md5(gen_random_uuid()::text), 1, 6))),
  criado_em timestamptz not null default now()
);

-- cria o perfil sozinho quando alguém se cadastra (Google ou código no e-mail)
create or replace function public.criar_perfil() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.perfis (id, email) values (new.id, lower(new.email)) on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists ao_criar_usuario on auth.users;
create trigger ao_criar_usuario after insert on auth.users
  for each row execute function public.criar_perfil();

create or replace function public.eh_professor() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.perfis where id = auth.uid() and papel = 'professor' and not bloqueado);
$$;

-- o aluno não pode mudar o próprio papel, bloqueio ou código
create or replace function public.proteger_perfil() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(auth.role(), '') = 'service_role' or public.eh_professor() then return new; end if;
  new.papel := old.papel; new.bloqueado := old.bloqueado;
  new.codigo_autoria := old.codigo_autoria; new.email := old.email;
  return new;
end $$;
drop trigger if exists proteger_perfil on public.perfis;
create trigger proteger_perfil before update on public.perfis
  for each row execute function public.proteger_perfil();

-- avisa no cadastro se o e-mail já tem conta
create or replace function public.email_cadastrado(p_email text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from auth.users where lower(email) = lower(trim(p_email)));
$$;

-- ---------- JOGOS ----------
create table if not exists public.jogos (
  id uuid primary key default gen_random_uuid(),
  dono uuid not null references public.perfis(id) on delete cascade,
  nome text not null check (char_length(nome) between 2 and 30),
  genero text not null check (genero in ('Ação','Aventura','Corrida','Plataforma','Quebra-cabeça','Quiz','Esporte','Logística','Matemática')),
  tela text not null check (tela in ('Celular','Computador','Os dois')),
  como_jogar text not null check (char_length(como_jogar) between 10 and 200),
  equipe text check (char_length(equipe) <= 120),
  tipo text not null check (tipo in ('link','arquivo')),
  url text unique check (url is null or url ~* '^https://[a-z0-9-]+\.(vercel\.app|github\.io)(/[a-z0-9._-]+)*/?$'),
  arquivo_path text,
  arquivo_hash text unique,
  capa_url text,
  situacao text not null default 'revisao' check (situacao in ('revisao','publicado','devolvido','oculto')),
  motivo text,
  autoria_ok boolean not null default false,
  alertas jsonb not null default '[]'::jsonb,
  verificado_em timestamptz,
  criado_em timestamptz not null default now(),
  publicado_em timestamptz,
  constraint link_ou_arquivo check ((tipo = 'link' and url is not null) or (tipo = 'arquivo' and arquivo_path is not null))
);
create unique index if not exists jogos_nome_unico on public.jogos (lower(nome));
create index if not exists jogos_dono on public.jogos (dono);

-- regras: limite de 10, todo envio volta para revisão, aluno não se autopublica
create or replace function public.regras_jogo() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(auth.role(), '') = 'service_role' or current_setting('sg.sistema', true) = 'on' then return new; end if;
  if public.eh_professor() then
    if tg_op = 'UPDATE' and new.situacao = 'publicado' and old.situacao <> 'publicado' then new.publicado_em := now(); end if;
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.dono <> auth.uid() then raise exception 'Você só pode enviar jogos na sua conta.'; end if;
    if exists (select 1 from perfis where id = new.dono and (bloqueado or nome_criador is null)) then
      raise exception 'Complete seu perfil (ou fale com o professor se a conta estiver bloqueada).';
    end if;
    if (select count(*) from jogos where dono = new.dono) >= 10 then
      raise exception 'Limite de 10 jogos atingido. Exclua ou substitua um jogo.';
    end if;
    new.situacao := 'revisao'; new.motivo := null; new.publicado_em := null;
    new.autoria_ok := (new.tipo = 'arquivo'); new.alertas := '[]'::jsonb; new.verificado_em := null;
    return new;
  end if;
  -- UPDATE feito pelo dono
  new.dono := old.dono;
  if new.tipo is distinct from old.tipo or new.url is distinct from old.url
     or new.arquivo_hash is distinct from old.arquivo_hash or lower(new.nome) <> lower(old.nome) then
    new.situacao := 'revisao'; new.motivo := null;
    new.autoria_ok := (new.tipo = 'arquivo'); new.alertas := '[]'::jsonb; new.verificado_em := null;
  else
    new.autoria_ok := old.autoria_ok; new.alertas := old.alertas; new.verificado_em := old.verificado_em;
    if new.situacao is distinct from old.situacao then new.situacao := old.situacao; end if;
    new.motivo := old.motivo;
  end if;
  new.publicado_em := old.publicado_em;
  return new;
end $$;
drop trigger if exists regras_jogo on public.jogos;
create trigger regras_jogo before insert or update on public.jogos
  for each row execute function public.regras_jogo();

-- lista de nomes e links para a checagem de nome parecido (sem dados pessoais)
create or replace function public.nomes_de_jogos() returns table (id uuid, nome text, url text)
language sql stable security definer set search_path = public as $$
  select id, nome, url from public.jogos;
$$;

-- ---------- VOTOS, REAÇÕES, COMENTÁRIOS, DENÚNCIAS ----------
create table if not exists public.votos (
  jogo_id uuid not null references public.jogos(id) on delete cascade,
  aparelho text not null check (char_length(aparelho) between 8 and 64),
  estrelas smallint not null check (estrelas between 1 and 5),
  rede text,
  atualizado_em timestamptz not null default now(),
  primary key (jogo_id, aparelho)
);
create table if not exists public.reacoes (
  jogo_id uuid not null references public.jogos(id) on delete cascade,
  aparelho text not null check (char_length(aparelho) between 8 and 64),
  frase text not null check (frase in ('Muito divertido','Desafio na medida','Visual bonito','Quero mais fases')),
  primary key (jogo_id, aparelho)
);
create table if not exists public.comentarios (
  id uuid primary key default gen_random_uuid(),
  jogo_id uuid not null references public.jogos(id) on delete cascade,
  autor uuid not null references public.perfis(id) on delete cascade,
  texto text not null check (char_length(texto) between 2 and 300),
  oculto boolean not null default false,
  criado_em timestamptz not null default now()
);
create table if not exists public.denuncias (
  id uuid primary key default gen_random_uuid(),
  jogo_id uuid not null references public.jogos(id) on delete cascade,
  comentario_id uuid references public.comentarios(id) on delete cascade,
  motivo text not null check (char_length(motivo) <= 80),
  aparelho text not null,
  resolvida boolean not null default false,
  criado_em timestamptz not null default now()
);
create unique index if not exists denuncia_unica on public.denuncias (jogo_id, coalesce(comentario_id, '00000000-0000-0000-0000-000000000000'::uuid), aparelho);

-- redes liberadas (ex.: internet da escola, onde muitos alunos votam juntos)
create table if not exists public.redes_liberadas (ip text primary key, descricao text);
-- palavras proibidas nos comentários (o professor pode acrescentar)
create table if not exists public.palavras_bloqueadas (palavra text primary key);
insert into public.palavras_bloqueadas (palavra) values
  ('porra'),('caralho'),('merda'),('puta'),('fdp'),('arrombado'),('buceta'),('viado'),('otario'),('idiota'),('imbecil'),('lixo')
on conflict do nothing;

create or replace function public.filtrar_comentario() returns trigger
language plpgsql security definer set search_path = public as $$
declare t text := lower(translate(new.texto, 'áàâãéêíóôõúüç', 'aaaaeeiooouuc'));
begin
  if coalesce(auth.role(), '') <> 'service_role' and coalesce(current_setting('sg.sistema', true), '') <> 'on' and not public.eh_professor() then
    if tg_op = 'UPDATE' then raise exception 'Só o professor pode alterar comentários.'; end if;
    if new.autor <> auth.uid() then raise exception 'Comentário inválido.'; end if;
    if exists (select 1 from perfis where id = new.autor and (bloqueado or nome_criador is null)) then
      raise exception 'Complete seu perfil para comentar.';
    end if;
    if exists (select 1 from palavras_bloqueadas p where t ~ ('\m' || p.palavra || '\M')) then
      raise exception 'O comentário tem palavra não permitida. Reescreva com respeito.';
    end if;
    new.oculto := false;
  end if;
  return new;
end $$;
drop trigger if exists filtrar_comentario on public.comentarios;
create trigger filtrar_comentario before insert or update on public.comentarios
  for each row execute function public.filtrar_comentario();

-- rede de quem chama (para limitar votos repetidos da mesma internet)
create or replace function public.rede_atual() returns text
language sql stable as $$
  select nullif(trim(split_part(coalesce(current_setting('request.headers', true)::json ->> 'x-forwarded-for', ''), ',', 1)), '');
$$;

-- votar: 1 voto por aparelho; no máximo 3 aparelhos novos por rede, por jogo, por dia
create or replace function public.votar(p_jogo uuid, p_aparelho text, p_estrelas int) returns void
language plpgsql security definer set search_path = public as $$
declare v_dono uuid; v_ip text := public.rede_atual(); v_rede text;
begin
  select dono into v_dono from jogos where id = p_jogo and situacao = 'publicado';
  if v_dono is null then raise exception 'Jogo não encontrado.'; end if;
  if v_dono = auth.uid() then raise exception 'Você não pode avaliar o próprio jogo.'; end if;
  if p_estrelas not between 1 and 5 then raise exception 'Nota inválida.'; end if;
  v_rede := md5(coalesce(v_ip, 'sem-rede') || p_jogo::text);
  if not exists (select 1 from votos where jogo_id = p_jogo and aparelho = p_aparelho)
     and not exists (select 1 from redes_liberadas where ip = v_ip)
     and (select count(*) from votos where jogo_id = p_jogo and rede = v_rede and atualizado_em > now() - interval '1 day') >= 3 then
    raise exception 'Muitos votos desta internet hoje para este jogo. Tente amanhã.';
  end if;
  insert into votos (jogo_id, aparelho, estrelas, rede, atualizado_em) values (p_jogo, p_aparelho, p_estrelas, v_rede, now())
  on conflict (jogo_id, aparelho) do update set estrelas = excluded.estrelas, atualizado_em = now();
end $$;

create or replace function public.reagir(p_jogo uuid, p_aparelho text, p_frase text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from jogos where id = p_jogo and situacao = 'publicado') then raise exception 'Jogo não encontrado.'; end if;
  if exists (select 1 from reacoes where jogo_id = p_jogo and aparelho = p_aparelho and frase = p_frase) then
    delete from reacoes where jogo_id = p_jogo and aparelho = p_aparelho;
  else
    insert into reacoes (jogo_id, aparelho, frase) values (p_jogo, p_aparelho, p_frase)
    on conflict (jogo_id, aparelho) do update set frase = excluded.frase;
  end if;
end $$;

-- denunciar: com 3 denúncias diferentes, o item sai do ar até o professor olhar
create or replace function public.denunciar(p_jogo uuid, p_comentario uuid, p_motivo text, p_aparelho text) returns void
language plpgsql security definer set search_path = public as $$
begin
  begin
    insert into denuncias (jogo_id, comentario_id, motivo, aparelho) values (p_jogo, p_comentario, left(p_motivo, 80), p_aparelho);
  exception when unique_violation then
    raise exception 'Você já denunciou isso. O professor vai olhar.';
  end;
  perform set_config('sg.sistema', 'on', true);
  if (select count(*) from denuncias where jogo_id = p_jogo and comentario_id is not distinct from p_comentario and not resolvida) >= 3 then
    if p_comentario is null then
      update jogos set situacao = 'oculto', motivo = '3 denúncias: aguardando o professor' where id = p_jogo and situacao = 'publicado';
    else
      update comentarios set oculto = true where id = p_comentario;
    end if;
  end if;
  perform set_config('sg.sistema', 'off', true);
end $$;

-- ---------- VISÕES PÚBLICAS (só o que pode aparecer) ----------
create or replace view public.estatisticas_jogos as
select j.id as jogo_id,
  coalesce(v.votos, 0) as votos, coalesce(v.media, 0) as media,
  coalesce(v.votos_semana, 0) as votos_semana, coalesce(v.media_semana, 0) as media_semana,
  coalesce(r.reacoes, '{}'::jsonb) as reacoes
from public.jogos j
left join (
  select jogo_id, count(*)::int as votos, round(avg(estrelas), 2) as media,
    (count(*) filter (where atualizado_em > now() - interval '7 days'))::int as votos_semana,
    round(avg(estrelas) filter (where atualizado_em > now() - interval '7 days'), 2) as media_semana
  from public.votos group by jogo_id) v on v.jogo_id = j.id
left join (
  select jogo_id, jsonb_object_agg(frase, n) as reacoes
  from (select jogo_id, frase, count(*)::int as n from public.reacoes group by 1, 2) x group by 1) r on r.jogo_id = j.id;

create or replace view public.jogos_publicos as
select j.id, j.dono, j.nome, j.genero, j.tela, j.como_jogar, j.equipe, j.tipo, j.url, j.arquivo_path, j.capa_url,
  j.autoria_ok, j.publicado_em, j.criado_em, 'publicado'::text as situacao, p.nome_criador as autor,
  e.votos, e.media, e.votos_semana, e.media_semana, e.reacoes
from public.jogos j
join public.perfis p on p.id = j.dono
join public.estatisticas_jogos e on e.jogo_id = j.id
where j.situacao = 'publicado' and not p.bloqueado;

create or replace view public.comentarios_publicos as
select c.id, c.jogo_id, c.texto, c.criado_em, c.oculto, p.nome_criador as autor_nome
from public.comentarios c join public.perfis p on p.id = c.autor
where not c.oculto;

grant select on public.estatisticas_jogos, public.jogos_publicos, public.comentarios_publicos to anon, authenticated;

-- ---------- REGRAS DE ACESSO (RLS) ----------
alter table public.perfis enable row level security;
alter table public.jogos enable row level security;
alter table public.votos enable row level security;
alter table public.reacoes enable row level security;
alter table public.comentarios enable row level security;
alter table public.denuncias enable row level security;
alter table public.redes_liberadas enable row level security;
alter table public.palavras_bloqueadas enable row level security;

drop policy if exists perfis_ler on public.perfis;
create policy perfis_ler on public.perfis for select using (id = auth.uid() or public.eh_professor());
drop policy if exists perfis_editar on public.perfis;
create policy perfis_editar on public.perfis for update using (id = auth.uid() or public.eh_professor());

drop policy if exists jogos_ler on public.jogos;
create policy jogos_ler on public.jogos for select using (situacao = 'publicado' or dono = auth.uid() or public.eh_professor());
drop policy if exists jogos_criar on public.jogos;
create policy jogos_criar on public.jogos for insert with check (dono = auth.uid());
drop policy if exists jogos_editar on public.jogos;
create policy jogos_editar on public.jogos for update using (dono = auth.uid() or public.eh_professor());
drop policy if exists jogos_apagar on public.jogos;
create policy jogos_apagar on public.jogos for delete using (dono = auth.uid() or public.eh_professor());

drop policy if exists comentarios_ler on public.comentarios;
create policy comentarios_ler on public.comentarios for select using (not oculto or public.eh_professor());
drop policy if exists comentarios_criar on public.comentarios;
create policy comentarios_criar on public.comentarios for insert with check (autor = auth.uid());
drop policy if exists comentarios_editar on public.comentarios;
create policy comentarios_editar on public.comentarios for update using (public.eh_professor());
drop policy if exists comentarios_apagar on public.comentarios;
create policy comentarios_apagar on public.comentarios for delete using (autor = auth.uid() or public.eh_professor());

drop policy if exists denuncias_prof on public.denuncias;
create policy denuncias_prof on public.denuncias for all using (public.eh_professor());
-- votos, reações, redes e palavras: só pelas funções acima (sem acesso direto)

grant execute on function public.votar(uuid, text, int), public.reagir(uuid, text, text),
  public.denunciar(uuid, uuid, text, text), public.email_cadastrado(text), public.nomes_de_jogos() to anon, authenticated;

-- ---------- ARQUIVOS (Storage) ----------
insert into storage.buckets (id, name, public, file_size_limit)
values ('senat', 'senat', true, 5242880)
on conflict (id) do update set public = true, file_size_limit = 5242880;

drop policy if exists senat_ler on storage.objects;
create policy senat_ler on storage.objects for select using (bucket_id = 'senat');
drop policy if exists senat_enviar on storage.objects;
create policy senat_enviar on storage.objects for insert to authenticated
  with check (bucket_id = 'senat' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists senat_trocar on storage.objects;
create policy senat_trocar on storage.objects for update to authenticated
  using (bucket_id = 'senat' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists senat_apagar on storage.objects;
create policy senat_apagar on storage.objects for delete to authenticated
  using (bucket_id = 'senat' and ((storage.foldername(name))[1] = auth.uid()::text or public.eh_professor()));

-- ---------- AJUSTES DE SEGURANÇA ----------
revoke execute on function public.criar_perfil(), public.proteger_perfil(), public.regras_jogo(), public.filtrar_comentario() from public, anon, authenticated;
create or replace function public.rede_atual() returns text
language sql stable set search_path = '' as $$
  select nullif(trim(split_part(coalesce(current_setting('request.headers', true)::json ->> 'x-forwarded-for', ''), ',', 1)), '');
$$;

-- =====================================================================
-- DEPOIS DE ENTRAR PELA PRIMEIRA VEZ NO SITE, torne sua conta professor:
--   update public.perfis set papel = 'professor', nome_criador = 'Professor'
--   where email = 'SEU_EMAIL_AQUI';
-- Para liberar a internet da escola nos votos (troque pelo IP da escola):
--   insert into public.redes_liberadas (ip, descricao) values ('200.0.0.1', 'Escola');
-- =====================================================================

-- ============================================================
-- AJUSTES DEZ/2026
-- ============================================================
-- Turma é texto livre e fica sempre em MAIÚSCULAS
create or replace function public.turma_maiuscula()
returns trigger language plpgsql set search_path to 'public' as $$
begin
  if new.turma is not null then new.turma := upper(regexp_replace(trim(new.turma), '\s+', ' ', 'g')); end if;
  return new;
end $$;
drop trigger if exists turma_maiuscula on public.perfis;
create trigger turma_maiuscula before insert or update of turma on public.perfis
for each row execute function public.turma_maiuscula();

-- A conta oficial ssigepsestsenat@gmail.com já nasce como professor
create or replace function public.criar_perfil()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
begin
  if lower(new.email) = 'ssigepsestsenat@gmail.com' then
    insert into public.perfis (id, email, papel, nome_criador)
    values (new.id, lower(new.email), 'professor', 'Professor')
    on conflict (id) do update set papel = 'professor';
  else
    insert into public.perfis (id, email) values (new.id, lower(new.email)) on conflict (id) do nothing;
  end if;
  return new;
end $function$;

-- Capa obrigatória para o aluno (dentro de regras_jogo, antes do bloco de INSERT):
--   if new.capa_url is null or btrim(new.capa_url) = '' then
--     raise exception 'Envie a imagem da capa do jogo (um print da tela de início).';
--   end if;

-- ============================================================
-- BATIMENTO (manter o projeto grátis acordado)
-- O Supabase pausa projetos grátis após 7 dias sem uso do banco.
-- /api/acordar (Vercel, 1x por dia) e .github/workflows/acordar-supabase.yml (a cada 3 dias) chamam acordar().
-- ============================================================
create table if not exists public.batimento (
  id int primary key default 1 check (id = 1),
  ultimo timestamptz not null default now(),
  origem text,
  total bigint not null default 0
);
alter table public.batimento enable row level security;
create or replace function public.acordar(p_origem text default 'desconhecida')
returns timestamptz language plpgsql security definer set search_path to 'public' as $$
declare agora timestamptz := now();
begin
  insert into public.batimento (id, ultimo, origem, total) values (1, agora, left(p_origem, 40), 1)
  on conflict (id) do update set ultimo = agora, origem = left(p_origem, 40), total = public.batimento.total + 1;
  perform count(*) from public.jogos;
  return agora;
end $$;
revoke all on function public.acordar(text) from public;
grant execute on function public.acordar(text) to anon, authenticated;

-- ============================================================
-- ESTRELAS SÓ COM CONTA (dez/2026)
-- 1 voto por conta, por jogo. Os votos feitos antes disso (sem conta) continuam valendo.
-- ============================================================
alter table public.votos add column if not exists usuario uuid references auth.users(id) on delete cascade;
create unique index if not exists votos_um_por_conta on public.votos (jogo_id, usuario) where usuario is not null;
drop function if exists public.votar(uuid, text, int);
create or replace function public.votar(p_jogo uuid, p_estrelas int) returns void
language plpgsql security definer set search_path = public as $$
declare v_dono uuid; v_eu uuid := auth.uid();
begin
  if v_eu is null then raise exception 'Entre na sua conta para dar estrelas.'; end if;
  if exists (select 1 from perfis where id = v_eu and bloqueado) then raise exception 'Sua conta está bloqueada. Fale com o professor.'; end if;
  select dono into v_dono from jogos where id = p_jogo and situacao = 'publicado';
  if v_dono is null then raise exception 'Jogo não encontrado.'; end if;
  if v_dono = v_eu then raise exception 'Você não pode avaliar o próprio jogo.'; end if;
  if p_estrelas not between 1 and 5 then raise exception 'Nota inválida.'; end if;
  insert into votos (jogo_id, aparelho, usuario, estrelas, atualizado_em)
  values (p_jogo, 'conta:' || v_eu::text, v_eu, p_estrelas, now())
  on conflict (jogo_id, aparelho) do update set estrelas = excluded.estrelas, atualizado_em = now();
end $$;
revoke all on function public.votar(uuid, int) from public, anon;
grant execute on function public.votar(uuid, int) to authenticated;
create or replace function public.minha_nota(p_jogo uuid) returns int
language sql stable security definer set search_path = public as $$
  select estrelas::int from votos where jogo_id = p_jogo and usuario = auth.uid();
$$;
revoke all on function public.minha_nota(uuid) from public, anon;
grant execute on function public.minha_nota(uuid) to authenticated;
-- estatisticas_jogos continua contando todos os votos (antigos sem conta + novos com conta)

-- ============================================================
-- CLASSIFICAÇÃO INDICATIVA (dez/2026) — padrão ClassInd: L, 10, 12, 14, 16, 18
-- Aluno marca os conteúdos ao enviar; professor confere (aba Classificação / ao publicar).
-- Livre, 10 e 12: todos jogam. 14+: só contas com a idade (data de nascimento no perfil).
-- O link/arquivo do jogo some da vitrine (jogos_publicos) para quem não pode jogar.
-- Veja a migração "classificacao_indicativa": colunas jogos.classificacao/descritores/classificacao_ok,
-- perfis.nascimento, funções idade_minima/minha_idade/pode_jogar, proteger_perfil, regras_jogo,
-- view jogos_publicos (url/arquivo_path condicionais + pode_jogar) e votar (checa a idade).
-- ============================================================

-- ============================================================
-- CONTADOR DE JOGADAS (dez/2026)
-- jogos.jogadas + tabela acessos (1 por aparelho a cada 30 min; o criador não conta).
-- Função registrar_jogada(p_jogo, p_aparelho); trigger proteger_jogadas (aluno não altera o número);
-- view jogos_publicos ganhou a coluna jogadas. Veja a migração "contador_de_jogadas".
-- ============================================================

-- ============================================================
-- AVALIAÇÃO SÓ DEPOIS DE 1 MINUTO JOGANDO (dez/2026) — migração "voto_exige_1_minuto_jogado"
-- tabela tempo_jogado (jogo_id, usuario, segundos, inicio, ultimo), só acessada pelas funções.
-- pulso_jogada(p_jogo): o site chama a cada 15 s com o jogo aberto e visível; o servidor soma
--   só o tempo real desde o último pulso (até 20 s). Pausas longas e abas escondidas não contam.
-- meu_tempo(p_jogo): segundos jogados pela conta.
-- votar(): agora recusa com "Jogue pelo menos 1 minuto antes de avaliar." se segundos < 60.
-- Votos antigos continuam valendo; mudar a nota também exige o minuto jogado.
-- ============================================================

-- ============================================================
-- LOCAL DO ALUNO E RELATÓRIO (dez/2026) — migrações "perfil_local_e_relatorio" e "relatorio_minutos_inteiros"
-- perfis: estado (UF), cidade, instituicao. Gatilho perfil_maiusculas (substitui turma_maiuscula):
--   turma, cidade e instituição em CAIXA ALTA; estado conferido contra as 27 UFs.
-- acessos_dia (usuario, dia): 1 linha por conta por dia em que entrou. registrar_acesso() é chamado ao entrar.
-- relatorio_regioes(p_dias): só professor. Totais e listas por estado, cidade e instituição
--   (contas, ativas no período, acessos, minutos jogados, jogos publicados). Professor não entra na conta.
-- O site busca a lista de cidades no IBGE (servicodados.ibge.gov.br) e guarda no aparelho.
-- ============================================================

-- NOME DO JOGO EM CAIXA ALTA (dez/2026) — migração "nome_do_jogo_maiusculo"
-- gatilho nome_jogo_maiusculo: nome sempre em maiúsculas, sem espaços duplicados. Jogos antigos convertidos.

-- CLASSIFICAÇÃO SÓ COMO AVISO (dez/2026) — migração "classificacao_so_aviso"
-- pode_jogar() agora devolve sempre true: ninguém é bloqueado por idade. O selo e a lista de conteúdos
-- continuam aparecendo. Para voltar ao bloqueio, restaurar a versão de "pode_jogar_sem_nulo".

-- ============================================================
-- PAÍS E VOTO DEFINITIVO (dez/2026) — migração "pais_e_voto_definitivo"
-- perfis.pais (ISO 3166-1, 2 letras) e perfis.regiao (fora do Brasil). Contas antigas com estado ficaram 'BR'.
--   No Brasil: estado (UF) + cidade do IBGE. Fora: regiao (lista ISO 3166-2 em regioes.json) + cidade digitada.
-- votar(): cada conta vota uma vez por jogo; a nota não pode ser mudada.
-- relatorio_regioes(): ganhou total.paises e a lista "paises".
-- O minuto para votar só começa depois do primeiro toque dentro do jogo (controle no site).
-- ============================================================

-- ============================================================
-- VÍNCULO DO USUÁRIO (dez/2026) — migração "vinculo_do_usuario"
-- perfis.vinculo: 'jovem_aprendiz' | 'outra_escola' | 'colaborador' | 'outro'. Turma só é obrigatória
-- para Jovem Aprendiz (controle no site). relatorio_regioes() ganhou a lista "vinculos".
-- O site pede num pop-up obrigatório o que faltar: nascimento, vínculo/turma e local.
-- ============================================================

-- ============================================================
-- TURMAS, ESCOLAS E COLABORADORES (dez/2026) — migrações "turmas_escolas_colaboradores" e "turmas_permissoes_minimas"
-- turmas (id, nome, ativa): o professor cadastra na aba Turmas; o jovem escolhe na lista (perfis.turma_id).
-- perfis: escola, escola_inep (para a lista do INEP no futuro), nivel (fundamental|medio|tecnico|superior),
--   ano (1–9; médio 1–3), nome_completo e funcao (colaborador). A instituição sai do vínculo:
--   Jovem Aprendiz e colaborador → SEST SENAT; outra escola → nome da escola.
-- escolas_da_cidade(): sugere escolas já digitadas por outros alunos da mesma cidade.
-- relatorio_regioes(): ganhou a lista "turmas".
-- ============================================================

-- COLABORADOR CONFIRMADO PELO PROFESSOR (dez/2026) — migração "colaborador_confirmado_pelo_professor"
-- perfis.vinculo_ok: a função do colaborador só vale com true. proteger_perfil(): quem não é professor não se
-- confirma, e se mudar vínculo ou função volta para false. No relatório aparece "colaborador_pendente".

-- ===== 02/12/2026: escolas_inep_vira_arquivo =====
-- A lista oficial de escolas (INEP, Catálogo de Escolas) fica no arquivo estático escolas/<UF>.json,
-- não no banco. perfis.escola_inep guarda o código INEP quando o aluno escolhe uma escola da lista.

-- ===== 02/12/2026: generos_e_jogo_atualizado =====
-- generos(nome pk, situacao aprovado|pendente|recusado, sugerido_por, criado_em) com RLS; 22 gêneros aprovados.
-- sugerir_genero(p_nome): aluno sugere (máx. 3 pendentes); decidir_genero(p_nome, p_aprovar, p_trocar_por): só professor.
-- jogos.atualizado_em e jogos.novidades (até 200 letras). regras_jogo marca atualizado_em quando um jogo publicado
-- muda detalhes ou é republicado pelo professor; mudar arquivo/link/nome volta para revisão.
-- jogos_publicos passa a mostrar atualizado_em e novidades.

-- ===== 02/12/2026: turmas_turno_e_dias =====
-- perfis.turno (MATUTINO|VESPERTINO) e perfis.dias (QS|SEG-SEX|ST) para o Jovem Aprendiz.
-- Turmas cadastradas: ADM AUDIT, ADM CRJ, LOG AUDIT, MECÂNICA DIESEL, MECÂNICA DIESEL CRJ,
-- MECÂNICA DIESEL SALA 03, PCP SALA 04.

-- ===== 02/12/2026: turmas_viram_cursos =====
-- A tabela turmas agora guarda os CURSOS do Jovem Aprendiz (7 cursos técnicos e de assistente); sem sala.
-- perfis.turno aceita também NOTURNO. Quem tinha escolhido turma antiga volta a escolher o curso no pop-up.

-- ===== 03/12/2026: joinhas_nos_comentarios + comentarios_publicos_flag_meu =====
-- comentario_joinhas(comentario_id, usuario, nivel 1..3): cada pessoa dá 1, 2 ou 3 joinhas (troca ou tira) via reagir_comentario().
-- Não pode reagir ao próprio comentário. comentarios_publicos ganha joinhas (soma), reacoes (pessoas) e meu;
-- a coluna autor fica sem permissão para anon/authenticated (só colunas públicas são liberadas).

-- ===== 03/12/2026: curso_sugerido_pelo_aluno =====
-- turmas.pendente e turmas.sugerido_por. sugerir_curso(p_nome) cria o curso pendente e devolve o id (o aluno já fica ligado).
-- decidir_curso(p_id, p_aprovar, p_trocar_por): professor aprova (entra na lista) ou recusa e troca os alunos de curso.

-- ===== 03/12/2026: comentarios_publicos_autor_vazio =====
-- autor agora vem sempre vazio (null) na view; select liberado de novo para anon/authenticated
-- (versões antigas do site que pedem "*" voltam a funcionar).

-- ===== 03/12/2026: dias_de_aula_por_dia =====
-- perfis.dias agora guarda os dias separados por vírgula (SEG,TER,QUA,QUI,SEX,SAB). Convertidos:
-- ST → SEG,TER · QS → QUI,SEX · SEG-SEX → SEG,TER,QUA,QUI,SEX ("Todos os dias").

-- ===== 03/12/2026: instituicao_obrigatoria_valida =====
-- nome_instituicao_valido(t): só letras, números e . , - / & ( ) º ª; 4+ letras, uma vogal, nada repetido 4x seguidas.
-- Gatilho validar_instituicao: vínculo "outro" exige instituição válida ao criar ou mudar vínculo/instituição.

-- ===== 03/12/2026: avatar_personagem_dos_jogos =====
-- jogos.personagem_url (imagem enviada pelo criador) e perfis.avatar_jogo (protegido: só muda por usar_avatar()).
-- avatar_de(perfil) alimenta autor_avatar em jogos_publicos e comentarios_publicos.

-- ===== 03/12/2026: avatar_livre_genero_pele =====
-- perfis.avatar_base (estoquista|motorista|mecanica|gamer = 4 livres), avatar_genero (f|m|n), avatar_pele (0-5), avatar_cabelo (0-3).
-- avatar_desbloqueado(jogo, usuario): criador do jogo, ou jogou 60 s E avaliou. avatares_dos_jogos(): todos os jogos publicados.
-- usar_avatar() usa a mesma regra; avatar_de() devolve o link da imagem do criador ou o código do desenho
-- ("estoquista|f|2|0" ou "g:Gênero:id8:Letra|f|2|0"). Avatar é obrigatório no cadastro (pop-up).

-- ===== 03/12/2026: avatares_gamer_novos =====
-- avatar_base agora: astronauta|ninja|moletom|oculos (os antigos foram convertidos); avatar_cabelo 0-5 (6 cores).
-- Só jogos com personagem ENVIADO pelo criador (personagem_url) aparecem como avatar (trancado até jogar 1 min e avaliar).
