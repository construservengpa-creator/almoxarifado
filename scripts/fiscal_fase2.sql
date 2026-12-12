-- Módulo Fiscal — Fase 2: créditos de CBS pela API da Receita Federal e IBS calculado pelas notas recebidas.
-- Rodar UMA vez no SQL Editor do projeto do Estoque, depois do fiscal_fase1.sql (pode rodar de novo).
--
-- API de Apuração Assistida da CBS (Receita Federal, v2 — docs.receitafederal.gov.br/apuracao-cbs):
--   * credencial (client_id + client_secret) gerada pelo contribuinte no serviço "Gerar Credencial de Acesso"
--     (portal de Serviços da Receita ou portal da Tributação sobre o Consumo), para o CNPJ da matriz;
--   * token OAuth2 (client credentials) em https://api.receitafederal.gov.br/token, válido por 1 hora;
--   * consulta assíncrona: POST /apuracao-cbs/v2/creditos/{cnpj base} (ou /debitos) devolve o tíquete;
--     GET /situacao/{tíquete}; quando CONCLUIDA, GET /download/{tíquete} dá a urlAssinada do arquivo JSON;
--   * retorno incremental: só o que foi incluído/alterado desde a última consulta concluída (até 8 dias);
--   * no máximo 4 solicitações por dia, por credencial e por API.
-- Quem chama a API é a Edge Function fiscal-dfe (ações cbs_*). A credencial fica no Vault.
--
-- IBS: o Comitê Gestor ainda não publicou a API de apuração do IBS. Enquanto isso, o IBS destacado nas notas
-- recebidas (NF-e, CT-e e NFS-e) é somado por mês e empresa como estimativa do crédito — mesma tela, pronta para
-- trocar pela apuração oficial quando a API existir.

-- ---------------------------------------------------------------------------------------------
-- Credencial da API da CBS (uma por CNPJ base — a credencial é da matriz)
create table if not exists public.fiscal_cbs_credenciais (
  cnpj_base text primary key check (cnpj_base ~ '^\d{8}$'),
  ambiente text not null default 'producao' check (ambiente in ('producao', 'restrita')),
  client_id text not null,                                -- identificador da credencial (não é segredo)
  vault_secret_id uuid,                                   -- client_secret no Vault
  ativo boolean not null default true,
  testado_em timestamptz,
  teste_msg text,
  atualizado_por text,
  atualizado_em timestamptz not null default now()
);

-- Cada solicitação feita à API (para acompanhar o processamento e contar a cota diária)
create table if not exists public.fiscal_cbs_solicitacoes (
  id bigint generated always as identity primary key,
  cnpj_base text not null,
  api text not null check (api in ('creditos', 'debitos')),
  tiquete text,
  situacao text not null default 'PENDENTE',              -- PENDENTE, EM_PROCESSAMENTO, CONCLUIDA, ERRO, EXPIRADA, IMPORTADA
  tea_segundos int,
  codigo_erro text,
  mensagem_erro text,
  registros int,                                          -- documentos importados do arquivo de retorno
  gerado_em timestamptz,                                  -- geradoEm do arquivo
  solicitado_por text,
  solicitado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists fiscal_cbs_solicitacoes_dia_idx on public.fiscal_cbs_solicitacoes (cnpj_base, api, solicitado_em desc);

-- Créditos de CBS por documento e período de apuração (situação mais recente informada pela Receita)
create table if not exists public.fiscal_cbs_creditos (
  cnpj_base text not null,
  pa text not null,                                       -- período de apuração mm/aaaa
  competencia date not null,                              -- 1º dia do PA (para ordenar/filtrar)
  chave text not null,
  origem int not null default 0,
  documento int,                                          -- 55 NF-e, 57 CT-e, 91 NFS-e...
  emissao timestamptz,
  registro timestamptz,
  atualizacao timestamptz,
  apurado numeric(18,2) not null default 0,
  excedente numeric(18,2) not null default 0,
  inapropriavel numeric(18,2) not null default 0,
  suspenso numeric(18,2) not null default 0,
  prescrito numeric(18,2) not null default 0,
  a_apropriar numeric(18,2) not null default 0,
  apropriado numeric(18,2) not null default 0,
  inutilizavel numeric(18,2) not null default 0,
  utilizado numeric(18,2) not null default 0,
  restabelecido numeric(18,2) not null default 0,
  saldo_credor numeric(18,2) not null default 0,
  pedido_ressarcimento numeric(18,2) not null default 0,
  solicitacao_id bigint,
  importado_em timestamptz not null default now(),
  primary key (cnpj_base, pa, chave, origem)
);
create index if not exists fiscal_cbs_creditos_chave_idx on public.fiscal_cbs_creditos (chave);

-- Débitos de CBS por documento e período de apuração
create table if not exists public.fiscal_cbs_debitos (
  cnpj_base text not null,
  pa text not null,
  competencia date not null,
  chave text not null,
  origem int not null default 0,
  documento int,
  emissao timestamptz,
  registro timestamptz,
  atualizacao timestamptz,
  apurado numeric(18,2) not null default 0,
  excedente numeric(18,2) not null default 0,
  inexigivel numeric(18,2) not null default 0,
  suspenso numeric(18,2) not null default 0,
  extinto numeric(18,2) not null default 0,
  saldo_devedor numeric(18,2) not null default 0,
  solicitacao_id bigint,
  importado_em timestamptz not null default now(),
  primary key (cnpj_base, pa, chave, origem)
);

alter table public.fiscal_cbs_credenciais enable row level security;
alter table public.fiscal_cbs_solicitacoes enable row level security;
alter table public.fiscal_cbs_creditos enable row level security;
alter table public.fiscal_cbs_debitos enable row level security;
revoke all on public.fiscal_cbs_credenciais, public.fiscal_cbs_solicitacoes, public.fiscal_cbs_creditos, public.fiscal_cbs_debitos from anon, authenticated;
grant select on public.fiscal_cbs_solicitacoes, public.fiscal_cbs_creditos, public.fiscal_cbs_debitos to authenticated;
drop policy if exists fiscal_cbs_solicitacoes_ler on public.fiscal_cbs_solicitacoes;
create policy fiscal_cbs_solicitacoes_ler on public.fiscal_cbs_solicitacoes for select to authenticated using (public.fiscal_gestor() is not null);
drop policy if exists fiscal_cbs_creditos_ler on public.fiscal_cbs_creditos;
create policy fiscal_cbs_creditos_ler on public.fiscal_cbs_creditos for select to authenticated using (public.fiscal_gestor() is not null);
drop policy if exists fiscal_cbs_debitos_ler on public.fiscal_cbs_debitos;
create policy fiscal_cbs_debitos_ler on public.fiscal_cbs_debitos for select to authenticated using (public.fiscal_gestor() is not null);

-- ---------------------------------------------------------------------------------------------
-- Credencial no Vault (só service_role — a Edge Function)
create or replace function public.fiscal_cbs_salvar_credencial(p_cnpj_base text, p_ambiente text, p_client_id text, p_client_secret text,
                                                              p_teste text, p_usuario text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.fiscal_cbs_credenciais; v_sec uuid;
begin
  if p_cnpj_base !~ '^\d{8}$' then raise exception 'CNPJ base inválido.' using errcode = '22023'; end if;
  select * into v from public.fiscal_cbs_credenciais where cnpj_base = p_cnpj_base;
  if v.vault_secret_id is not null and exists (select 1 from vault.secrets where id = v.vault_secret_id) then
    perform vault.update_secret(v.vault_secret_id, p_client_secret);
    v_sec := v.vault_secret_id;
  else
    v_sec := vault.create_secret(p_client_secret, 'fiscal_cbs_' || p_cnpj_base || '_' || extract(epoch from clock_timestamp())::bigint,
                                 'Credencial da API de apuração da CBS — CNPJ base ' || p_cnpj_base);
  end if;
  insert into public.fiscal_cbs_credenciais as c (cnpj_base, ambiente, client_id, vault_secret_id, ativo, testado_em, teste_msg, atualizado_por, atualizado_em)
  values (p_cnpj_base, coalesce(p_ambiente, 'producao'), p_client_id, v_sec, true, now(), p_teste, p_usuario, now())
  on conflict (cnpj_base) do update set ambiente = excluded.ambiente, client_id = excluded.client_id, vault_secret_id = excluded.vault_secret_id,
    ativo = true, testado_em = now(), teste_msg = excluded.teste_msg, atualizado_por = excluded.atualizado_por, atualizado_em = now();
end;
$$;

create or replace function public.fiscal_cbs_ler_credencial(p_cnpj_base text)
returns table (cnpj_base text, ambiente text, client_id text, client_secret text)
language sql security definer set search_path = public as $$
  select c.cnpj_base, c.ambiente, c.client_id,
         (select decrypted_secret from vault.decrypted_secrets where id = c.vault_secret_id)
    from public.fiscal_cbs_credenciais c where c.cnpj_base = p_cnpj_base and c.ativo;
$$;

create or replace function public.fiscal_cbs_remover_credencial(p_cnpj_base text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.fiscal_cbs_credenciais;
begin
  select * into v from public.fiscal_cbs_credenciais where cnpj_base = p_cnpj_base;
  if not found then return; end if;
  delete from vault.secrets where id = v.vault_secret_id;
  delete from public.fiscal_cbs_credenciais where cnpj_base = p_cnpj_base;
end;
$$;

-- Importa o arquivo de retorno (JSON) de uma solicitação concluída. Idempotente: cada documento guarda a
-- situação mais recente informada pela Receita (pela data de atualização).
create or replace function public.fiscal_cbs_importar(p_solicitacao_id bigint, p_arquivo jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare
  s public.fiscal_cbs_solicitacoes;
  v_n int := 0;
  v_base text;
begin
  select * into s from public.fiscal_cbs_solicitacoes where id = p_solicitacao_id;
  if not found then raise exception 'Solicitação não encontrada.'; end if;
  v_base := coalesce(nullif(p_arquivo->>'ni', ''), s.cnpj_base);

  if s.api = 'creditos' then
    with itens as (
      select a->>'pa' as pa, c
        from jsonb_array_elements(coalesce(p_arquivo->'apuracao', '[]'::jsonb)) a,
             jsonb_array_elements(coalesce(a->'creditos', '[]'::jsonb)) c
    ), linhas as (
      select pa, to_date('01/' || pa, 'DD/MM/YYYY') as competencia, c->>'chave' as chave, coalesce((c->>'origem')::int, 0) as origem,
             (c->>'documento')::int as documento, (c->>'emissao')::timestamptz as emissao, (c->>'registro')::timestamptz as registro,
             (c->>'atualizacao')::timestamptz as atualizacao, c->'cbs' as cbs, c->'cbs'->'apropriacao' as ap,
             c->'cbs'->'apropriacao'->'utilizacao' as ut, c->'cbs'->'apropriacao'->'utilizacao'->'naoUtilizado' as nu
        from itens where coalesce(c->>'chave', '') <> ''
    ), unicas as (   -- o mesmo documento repetido no arquivo: fica a versão mais recente
      select distinct on (pa, chave, origem) * from linhas order by pa, chave, origem, atualizacao desc nulls last
    ), ins as (
      insert into public.fiscal_cbs_creditos as t (cnpj_base, pa, competencia, chave, origem, documento, emissao, registro, atualizacao,
        apurado, excedente, inapropriavel, suspenso, prescrito, a_apropriar, apropriado, inutilizavel, utilizado, restabelecido,
        saldo_credor, pedido_ressarcimento, solicitacao_id, importado_em)
      select v_base, pa, competencia, chave, origem, documento, emissao, registro, atualizacao,
             coalesce((cbs->>'apurado')::numeric, 0), coalesce((cbs->>'excedente')::numeric, 0),
             coalesce((ap->>'inapropriavel')::numeric, 0), coalesce((ap->>'suspenso')::numeric, 0), coalesce((ap->>'prescrito')::numeric, 0),
             coalesce((ap->>'aApropriar')::numeric, 0), coalesce((ap->>'apropriado')::numeric, 0),
             coalesce((ut->>'inutilizavel')::numeric, 0), coalesce((ut->>'utilizado')::numeric, 0), coalesce((ut->>'restabelecido')::numeric, 0),
             coalesce((nu->>'saldoCredor')::numeric, 0), coalesce((nu->>'pedidoRessarcimento')::numeric, 0),
             p_solicitacao_id, now()
        from unicas
      on conflict (cnpj_base, pa, chave, origem) do update set
        documento = excluded.documento, emissao = excluded.emissao, registro = excluded.registro, atualizacao = excluded.atualizacao,
        apurado = excluded.apurado, excedente = excluded.excedente, inapropriavel = excluded.inapropriavel, suspenso = excluded.suspenso,
        prescrito = excluded.prescrito, a_apropriar = excluded.a_apropriar, apropriado = excluded.apropriado,
        inutilizavel = excluded.inutilizavel, utilizado = excluded.utilizado, restabelecido = excluded.restabelecido,
        saldo_credor = excluded.saldo_credor, pedido_ressarcimento = excluded.pedido_ressarcimento,
        solicitacao_id = excluded.solicitacao_id, importado_em = now()
      where t.atualizacao is null or excluded.atualizacao is null or excluded.atualizacao >= t.atualizacao
      returning 1
    ) select count(*) into v_n from ins;
  else
    with itens0 as (
      select a->>'pa' as pa, d
        from jsonb_array_elements(coalesce(p_arquivo->'apuracao', '[]'::jsonb)) a,
             jsonb_array_elements(coalesce(a->'debitos', '[]'::jsonb)) d
       where coalesce(d->>'chave', '') <> ''
    ), itens as (
      select distinct on (pa, d->>'chave', coalesce((d->>'origem')::int, 0)) pa, d from itens0
       order by pa, d->>'chave', coalesce((d->>'origem')::int, 0), (d->>'atualizacao')::timestamptz desc nulls last
    ), ins as (
      insert into public.fiscal_cbs_debitos as t (cnpj_base, pa, competencia, chave, origem, documento, emissao, registro, atualizacao,
        apurado, excedente, inexigivel, suspenso, extinto, saldo_devedor, solicitacao_id, importado_em)
      select v_base, pa, to_date('01/' || pa, 'DD/MM/YYYY'), d->>'chave', coalesce((d->>'origem')::int, 0), (d->>'documento')::int,
             (d->>'emissao')::timestamptz, (d->>'registro')::timestamptz, (d->>'atualizacao')::timestamptz,
             coalesce((d->'cbs'->>'apurado')::numeric, 0), coalesce((d->'cbs'->>'excedente')::numeric, 0),
             coalesce((d->'cbs'->>'inexigivel')::numeric, 0), coalesce((d->'cbs'->>'suspenso')::numeric, 0),
             coalesce((d->'cbs'->>'extinto')::numeric, 0), coalesce((d->'cbs'->>'saldoDevedor')::numeric, 0), p_solicitacao_id, now()
        from itens where coalesce(d->>'chave', '') <> ''
      on conflict (cnpj_base, pa, chave, origem) do update set
        documento = excluded.documento, emissao = excluded.emissao, registro = excluded.registro, atualizacao = excluded.atualizacao,
        apurado = excluded.apurado, excedente = excluded.excedente, inexigivel = excluded.inexigivel, suspenso = excluded.suspenso,
        extinto = excluded.extinto, saldo_devedor = excluded.saldo_devedor, solicitacao_id = excluded.solicitacao_id, importado_em = now()
      where t.atualizacao is null or excluded.atualizacao is null or excluded.atualizacao >= t.atualizacao
      returning 1
    ) select count(*) into v_n from ins;
  end if;

  update public.fiscal_cbs_solicitacoes set situacao = 'IMPORTADA', registros = v_n,
         gerado_em = nullif(p_arquivo->>'geradoEm', '')::timestamptz, atualizado_em = now()
   where id = p_solicitacao_id;
  return v_n;
end;
$$;

revoke all on function public.fiscal_cbs_salvar_credencial(text, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.fiscal_cbs_ler_credencial(text) from public, anon, authenticated;
revoke all on function public.fiscal_cbs_remover_credencial(text) from public, anon, authenticated;
revoke all on function public.fiscal_cbs_importar(bigint, jsonb) from public, anon, authenticated;
grant execute on function public.fiscal_cbs_salvar_credencial(text, text, text, text, text, text) to service_role;
grant execute on function public.fiscal_cbs_ler_credencial(text) to service_role;
grant execute on function public.fiscal_cbs_remover_credencial(text) to service_role;
grant execute on function public.fiscal_cbs_importar(bigint, jsonb) to service_role;

-- ---------------------------------------------------------------------------------------------
-- Painel de créditos: por empresa (CNPJ base) e mês.
--   * IBS e CBS destacados nas notas recebidas (autorizadas, sem desconhecimento / operação não realizada),
--     pelo mês de emissão — o IBS é a estimativa do crédito enquanto não há a API do IBS;
--   * CBS pela Receita (créditos e débitos), pelo período de apuração.
create or replace function public.fiscal_creditos_painel(p_desde date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_desde date := date_trunc('month', coalesce(p_desde, current_date - interval '5 months'))::date;
        v_ate date := (date_trunc('month', coalesce(p_ate, current_date)) + interval '1 month - 1 day')::date;
begin
  if public.fiscal_gestor() is null then raise exception 'Apenas o gestor fiscal vê os créditos.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'desde', v_desde, 'ate', v_ate,
    'credenciais', coalesce((select jsonb_agg(jsonb_build_object('cnpjBase', c.cnpj_base, 'ambiente', c.ambiente, 'clientId', c.client_id,
                        'testadoEm', c.testado_em, 'teste', c.teste_msg, 'atualizadoPor', c.atualizado_por, 'atualizadoEm', c.atualizado_em) order by c.cnpj_base)
                      from public.fiscal_cbs_credenciais c), '[]'::jsonb),
    'notas', coalesce((select jsonb_agg(x order by x.cnpj_base, x.mes) from (
        select left(n.cnpj_interessado, 8) as cnpj_base, to_char(date_trunc('month', n.data_emissao), 'YYYY-MM') as mes,
               count(*) as qtd,
               count(*) filter (where coalesce((n.dados->>'vIBS')::numeric, 0) > 0 or coalesce((n.dados->>'vCBS')::numeric, 0) > 0) as qtd_trib,
               count(*) filter (where n.tipo = 'nfe' and not n.tem_xml) as sem_xml,
               sum(coalesce(n.valor, 0)) as valor,
               sum(coalesce((n.dados->>'vBCIBSCBS')::numeric, 0)) as base,
               sum(coalesce((n.dados->>'vIBS')::numeric, 0)) as ibs,
               sum(coalesce((n.dados->>'vIBSUF')::numeric, 0)) as ibs_uf,
               sum(coalesce((n.dados->>'vIBSMun')::numeric, 0)) as ibs_mun,
               sum(coalesce((n.dados->>'vCBS')::numeric, 0)) as cbs,
               sum(coalesce((n.dados->>'vCredPresIBS')::numeric, 0)) as cred_pres_ibs,
               sum(coalesce((n.dados->>'vCredPresCBS')::numeric, 0)) as cred_pres_cbs
          from public.fiscal_notas n
         where n.data_emissao between v_desde and v_ate and n.situacao = 'autorizada'
           and coalesce(n.manifestacao, '') not in ('desconhecida', 'nao_realizada')
         group by 1, 2) x), '[]'::jsonb),
    'creditos', coalesce((select jsonb_agg(x order by x.cnpj_base, x.competencia) from (
        select cnpj_base, pa, competencia, count(*) as qtd, sum(apurado) as apurado, sum(a_apropriar) as a_apropriar, sum(apropriado) as apropriado,
               sum(utilizado) as utilizado, sum(saldo_credor) as saldo_credor, sum(pedido_ressarcimento) as ressarcimento,
               sum(inapropriavel + suspenso + prescrito + inutilizavel) as perdido, sum(excedente) as excedente, max(importado_em) as importado_em
          from public.fiscal_cbs_creditos where competencia between date_trunc('month', v_desde) and v_ate group by 1, 2, 3) x), '[]'::jsonb),
    'debitos', coalesce((select jsonb_agg(x order by x.cnpj_base, x.competencia) from (
        select cnpj_base, pa, competencia, count(*) as qtd, sum(apurado) as apurado, sum(extinto) as extinto, sum(saldo_devedor) as saldo_devedor
          from public.fiscal_cbs_debitos where competencia between date_trunc('month', v_desde) and v_ate group by 1, 2, 3) x), '[]'::jsonb),
    -- saldo credor total disponível hoje (todos os períodos)
    'saldo', coalesce((select jsonb_agg(x) from (
        select cnpj_base, sum(saldo_credor) as saldo_credor, sum(a_apropriar) as a_apropriar from public.fiscal_cbs_creditos group by 1) x), '[]'::jsonb),
    'saldo_devedor', coalesce((select jsonb_agg(x) from (
        select cnpj_base, sum(saldo_devedor) as saldo_devedor from public.fiscal_cbs_debitos group by 1) x), '[]'::jsonb),
    'solicitacoes', coalesce((select jsonb_agg(to_jsonb(s) - 'tiquete' order by s.id desc) from (
        select * from public.fiscal_cbs_solicitacoes order by id desc limit 30) s), '[]'::jsonb),
    -- conferência: notas com CBS destacada sem crédito na Receita, e créditos na Receita sem nota recebida aqui
    'sem_credito', coalesce((select jsonb_agg(x) from (
        select n.id, n.tipo, n.numero, n.emitente, n.data_emissao, n.chave, (n.dados->>'vCBS')::numeric as cbs, left(n.cnpj_interessado, 8) as cnpj_base
          from public.fiscal_notas n
         where n.data_emissao between v_desde and v_ate and n.situacao = 'autorizada'
           and coalesce(n.manifestacao, '') not in ('desconhecida', 'nao_realizada')
           and coalesce((n.dados->>'vCBS')::numeric, 0) > 0
           and not exists (select 1 from public.fiscal_cbs_creditos c where c.chave = n.chave)
         order by n.data_emissao limit 300) x), '[]'::jsonb),
    'sem_nota', coalesce((select jsonb_agg(x) from (
        select c.cnpj_base, c.pa, c.chave, c.documento, c.emissao, c.apurado
          from public.fiscal_cbs_creditos c
         where c.competencia between date_trunc('month', v_desde) and v_ate
           and not exists (select 1 from public.fiscal_notas n where n.chave = c.chave)
         order by c.emissao limit 300) x), '[]'::jsonb));
end;
$$;
revoke all on function public.fiscal_creditos_painel(date, date) from public, anon;
grant execute on function public.fiscal_creditos_painel(date, date) to authenticated;
