# Senat Games — como testar e como colocar no ar

Vitrine dos jogos criados pelos alunos do Programa Jovem Aprendiz do SEST SENAT.

## O que vem neste pacote

| Arquivo | Para que serve |
| --- | --- |
| `index.html` | O site inteiro (vitrine, página do jogo, cadastro, painel do aluno, envio, painel do professor) |
| `favicon.svg`, `favicon-32.png`, `apple-touch-icon.png`, `icon-192.png`, `icon-512.png` | Ícone da aba e do celular (logo SS Controle) |
| `supabase/schema.sql` | Banco de dados: tabelas, regras de acesso, limite de 10 jogos, votos, ranking, denúncias |
| `supabase/functions/verificar-jogo/index.ts` | Função que abre o link do Vercel e confere o código de autoria e os sinais de cópia |

## 1. Testar agora (modo teste)

Abra o `index.html` no navegador (ou a página publicada). Sem configurar nada, ele abre em **modo teste**:

- os dados ficam só no navegador de quem está usando (faixa laranja no topo);
- o código de 6 dígitos aparece na própria tela, em vez de ir para o e-mail;
- "Continuar com Google" é simulado;
- na tela de entrar existe o botão **Entrar como professor** para testar a fila de revisão;
- o código de autoria dos links **não** é conferido (o navegador não consegue abrir outro site); a checagem de marcas e de nomes parecidos funciona.

Use **Zerar dados de teste** (faixa do topo) para começar de novo.

## 2. Colocar no ar de verdade (modo real)

Tempo estimado: 40 minutos. Os nomes dos menus podem mudar um pouco no Supabase.

### 2.1 Criar o banco (Supabase, plano gratuito)

1. Crie uma conta em supabase.com e clique em **New project** (nome: `senat-games`, região: São Paulo).
2. Abra **SQL Editor → New query**, cole todo o `supabase/schema.sql` e clique em **Run**.

### 2.2 Código de 6 dígitos no e-mail

1. **Authentication → Sign In / Providers → Email**: deixe ligado. Em *Email OTP Expiration*, coloque `600` (10 minutos).
2. **Authentication → Email Templates → Magic Link**: troque o texto por:

   ```html
   <h2>Seu código Senat Games</h2>
   <p>Digite este código no site: <b>{{ .Token }}</b></p>
   <p>Ele vale por 10 minutos.</p>
   ```

3. O e-mail embutido do Supabase serve só para teste e manda poucos e-mails por hora. Para a turma inteira, configure um SMTP próprio em **Project Settings → Authentication → SMTP Settings** (o Brevo tem plano gratuito, ou use o e-mail institucional).

### 2.3 Entrar com Google

1. No Google Cloud Console, crie uma credencial **OAuth client ID** do tipo *Web application*.
   Em *Authorized redirect URIs*, coloque `https://SEU-PROJETO.supabase.co/auth/v1/callback`.
2. No Supabase, **Authentication → Sign In / Providers → Google**: ligue e cole o *Client ID* e o *Client Secret*.
3. **Authentication → URL Configuration**: em *Site URL* e em *Redirect URLs*, coloque o endereço do site no Vercel (ex.: `https://senat-games.vercel.app`).

4. **Logo do Google no botão:** baixe o ícone "G" oficial nos *pre-approved brand icons* das [regras de marca do Google](https://developers.google.com/identity/branding-guidelines) e salve na raiz do repositório como `google-g.svg`. O botão já procura esse arquivo; sem ele, aparece só o texto.

### 2.4 Função de verificação

**Edge Functions → Deploy a new function → Via Editor**, nome `verificar-jogo`, cole o arquivo `supabase/functions/verificar-jogo/index.ts` e clique em **Deploy**.

### 2.5 Ligar o site ao banco

1. Em **Project Settings → API**, copie a *Project URL* e a chave **anon public**.
2. No `index.html`, procure `SENAT_CONFIG` e cole:

   ```js
   window.SENAT_CONFIG = {
     SUPABASE_URL: 'https://SEU-PROJETO.supabase.co',
     SUPABASE_ANON_KEY: 'cole-a-chave-anon-public-aqui'
   };
   ```

   A chave *anon public* pode ficar no site. **Nunca** cole a chave *service_role*.

### 2.6 Publicar no Vercel

Suba a pasta para um repositório no GitHub e importe no Vercel (igual aos jogos da turma). Sem build: é um site estático.

### 2.7 Virar professor

Entre no site uma vez com o seu e-mail e depois rode no **SQL Editor**:

```sql
update public.perfis set papel = 'professor', nome_criador = 'Professor'
where email = 'seu-email@exemplo.com';
```

Para não travar os votos quando a turma toda vota da mesma internet da escola, libere o IP da escola:

```sql
insert into public.redes_liberadas (ip, descricao) values ('IP-DA-ESCOLA', 'Escola');
```

## 3. Rotina do professor

- **Fila de revisão**: teste o jogo, veja os alertas, clique em **Publicar** ou escreva o motivo e clique em **Devolver**.
- **Uma vez por semana**: clique em **Verificar de novo todos os links**. Jogo publicado que perdeu o código de autoria sai da vitrine sozinho.
- **Denúncias**: com 3 denúncias, o jogo ou o comentário sai do ar até você decidir.
- **Contas**: bloquear uma conta tira os jogos dela da vitrine.
- **Palavras proibidas** nos comentários: acrescente na tabela `palavras_bloqueadas`.

## 4. Como o aluno prova que o jogo é dele (envio por link)

1. No painel, o aluno copia a linha `<meta name="senat-games" content="SG-XXXXXX">` (o código é só dele).
2. Cola dentro do `<head>` do `index.html` do jogo e publica de novo no Vercel.
3. Envia o link (`https://nome-do-jogo.vercel.app`). O servidor abre o link e procura o código.

O link precisa ser o endereço principal do projeto (produção). Links de prévia do Vercel pedem login e não abrem dentro da Senat Games.

## 5. Regras já programadas

- Até 10 jogos por conta (envios em revisão contam). No limite: substituir ou excluir.
- Todo jogo novo, todo link novo e todo arquivo trocado voltam para revisão do professor.
- Nome de jogo, link e arquivo não se repetem entre contas.
- Estrelas sem cadastro, liberadas depois de 30 segundos jogando, 1 voto por aparelho (pode mudar), no máximo 3 aparelhos novos por internet, por jogo, por dia.
- O criador não avalia o próprio jogo.
- Ranking pela média bayesiana: (votos × média + 5 × média geral) ÷ (votos + 5). Jogo sem voto fica no fim.
- Jogo enviado como arquivo roda isolado (sem acesso ao login de quem joga). O recorde salvo pelo jogo dura só enquanto a página está aberta.
- Envio por arquivo aceita um único `index.html` de até 5 MB (o `.zip` fica para uma próxima versão).

## 6. Ajustes fáceis no `index.html`

- Lista de turmas: `TURMAS`.
- Marcas bloqueadas: `MARCAS` (e a mesma lista na função `verificar-jogo`).
- Gêneros: `GENEROS` (se mudar, mude também a regra `genero in (...)` no `schema.sql`).
