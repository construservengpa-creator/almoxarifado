-- Módulo Fiscal — Fase 1: notas fiscais recebidas, direto do Ambiente Nacional, dentro do Estoque.
-- Rodar UMA vez no SQL Editor do projeto do Estoque (pode rodar de novo: nada é apagado).
--
-- Quem busca as notas é a Edge Function "fiscal-dfe" (supabase/functions/fiscal-dfe), com o certificado A1
-- de cada empresa (TLS mútuo):
--   * NF-e e CT-e pela Distribuição DF-e do Ambiente Nacional (SEFAZ), NFS-e pelo ADN (nfse.gov.br);
--   * manifestação do destinatário da NF-e (ciência, confirmação, desconhecimento, operação não realizada),
--     com o evento assinado pelo certificado;
--   * depois da ciência, o XML completo da NF-e (consulta pela chave).
-- Cada documento recebido fica em fiscal_dfe_documentos; um gatilho consolida em fiscal_notas (uma linha por
-- nota: resumo → XML completo, cancelamento, manifestação). A tela "Fiscal › Notas recebidas" lê fiscal_notas,
-- mostra o DANFE a partir do XML e leva a nota para a entrada no estoque.
--
-- O certificado (.pfx) e a senha ficam no Vault do Supabase (cifrados): só a Edge Function (service_role) lê.
--
-- Quem acessa:
--   * gestor fiscal (manifesta, configura): administrador, setor fiscal/financeiro, ou profiles.acesso_fiscal;
--   * leitor (vê as notas, dá entrada, baixa XML/DANFE): o gestor, compras e almoxarifado.

-- ---------------------------------------------------------------------------------------------
-- Acesso
alter table public.profiles add column if not exists acesso_fiscal boolean;

-- Setores "fiscal" e "financeiro" em profiles, se houver uma regra (check) de setor.
do $$
declare c record; v_lista text;
begin
  for c in select con.conname from pg_constraint con
            where con.conrelid = 'public.profiles'::regclass and con.contype = 'c'
              and pg_get_constraintdef(con.oid) ilike '%setor%'
              and (pg_get_constraintdef(con.oid) not ilike '%fiscal%' or pg_get_constraintdef(con.oid) not ilike '%financeiro%')
  loop
    select string_agg(quote_literal(s), ', ') into v_lista from (
      select distinct setor as s from public.profiles where setor is not null
      union select unnest(array['almoxarifado','compras','frotas','oficina','fiscal','financeiro'])) x;
    execute format('alter table public.profiles drop constraint %I', c.conname);
    execute format('alter table public.profiles add constraint %I check (setor is null or setor in (%s))', c.conname, v_lista);
  end loop;
end $$;
comment on column public.profiles.acesso_fiscal is 'Gestor do módulo Fiscal (manifestação, certificados de busca, créditos). null/false = pelo papel/setor.';

create or replace function public.fiscal_usuario()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário') from public.profiles p where p.id = auth.uid() and p.ativo;
$$;

create or replace function public.fiscal_gestor()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário') from public.profiles p
   where p.id = auth.uid() and p.ativo
     and (p.papel = 'admin' or coalesce(p.acesso_fiscal, false) or p.setor in ('fiscal', 'financeiro'));
$$;

create or replace function public.fiscal_leitor()
returns boolean language sql stable security definer set search_path = public as $$
  select public.fiscal_gestor() is not null
      or exists (select 1 from public.profiles p where p.id = auth.uid() and p.ativo and p.setor in ('compras', 'almoxarifado'));
$$;

-- ---------------------------------------------------------------------------------------------
-- Tabelas

-- Configuração geral (uma linha só).
create table if not exists public.fiscal_config (
  id boolean primary key default true check (id),
  data_inicio date not null default (current_date - 30), -- documentos emitidos antes disso não são guardados
  busca_automatica boolean not null default false,       -- agendamento (pg_cron) ligado?
  atualizado_por text,
  atualizado_em timestamptz not null default now()
);
insert into public.fiscal_config (id) values (true) on conflict do nothing;

-- Certificado de cada empresa consultada (o arquivo e a senha ficam no Vault).
create table if not exists public.fiscal_certificados (
  cnpj text primary key check (cnpj ~ '^\d{14}$'),
  uf text not null default '15' check (uf ~ '^\d{2}$'),   -- código IBGE da UF (cUFAutor) — 15 = Pará
  tipos text[] not null default array['nfe', 'cte', 'nfse'],
  ativo boolean not null default true,
  titular text,
  cnpj_certificado text,
  validade timestamptz,
  vault_pfx_id uuid,
  vault_senha_id uuid,
  atualizado_por text,
  atualizado_em timestamptz not null default now()
);

-- Até onde já foi lido (NSU) de cada empresa em cada ambiente.
create table if not exists public.fiscal_dfe_controle (
  cnpj text not null,
  tipo text not null check (tipo in ('nfe', 'cte', 'nfse')),
  ult_nsu bigint not null default 0,
  max_nsu bigint,
  ultima_consulta timestamptz,
  proxima_consulta timestamptz,                           -- a SEFAZ exige 1 h de espera quando chega ao fim
  ultimo_status text,
  ultima_mensagem text,
  primary key (cnpj, tipo)
);

-- Cada documento recebido do Ambiente Nacional (resumo, nota completa ou evento).
create table if not exists public.fiscal_dfe_documentos (
  id bigint generated always as identity primary key,
  tipo text not null check (tipo in ('nfe', 'cte', 'nfse')),
  cnpj_interessado text not null,
  nsu bigint not null,
  schema text,
  categoria text not null check (categoria in ('resumo', 'documento', 'evento', 'outro')),
  chave text,
  numero text,
  serie text,
  emitente text,
  cnpj_emitente text,
  destinatario text,
  cnpj_destinatario text,
  valor numeric,
  data_emissao date,
  evento text,
  dados jsonb not null default '{}'::jsonb,
  xml text,
  nota_id bigint,
  recebido_em timestamptz not null default now(),
  unique (tipo, cnpj_interessado, nsu)
);
create index if not exists fiscal_dfe_documentos_chave_idx on public.fiscal_dfe_documentos (chave);

-- Nota fiscal recebida (uma por tipo + chave), consolidada a partir dos documentos.
create table if not exists public.fiscal_notas (
  id bigint generated always as identity primary key,
  tipo text not null check (tipo in ('nfe', 'cte', 'nfse')),
  chave text not null,
  cnpj_interessado text not null,                         -- empresa do grupo que recebeu (consultada)
  numero text,
  serie text,
  emitente text,
  cnpj_emitente text,
  destinatario text,
  cnpj_destinatario text,
  valor numeric,
  data_emissao date,
  situacao text not null default 'autorizada' check (situacao in ('autorizada', 'cancelada', 'denegada')),
  tem_xml boolean not null default false,                 -- false = só o resumo (falta a ciência)
  xml text,                                               -- XML completo (procNFe / CT-e / NFS-e)
  dados jsonb not null default '{}'::jsonb,               -- natOp, protocolo, IBS/CBS, duplicatas...
  eventos jsonb not null default '[]'::jsonb,             -- cancelamento, carta de correção, manifestações
  manifestacao text check (manifestacao in ('ciencia', 'confirmada', 'desconhecida', 'nao_realizada')),
  manifestacao_em timestamptz,
  manifestacao_por text,
  manifestacao_protocolo text,
  entrada text not null default 'pendente' check (entrada in ('pendente', 'lancada', 'ignorada')),
  entrada_ref text,                                       -- id da nota de entrada no Estoque
  entrada_obra text,
  entrada_em timestamptz,
  entrada_por text,
  entrada_obs text,
  pedido_id bigint,                                       -- pedido de compra (conferência / financeiro)
  recebido_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  unique (tipo, chave)
);
create index if not exists fiscal_notas_emissao_idx on public.fiscal_notas (data_emissao desc);
create index if not exists fiscal_notas_entrada_idx on public.fiscal_notas (entrada) where entrada = 'pendente';

-- Manifestações enviadas por este sistema (com o retorno da SEFAZ).
create table if not exists public.fiscal_manifestacoes (
  id bigint generated always as identity primary key,
  nota_id bigint not null references public.fiscal_notas(id) on delete cascade,
  tp_evento text not null,
  justificativa text,
  ok boolean not null default false,
  cstat text,
  xmotivo text,
  protocolo text,
  registrado_em timestamptz,
  xml_proc text,                                          -- procEventoNFe (evento assinado + retorno)
  usuario_id uuid,
  usuario_nome text,
  criado_em timestamptz not null default now()
);
create index if not exists fiscal_manifestacoes_nota_idx on public.fiscal_manifestacoes (nota_id);

alter table public.fiscal_config enable row level security;
alter table public.fiscal_certificados enable row level security;
alter table public.fiscal_dfe_controle enable row level security;
alter table public.fiscal_dfe_documentos enable row level security;
alter table public.fiscal_notas enable row level security;
alter table public.fiscal_manifestacoes enable row level security;
revoke all on public.fiscal_config, public.fiscal_certificados, public.fiscal_dfe_controle,
              public.fiscal_dfe_documentos, public.fiscal_notas, public.fiscal_manifestacoes from anon, authenticated;
grant select on public.fiscal_notas, public.fiscal_manifestacoes, public.fiscal_config to authenticated;

drop policy if exists fiscal_notas_ler on public.fiscal_notas;
create policy fiscal_notas_ler on public.fiscal_notas for select to authenticated using (public.fiscal_leitor());
drop policy if exists fiscal_manifestacoes_ler on public.fiscal_manifestacoes;
create policy fiscal_manifestacoes_ler on public.fiscal_manifestacoes for select to authenticated using (public.fiscal_leitor());
drop policy if exists fiscal_config_ler on public.fiscal_config;
create policy fiscal_config_ler on public.fiscal_config for select to authenticated using (public.fiscal_leitor());

-- ---------------------------------------------------------------------------------------------
-- Consolidação: documento recebido → fiscal_notas

-- Recalcula cancelamento, eventos e manifestação de uma nota a partir dos eventos recebidos e das
-- manifestações enviadas por aqui. Idempotente.
create or replace function public.fiscal_aplicar_eventos(p_nota_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_nota public.fiscal_notas;
  v_ev jsonb;
  v_man record;
begin
  select * into v_nota from public.fiscal_notas where id = p_nota_id;
  if not found then return; end if;

  select coalesce(jsonb_agg(e order by e->>'dh'), '[]'::jsonb) into v_ev from (
    select jsonb_build_object('tp', d.dados->>'tpEvento', 'desc', d.evento, 'dh', coalesce(d.dados->>'dhEvento', d.recebido_em::text),
                              'just', d.dados->>'justificativa', 'correcao', d.dados->>'correcao', 'origem', 'sefaz') as e
      from public.fiscal_dfe_documentos d
     where d.categoria = 'evento' and d.chave = v_nota.chave and d.tipo = v_nota.tipo
    union all
    select jsonb_build_object('tp', m.tp_evento, 'desc', m.xmotivo, 'dh', coalesce(m.registrado_em, m.criado_em)::text,
                              'just', m.justificativa, 'protocolo', m.protocolo, 'por', m.usuario_nome, 'origem', 'sistema')
      from public.fiscal_manifestacoes m where m.nota_id = p_nota_id and m.ok
  ) x;

  -- manifestação mais recente (as conclusivas valem mais que a ciência)
  select tp, dh, por, protocolo into v_man from (
    select e->>'tp' as tp, (e->>'dh') as dh, e->>'por' as por, e->>'protocolo' as protocolo
      from jsonb_array_elements(v_ev) e where e->>'tp' in ('210200', '210210', '210220', '210240')
  ) y order by (tp <> '210210') desc, dh desc limit 1;

  update public.fiscal_notas n set
    eventos = v_ev,
    situacao = case when exists (select 1 from jsonb_array_elements(v_ev) e where e->>'tp' in ('110111', '110112'))
                    then 'cancelada' else n.situacao end,
    manifestacao = case v_man.tp when '210200' then 'confirmada' when '210210' then 'ciencia'
                                 when '210220' then 'desconhecida' when '210240' then 'nao_realizada' else n.manifestacao end,
    manifestacao_em = case when v_man.tp is not null then
                        coalesce((case when v_man.dh ~ '^\d{4}-\d{2}-\d{2}' then v_man.dh::timestamptz end), n.manifestacao_em)
                      else n.manifestacao_em end,
    manifestacao_por = coalesce(v_man.por, n.manifestacao_por),
    manifestacao_protocolo = coalesce(v_man.protocolo, n.manifestacao_protocolo),
    atualizado_em = now()
  where n.id = p_nota_id;
end;
$$;

create or replace function public.fiscal_consolidar_documento()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_id bigint;
  v_sit text;
begin
  if new.chave is null or new.chave = '' or new.categoria = 'outro' then return null; end if;

  if new.categoria in ('resumo', 'documento') then
    v_sit := case new.dados->>'cSit' when '3' then 'cancelada' when '2' then 'denegada' else 'autorizada' end;
    insert into public.fiscal_notas as n (tipo, chave, cnpj_interessado, numero, serie, emitente, cnpj_emitente,
                                          destinatario, cnpj_destinatario, valor, data_emissao, situacao, tem_xml, xml, dados)
    values (new.tipo, new.chave, new.cnpj_interessado, new.numero, new.serie, new.emitente, new.cnpj_emitente,
            new.destinatario, new.cnpj_destinatario, new.valor, new.data_emissao, v_sit,
            new.categoria = 'documento', case when new.categoria = 'documento' then new.xml end, new.dados)
    on conflict (tipo, chave) do update set
      numero = coalesce(excluded.numero, n.numero),
      serie = coalesce(excluded.serie, n.serie),
      emitente = coalesce(excluded.emitente, n.emitente),
      cnpj_emitente = coalesce(excluded.cnpj_emitente, n.cnpj_emitente),
      destinatario = coalesce(excluded.destinatario, n.destinatario),
      cnpj_destinatario = coalesce(excluded.cnpj_destinatario, n.cnpj_destinatario),
      valor = coalesce(excluded.valor, n.valor),
      data_emissao = coalesce(excluded.data_emissao, n.data_emissao),
      situacao = case when n.situacao = 'cancelada' then n.situacao else excluded.situacao end,
      tem_xml = n.tem_xml or excluded.tem_xml,
      xml = coalesce(excluded.xml, n.xml),
      dados = n.dados || excluded.dados,
      atualizado_em = now()
    returning id into v_id;
  else
    select id into v_id from public.fiscal_notas where tipo = new.tipo and chave = new.chave;
  end if;

  if v_id is not null then
    update public.fiscal_dfe_documentos set nota_id = v_id where id = new.id;
    perform public.fiscal_aplicar_eventos(v_id);
  end if;
  return null;
end;
$$;

drop trigger if exists fiscal_dfe_documentos_consolidar on public.fiscal_dfe_documentos;
create trigger fiscal_dfe_documentos_consolidar after insert on public.fiscal_dfe_documentos
  for each row execute function public.fiscal_consolidar_documento();

-- ---------------------------------------------------------------------------------------------
-- Certificado no Vault (só service_role — a Edge Function).
create or replace function public.fiscal_salvar_credencial(
  p_cnpj text, p_uf text, p_tipos text[], p_pfx_base64 text, p_senha text,
  p_titular text, p_cnpj_certificado text, p_validade timestamptz, p_usuario text)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_cert public.fiscal_certificados;
  v_pfx uuid;
  v_senha uuid;
begin
  if p_cnpj !~ '^\d{14}$' then raise exception 'CNPJ inválido.' using errcode = '22023'; end if;
  select * into v_cert from public.fiscal_certificados where cnpj = p_cnpj;
  if v_cert.vault_pfx_id is not null and exists (select 1 from vault.secrets where id = v_cert.vault_pfx_id) then
    perform vault.update_secret(v_cert.vault_pfx_id, p_pfx_base64);
    v_pfx := v_cert.vault_pfx_id;
  else
    v_pfx := vault.create_secret(p_pfx_base64, 'fiscal_pfx_' || p_cnpj || '_' || extract(epoch from clock_timestamp())::bigint,
                                 'Certificado A1 (módulo Fiscal) — ' || p_cnpj);
  end if;
  if v_cert.vault_senha_id is not null and exists (select 1 from vault.secrets where id = v_cert.vault_senha_id) then
    perform vault.update_secret(v_cert.vault_senha_id, p_senha);
    v_senha := v_cert.vault_senha_id;
  else
    v_senha := vault.create_secret(p_senha, 'fiscal_senha_' || p_cnpj || '_' || extract(epoch from clock_timestamp())::bigint,
                                   'Senha do certificado A1 (módulo Fiscal) — ' || p_cnpj);
  end if;
  insert into public.fiscal_certificados as c (cnpj, uf, tipos, ativo, titular, cnpj_certificado, validade,
                                               vault_pfx_id, vault_senha_id, atualizado_por, atualizado_em)
  values (p_cnpj, coalesce(p_uf, '15'), coalesce(p_tipos, array['nfe', 'cte', 'nfse']), true, p_titular,
          p_cnpj_certificado, p_validade, v_pfx, v_senha, p_usuario, now())
  on conflict (cnpj) do update set
    uf = excluded.uf, tipos = excluded.tipos, ativo = true, titular = excluded.titular,
    cnpj_certificado = excluded.cnpj_certificado, validade = excluded.validade,
    vault_pfx_id = excluded.vault_pfx_id, vault_senha_id = excluded.vault_senha_id,
    atualizado_por = excluded.atualizado_por, atualizado_em = now();
end;
$$;

create or replace function public.fiscal_ler_credencial(p_cnpj text)
returns table (cnpj text, uf text, tipos text[], pfx_base64 text, senha text)
language sql security definer set search_path = public as $$
  select c.cnpj, c.uf, c.tipos,
         (select decrypted_secret from vault.decrypted_secrets where id = c.vault_pfx_id),
         (select decrypted_secret from vault.decrypted_secrets where id = c.vault_senha_id)
    from public.fiscal_certificados c
   where c.cnpj = p_cnpj and c.ativo;
$$;

create or replace function public.fiscal_remover_credencial(p_cnpj text)
returns void language plpgsql security definer set search_path = public as $$
declare v_cert public.fiscal_certificados;
begin
  select * into v_cert from public.fiscal_certificados where cnpj = p_cnpj;
  if not found then return; end if;
  delete from vault.secrets where id in (v_cert.vault_pfx_id, v_cert.vault_senha_id);
  delete from public.fiscal_certificados where cnpj = p_cnpj;
end;
$$;

-- Segredo que o agendamento (pg_cron) manda no cabeçalho da chamada à Edge Function.
do $do$
begin
  if not exists (select 1 from vault.secrets where name = 'fiscal_agendamento_segredo') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'fiscal_agendamento_segredo',
                                'Módulo Fiscal: confere as chamadas agendadas à Edge Function fiscal-dfe');
  end if;
end;
$do$;

create or replace function public.fiscal_confere_agendamento(p_segredo text)
returns boolean language sql security definer set search_path = public as $$
  select coalesce(p_segredo, '') <> ''
     and exists (select 1 from vault.decrypted_secrets where name = 'fiscal_agendamento_segredo' and decrypted_secret = p_segredo);
$$;

revoke all on function public.fiscal_salvar_credencial(text, text, text[], text, text, text, text, timestamptz, text) from public, anon, authenticated;
revoke all on function public.fiscal_ler_credencial(text) from public, anon, authenticated;
revoke all on function public.fiscal_remover_credencial(text) from public, anon, authenticated;
revoke all on function public.fiscal_confere_agendamento(text) from public, anon, authenticated;
revoke all on function public.fiscal_aplicar_eventos(bigint) from public, anon, authenticated;
revoke all on function public.fiscal_consolidar_documento() from public, anon, authenticated;
grant execute on function public.fiscal_salvar_credencial(text, text, text[], text, text, text, text, timestamptz, text) to service_role;
grant execute on function public.fiscal_ler_credencial(text) to service_role;
grant execute on function public.fiscal_remover_credencial(text) to service_role;
grant execute on function public.fiscal_confere_agendamento(text) to service_role;
grant execute on function public.fiscal_aplicar_eventos(bigint) to service_role;

-- ---------------------------------------------------------------------------------------------
-- RPCs da tela

-- Painel: certificados (sem o arquivo), andamento da leitura e configuração.
create or replace function public.fiscal_painel()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.fiscal_leitor() then raise exception 'Sem acesso ao módulo Fiscal.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'gestor', public.fiscal_gestor() is not null,
    'admin', exists (select 1 from public.profiles where id = auth.uid() and ativo and papel = 'admin'),
    'config', (select to_jsonb(c) from public.fiscal_config c where id),
    'certificados', coalesce((select jsonb_agg(jsonb_build_object('cnpj', c.cnpj, 'uf', c.uf, 'tipos', c.tipos, 'ativo', c.ativo,
                       'titular', c.titular, 'cnpjCertificado', c.cnpj_certificado, 'validade', c.validade,
                       'atualizadoPor', c.atualizado_por, 'atualizadoEm', c.atualizado_em) order by c.cnpj)
                     from public.fiscal_certificados c), '[]'::jsonb),
    'controle', coalesce((select jsonb_agg(to_jsonb(k) order by k.cnpj, k.tipo) from public.fiscal_dfe_controle k), '[]'::jsonb));
end;
$$;

create or replace function public.fiscal_config_salvar(p_data_inicio date, p_busca_automatica boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fiscal_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor fiscal altera a configuração.' using errcode = '42501'; end if;
  update public.fiscal_config set data_inicio = coalesce(p_data_inicio, data_inicio),
         busca_automatica = coalesce(p_busca_automatica, busca_automatica), atualizado_por = v_nome, atualizado_em = now()
   where id;
end;
$$;

-- XML completo (ou o resumo) de uma nota, para o DANFE e o download.
create or replace function public.fiscal_nota_xml(p_id bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v public.fiscal_notas; v_res text;
begin
  if not public.fiscal_leitor() then raise exception 'Sem acesso ao módulo Fiscal.' using errcode = '42501'; end if;
  select * into v from public.fiscal_notas where id = p_id;
  if not found then raise exception 'Nota não encontrada.'; end if;
  if v.xml is null then
    select d.xml into v_res from public.fiscal_dfe_documentos d
     where d.tipo = v.tipo and d.chave = v.chave and d.categoria = 'resumo' order by d.id desc limit 1;
  end if;
  return jsonb_build_object('completo', v.xml is not null, 'xml', coalesce(v.xml, v_res));
end;
$$;

-- Entrada no estoque: lançada (com a referência da nota de entrada) / ignorada / volta a pendente.
-- p_ref = id da nota no Estoque. Também aceita a chave (a entrada salva no Estoque procura pela chave).
create or replace function public.fiscal_nota_entrada(p_id bigint, p_chave text, p_status text, p_ref text, p_obra text, p_obs text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fiscal_usuario(); v_id bigint;
begin
  if not public.fiscal_leitor() then raise exception 'Sem acesso ao módulo Fiscal.' using errcode = '42501'; end if;
  if p_status not in ('pendente', 'lancada', 'ignorada') then raise exception 'Situação inválida.'; end if;
  if p_status = 'ignorada' and coalesce(btrim(p_obs), '') = '' then raise exception 'Informe o motivo.'; end if;
  update public.fiscal_notas n set
    entrada = p_status,
    entrada_ref = case when p_status = 'pendente' then null else coalesce(p_ref, n.entrada_ref) end,
    entrada_obra = case when p_status = 'pendente' then null else coalesce(p_obra, n.entrada_obra) end,
    entrada_obs = case when p_status = 'pendente' then null else p_obs end,
    entrada_em = case when p_status = 'pendente' then null else now() end,
    entrada_por = case when p_status = 'pendente' then null else v_nome end,
    atualizado_em = now()
   where (p_id is not null and n.id = p_id)
      or (p_id is null and p_chave is not null and n.chave = regexp_replace(p_chave, '\D', '', 'g') and n.tipo = 'nfe')
  returning n.id into v_id;
  return jsonb_build_object('id', v_id);
end;
$$;

revoke all on function public.fiscal_painel() from public, anon;
revoke all on function public.fiscal_config_salvar(date, boolean) from public, anon;
revoke all on function public.fiscal_nota_xml(bigint) from public, anon;
revoke all on function public.fiscal_nota_entrada(bigint, text, text, text, text, text) from public, anon;
grant execute on function public.fiscal_painel() to authenticated;
grant execute on function public.fiscal_config_salvar(date, boolean) to authenticated;
grant execute on function public.fiscal_nota_xml(bigint) to authenticated;
grant execute on function public.fiscal_nota_entrada(bigint, text, text, text, text, text) to authenticated;
grant execute on function public.fiscal_usuario() to authenticated;
grant execute on function public.fiscal_gestor() to authenticated;
grant execute on function public.fiscal_leitor() to authenticated;

-- ---------------------------------------------------------------------------------------------
-- Busca automática: a cada hora, no minuto 37 (o Controle de Notas busca no minuto 7 — a SEFAZ bloqueia por
-- 1 hora quem consulta de novo antes de passar 1 hora do fim da fila). Só roda se ligada na tela.
-- Precisa das extensões pg_cron e pg_net (Database › Extensions); sem elas, a busca fica só no botão.
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'fiscal-dfe';
    perform cron.schedule('fiscal-dfe', '37 * * * *', $cron$
      select net.http_post(
        url := 'https://qjmqburjyqlgwjihvlgp.supabase.co/functions/v1/fiscal-dfe',
        headers := jsonb_build_object('Content-Type', 'application/json',
          'x-fiscal-agendamento', (select decrypted_secret from vault.decrypted_secrets where name = 'fiscal_agendamento_segredo')),
        body := '{"acao":"agendado"}'::jsonb,
        timeout_milliseconds := 150000)
      where exists (select 1 from public.fiscal_config where id and busca_automatica);
    $cron$);
  else
    raise notice 'pg_cron/pg_net não instalados: a busca automática fica desligada (use o botão "Buscar notas").';
  end if;
end;
$do$;
