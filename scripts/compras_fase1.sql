-- Compras · Fase 1: solicitação de compra, aprovação por centro de custo e mesa de compras.
--
-- Substitui a solicitação de compra feita no Sienge. Fluxo:
--   1. Solicitação (SC): manual, ou trazida dos faltantes de requisição (compras_pendentes) e da reposição
--      abaixo do mínimo. Fica em rascunho até ser enviada para aprovação.
--   2. Aprovação: um nível, pelo aprovador do centro de custo (obra) cadastrado em compras_aprovadores.
--      Administrador aprova qualquer obra. A decisão é item a item: aprovar inteiro, cortar a quantidade
--      ou reprovar só um item. Também dá para reprovar tudo ou devolver para ajuste.
--   3. Mesa de compras: o item aprovado vai para o comprador do grupo do insumo (compras_comprador_grupos).
--      O que não tiver regra fica sem comprador até ser distribuído à mão.
--
-- Nesta fase SÓ O ADMINISTRADOR vê e usa o módulo: as tabelas só podem ser lidas por admin e toda gravação
-- passa pelas funções compras_* abaixo, que conferem o perfil. Para abrir a outros perfis nas próximas fases,
-- basta trocar a função compras_acesso().
--
-- Rodar uma vez no Supabase (SQL Editor) do projeto Estoque. Pode rodar de novo sem problema.

-- ---------- tabelas ----------
create table if not exists public.compras_aprovadores (
  obra_id        text        not null,
  usuario_id     uuid        not null,
  usuario_nome   text,
  criado_em      timestamptz not null default now(),
  criado_por_nome text,
  primary key (obra_id, usuario_id)
);

create table if not exists public.compras_comprador_grupos (
  grupo          text        primary key check (grupo = upper(btrim(grupo)) and length(grupo) > 0),
  comprador_id   uuid        not null,
  comprador_nome text,
  atualizado_em  timestamptz not null default now()
);

create table if not exists public.compras_solicitacoes (
  id                 bigint generated always as identity primary key,
  obra_id            text        not null,
  obra_nome          text,
  prioridade         text        not null default 'media' check (prioridade in ('baixa','media','alta','urgente')),
  data_necessidade   date,
  justificativa      text,
  status             text        not null default 'rascunho'
                       check (status in ('rascunho','aguardando_aprovacao','aprovada','aprovada_parcial','reprovada','devolvida','cancelada')),
  valor_estimado     numeric     not null default 0,
  solicitado_por     uuid        default auth.uid(),
  solicitado_por_nome text,
  criado_em          timestamptz not null default now(),
  atualizado_em      timestamptz not null default now(),
  enviado_em         timestamptz,
  decidido_em        timestamptz,
  decidido_por       uuid,
  decidido_por_nome  text,
  motivo_decisao     text
);
create index if not exists compras_solicitacoes_status_idx on public.compras_solicitacoes (status);
create index if not exists compras_solicitacoes_obra_idx on public.compras_solicitacoes (obra_id);

-- status do item: rascunho → aguardando → aprovado (na mesa de compras) | reprovado | cancelado
-- em_cotacao, em_pedido, recebido e atendido_estoque ficam reservados para as próximas fases.
create table if not exists public.compras_solicitacao_itens (
  id                  bigint generated always as identity primary key,
  solicitacao_id      bigint      not null references public.compras_solicitacoes(id) on delete cascade,
  obra_id             text        not null,
  ordem               integer     not null default 0,
  code                text        not null,
  descricao           text,
  unidade             text,
  grupo               text,
  quantidade          numeric     not null check (quantidade > 0),
  quantidade_aprovada numeric     check (quantidade_aprovada is null or quantidade_aprovada >= 0),
  valor_unit_estimado numeric     not null default 0 check (valor_unit_estimado >= 0),
  observacao          text,
  origem_tipo         text        check (origem_tipo in ('requisicao','reposicao')),
  origem_id           bigint,     -- compras_pendentes.id quando a origem é um faltante de requisição
  origem_ref          text,       -- texto para a tela: REQ-00123, "abaixo do mínimo"
  status              text        not null default 'rascunho'
                        check (status in ('rascunho','aguardando','aprovado','reprovado','cancelado',
                                          'em_cotacao','em_pedido','recebido','atendido_estoque')),
  motivo              text,       -- motivo do corte, da reprovação ou do cancelamento
  comprador_id        uuid,
  comprador_nome      text,
  distribuido_em      timestamptz,
  distribuido_auto    boolean     not null default false,
  aprovado_em         timestamptz,
  atualizado_em       timestamptz not null default now()
);
create index if not exists compras_sc_itens_sc_idx on public.compras_solicitacao_itens (solicitacao_id);
create index if not exists compras_sc_itens_status_idx on public.compras_solicitacao_itens (status);
-- um faltante de requisição só entra em UMA solicitação viva
create unique index if not exists compras_sc_itens_origem_req_un
  on public.compras_solicitacao_itens (origem_id)
  where origem_tipo = 'requisicao' and status not in ('reprovado','cancelado');
-- a reposição de um produto numa obra só entra em UMA solicitação viva
create unique index if not exists compras_sc_itens_origem_rep_un
  on public.compras_solicitacao_itens (obra_id, code)
  where origem_tipo = 'reposicao' and status not in ('reprovado','cancelado','recebido','atendido_estoque');

create table if not exists public.compras_eventos (
  id             bigint generated always as identity primary key,
  solicitacao_id bigint      references public.compras_solicitacoes(id) on delete cascade,
  tipo           text        not null,
  descricao      text,
  usuario_id     uuid        default auth.uid(),
  usuario_nome   text,
  criado_em      timestamptz not null default now()
);
create index if not exists compras_eventos_sc_idx on public.compras_eventos (solicitacao_id);

-- ---------- quem acessa ----------
-- Fase 1: só administrador ativo. Devolve o nome de quem está usando, ou null sem acesso.
create or replace function public.compras_acesso()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Administrador')
    from public.profiles p
   where p.id = auth.uid() and p.ativo and p.papel = 'admin';
$$;

-- Aprova a SC da obra: administrador, ou aprovador cadastrado para aquele centro de custo.
create or replace function public.compras_pode_aprovar(p_obra text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.ativo
                   and (p.papel = 'admin'
                        or exists (select 1 from public.compras_aprovadores a where a.obra_id = p_obra and a.usuario_id = p.id)));
$$;

-- ---------- RLS: leitura só para quem tem acesso; gravação só pelas funções ----------
alter table public.compras_aprovadores        enable row level security;
alter table public.compras_comprador_grupos   enable row level security;
alter table public.compras_solicitacoes       enable row level security;
alter table public.compras_solicitacao_itens  enable row level security;
alter table public.compras_eventos            enable row level security;

do $$
declare t text;
begin
  foreach t in array array['compras_aprovadores','compras_comprador_grupos','compras_solicitacoes','compras_solicitacao_itens','compras_eventos'] loop
    execute format('drop policy if exists "compras: leitura" on public.%I', t);
    execute format('create policy "compras: leitura" on public.%I for select to authenticated using (public.compras_acesso() is not null)', t);
  end loop;
  -- configuração (aprovadores e regras de distribuição): administrador grava direto
  foreach t in array array['compras_aprovadores','compras_comprador_grupos'] loop
    execute format('drop policy if exists "compras: configurar" on public.%I', t);
    execute format('create policy "compras: configurar" on public.%I for all to authenticated using (public.compras_acesso() is not null) with check (public.compras_acesso() is not null)', t);
  end loop;
end $$;

-- ---------- funções ----------
create or replace function public._compras_evento(p_sc bigint, p_tipo text, p_desc text, p_nome text)
returns void language sql security definer set search_path = public as $$
  insert into public.compras_eventos (solicitacao_id, tipo, descricao, usuario_nome) values (p_sc, p_tipo, p_desc, p_nome);
$$;

-- Criar ou alterar uma SC (rascunho ou devolvida) e, se p.enviar, mandar para aprovação.
-- p: { id?, obra_id, obra_nome, prioridade, data_necessidade (aaaa-mm-dd), justificativa, enviar (bool),
--      itens: [{ code, descricao, unidade, grupo, quantidade, valor_unit_estimado, observacao,
--                origem_tipo, origem_id, origem_ref }] }
create or replace function public.compras_sc_salvar(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_acesso();
  v_id bigint := nullif(p->>'id','')::bigint;
  v_sc public.compras_solicitacoes%rowtype;
  v_enviar boolean := coalesce((p->>'enviar')::boolean, false);
  v_obra text := nullif(btrim(p->>'obra_id'),'');
  v_data date;
  v_prior text := coalesce(nullif(p->>'prioridade',''),'media');
  v_it jsonb; v_ord int := 0; v_qtd numeric; v_vu numeric; v_total numeric := 0; v_codes text[] := '{}'; v_code text; v_chave text;
  v_st text; v_ist text;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if v_obra is null then raise exception 'Informe a obra (centro de custo).' using errcode = 'P0001'; end if;
  if v_prior not in ('baixa','media','alta','urgente') then raise exception 'Prioridade inválida.' using errcode = 'P0001'; end if;
  begin v_data := nullif(p->>'data_necessidade','')::date; exception when others then
    raise exception 'Data de necessidade inválida.' using errcode = 'P0001'; end;
  if jsonb_typeof(p->'itens') <> 'array' or jsonb_array_length(p->'itens') = 0 then
    raise exception 'A solicitação precisa de pelo menos um item.' using errcode = 'P0001'; end if;
  if v_enviar and v_data is null then raise exception 'Informe a data em que o material é necessário.' using errcode = 'P0001'; end if;
  if v_enviar and v_data < current_date then raise exception 'A data de necessidade não pode ser anterior a hoje.' using errcode = 'P0001'; end if;

  v_st  := case when v_enviar then 'aguardando_aprovacao' else 'rascunho' end;
  v_ist := case when v_enviar then 'aguardando' else 'rascunho' end;

  if v_id is not null then
    select * into v_sc from public.compras_solicitacoes where id = v_id for update;
    if not found then raise exception 'Solicitação não encontrada.' using errcode = 'P0001'; end if;
    if v_sc.status not in ('rascunho','devolvida') then
      raise exception 'Só dá para alterar uma solicitação em rascunho ou devolvida para ajuste.' using errcode = 'P0001'; end if;
    update public.compras_solicitacoes
       set obra_id = v_obra, obra_nome = p->>'obra_nome', prioridade = v_prior, data_necessidade = v_data,
           justificativa = nullif(btrim(p->>'justificativa'),''), status = v_st, atualizado_em = now(),
           enviado_em = case when v_enviar then now() else enviado_em end
     where id = v_id;
    delete from public.compras_solicitacao_itens where solicitacao_id = v_id;
  else
    insert into public.compras_solicitacoes (obra_id, obra_nome, prioridade, data_necessidade, justificativa, status,
                                             solicitado_por_nome, enviado_em)
    values (v_obra, p->>'obra_nome', v_prior, v_data, nullif(btrim(p->>'justificativa'),''), v_st,
            v_nome, case when v_enviar then now() end)
    returning id into v_id;
  end if;

  for v_it in select * from jsonb_array_elements(p->'itens') loop
    v_code := nullif(btrim(v_it->>'code'),'');
    if v_code is null then raise exception 'Item sem código de produto.' using errcode = 'P0001'; end if;
    -- o mesmo produto só se repete quando cada linha vem de uma origem diferente (ex.: duas requisições)
    v_chave := v_code || '|' || coalesce(v_it->>'origem_tipo','') || '|' || coalesce(v_it->>'origem_id','');
    if v_chave = any(v_codes) then
      raise exception 'O produto % aparece duas vezes na solicitação: junte as quantidades numa linha só.', v_code using errcode = 'P0001'; end if;
    v_codes := v_codes || v_chave;
    begin v_qtd := (v_it->>'quantidade')::numeric; exception when others then v_qtd := null; end;
    if v_qtd is null or v_qtd <= 0 then
      raise exception 'Quantidade inválida no item %.', coalesce(v_it->>'descricao', v_code) using errcode = 'P0001'; end if;
    begin v_vu := greatest(coalesce(nullif(v_it->>'valor_unit_estimado','')::numeric, 0), 0); exception when others then v_vu := 0; end;
    v_ord := v_ord + 1;
    insert into public.compras_solicitacao_itens (solicitacao_id, obra_id, ordem, code, descricao, unidade, grupo, quantidade,
        valor_unit_estimado, observacao, origem_tipo, origem_id, origem_ref, status)
    values (v_id, v_obra, v_ord, v_code, v_it->>'descricao', v_it->>'unidade', nullif(btrim(v_it->>'grupo'),''), v_qtd,
        v_vu, nullif(btrim(v_it->>'observacao'),''), nullif(v_it->>'origem_tipo',''), nullif(v_it->>'origem_id','')::bigint,
        nullif(v_it->>'origem_ref',''), v_ist);
    v_total := v_total + v_qtd * v_vu;
  end loop;
  update public.compras_solicitacoes set valor_estimado = v_total where id = v_id;

  perform public._compras_evento(v_id, case when v_enviar then 'enviada' else 'salva' end,
    case when v_enviar then 'Enviada para aprovação' else 'Salva em rascunho' end || ' · ' || v_ord || ' item(ns)', v_nome);
  return jsonb_build_object('id', v_id, 'status', v_st);
exception when unique_violation then
  raise exception 'Um dos itens já está em outra solicitação em andamento (mesmo faltante de requisição ou mesma reposição da obra).' using errcode = 'P0001';
end $$;

-- Cancelar a SC antes da decisão (rascunho, aguardando aprovação ou devolvida).
create or replace function public.compras_sc_cancelar(p_id bigint, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_st text;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo do cancelamento.' using errcode = 'P0001'; end if;
  select status into v_st from public.compras_solicitacoes where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada.' using errcode = 'P0001'; end if;
  if v_st not in ('rascunho','aguardando_aprovacao','devolvida') then
    raise exception 'Solicitação já decidida: cancele os itens na mesa de compras.' using errcode = 'P0001'; end if;
  update public.compras_solicitacoes set status = 'cancelada', motivo_decisao = btrim(p_motivo), atualizado_em = now() where id = p_id;
  update public.compras_solicitacao_itens set status = 'cancelado', motivo = btrim(p_motivo), atualizado_em = now() where solicitacao_id = p_id;
  perform public._compras_evento(p_id, 'cancelada', 'Cancelada: ' || btrim(p_motivo), v_nome);
end $$;

-- Decisão do aprovador do centro de custo.
-- p_acao: 'aprovar' (p_itens: [{ id, quantidade_aprovada, motivo }]; 0 reprova o item; item ausente = aprova inteiro)
--         'reprovar' (tudo) | 'devolver' (volta ao solicitante para ajuste). Motivo obrigatório nos dois últimos.
create or replace function public.compras_sc_decidir(p_id bigint, p_acao text, p_motivo text, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_acesso();
  v_sc public.compras_solicitacoes%rowtype;
  v_i public.compras_solicitacao_itens%rowtype;
  v_d jsonb; v_qa numeric; v_mot text; v_aprov int := 0; v_rep int := 0; v_corte int := 0; v_total numeric := 0; v_novo text;
  v_regra public.compras_comprador_grupos%rowtype;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into v_sc from public.compras_solicitacoes where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada.' using errcode = 'P0001'; end if;
  if v_sc.status <> 'aguardando_aprovacao' then raise exception 'Esta solicitação não está aguardando aprovação.' using errcode = 'P0001'; end if;
  if not public.compras_pode_aprovar(v_sc.obra_id) then
    raise exception 'Você não é aprovador de compras deste centro de custo.' using errcode = 'P0001'; end if;

  if p_acao in ('reprovar','devolver') then
    if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo.' using errcode = 'P0001'; end if;
    update public.compras_solicitacoes
       set status = case when p_acao = 'reprovar' then 'reprovada' else 'devolvida' end,
           decidido_em = now(), decidido_por = auth.uid(), decidido_por_nome = v_nome, motivo_decisao = btrim(p_motivo), atualizado_em = now()
     where id = p_id;
    update public.compras_solicitacao_itens
       set status = case when p_acao = 'reprovar' then 'reprovado' else 'rascunho' end,
           motivo = case when p_acao = 'reprovar' then btrim(p_motivo) else null end, atualizado_em = now()
     where solicitacao_id = p_id;
    perform public._compras_evento(p_id, p_acao, (case when p_acao = 'reprovar' then 'Reprovada: ' else 'Devolvida para ajuste: ' end) || btrim(p_motivo), v_nome);
    return jsonb_build_object('status', case when p_acao = 'reprovar' then 'reprovada' else 'devolvida' end);
  end if;
  if p_acao <> 'aprovar' then raise exception 'Ação inválida.' using errcode = 'P0001'; end if;

  for v_i in select * from public.compras_solicitacao_itens where solicitacao_id = p_id order by ordem for update loop
    select x into v_d from jsonb_array_elements(coalesce(p_itens,'[]'::jsonb)) x where (x->>'id')::bigint = v_i.id limit 1;
    v_qa := v_i.quantidade; v_mot := null;
    if v_d is not null then
      begin v_qa := (v_d->>'quantidade_aprovada')::numeric; exception when others then v_qa := null; end;
      if v_qa is null or v_qa < 0 then raise exception 'Quantidade aprovada inválida no item %.', coalesce(v_i.descricao, v_i.code) using errcode = 'P0001'; end if;
      if v_qa > v_i.quantidade then raise exception 'A quantidade aprovada do item % passa da solicitada.', coalesce(v_i.descricao, v_i.code) using errcode = 'P0001'; end if;
      v_mot := nullif(btrim(v_d->>'motivo'),'');
    end if;
    if v_qa < v_i.quantidade and v_mot is null then
      raise exception 'Informe o motivo do corte ou da reprovação do item %.', coalesce(v_i.descricao, v_i.code) using errcode = 'P0001'; end if;
    if v_qa = 0 then
      update public.compras_solicitacao_itens set status = 'reprovado', quantidade_aprovada = 0, motivo = v_mot, atualizado_em = now() where id = v_i.id;
      v_rep := v_rep + 1;
    else
      select * into v_regra from public.compras_comprador_grupos where grupo = upper(btrim(coalesce(v_i.grupo,'')));
      update public.compras_solicitacao_itens
         set status = 'aprovado', quantidade_aprovada = v_qa, motivo = v_mot, aprovado_em = now(), atualizado_em = now(),
             comprador_id = v_regra.comprador_id, comprador_nome = v_regra.comprador_nome,
             distribuido_em = case when v_regra.comprador_id is not null then now() end,
             distribuido_auto = v_regra.comprador_id is not null
       where id = v_i.id;
      v_aprov := v_aprov + 1; v_total := v_total + v_qa * v_i.valor_unit_estimado;
      if v_qa < v_i.quantidade then v_corte := v_corte + 1; end if;
    end if;
  end loop;

  v_novo := case when v_aprov = 0 then 'reprovada' when v_rep > 0 or v_corte > 0 then 'aprovada_parcial' else 'aprovada' end;
  if v_novo = 'reprovada' and nullif(btrim(p_motivo),'') is null then
    raise exception 'Todos os itens foram reprovados: informe o motivo geral.' using errcode = 'P0001'; end if;
  update public.compras_solicitacoes
     set status = v_novo, decidido_em = now(), decidido_por = auth.uid(), decidido_por_nome = v_nome,
         motivo_decisao = nullif(btrim(p_motivo),''), atualizado_em = now()
   where id = p_id;
  perform public._compras_evento(p_id, 'aprovada',
    case v_novo when 'aprovada' then 'Aprovada' when 'aprovada_parcial' then 'Aprovada em parte' else 'Reprovada' end
    || ' · ' || v_aprov || ' item(ns) aprovado(s)' || case when v_corte > 0 then ', ' || v_corte || ' com corte' else '' end
    || case when v_rep > 0 then ', ' || v_rep || ' reprovado(s)' else '' end
    || coalesce(' · ' || nullif(btrim(p_motivo),''), ''), v_nome);
  return jsonb_build_object('status', v_novo, 'aprovados', v_aprov, 'reprovados', v_rep, 'valor_aprovado', v_total);
end $$;

-- Mesa de compras: atribuir (ou tirar, com p_comprador nulo) o comprador de itens aprovados.
create or replace function public.compras_distribuir(p_itens bigint[], p_comprador uuid)
returns integer language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_comp text; v_n int; r record;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if p_comprador is not null then
    select coalesce(nullif(btrim(nome),''), email) into v_comp from public.profiles where id = p_comprador and ativo;
    if not found then raise exception 'Comprador não encontrado ou inativo.' using errcode = 'P0001'; end if;
  end if;
  update public.compras_solicitacao_itens
     set comprador_id = p_comprador, comprador_nome = v_comp,
         distribuido_em = case when p_comprador is null then null else now() end, distribuido_auto = false, atualizado_em = now()
   where id = any(p_itens) and status = 'aprovado';
  get diagnostics v_n = row_count;
  for r in select solicitacao_id, count(*) n from public.compras_solicitacao_itens where id = any(p_itens) and status = 'aprovado' group by 1 loop
    perform public._compras_evento(r.solicitacao_id, 'distribuida',
      case when p_comprador is null then r.n || ' item(ns) sem comprador' else r.n || ' item(ns) para ' || v_comp end, v_nome);
  end loop;
  return v_n;
end $$;

-- Mesa de compras: aplica as regras por grupo nos itens aprovados que estão sem comprador.
create or replace function public.compras_distribuir_auto()
returns integer language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_n int; r record;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  create temp table if not exists _compras_dist (id bigint, solicitacao_id bigint, comprador_nome text) on commit drop;
  delete from _compras_dist where true;
  with alvo as (
    update public.compras_solicitacao_itens i
       set comprador_id = g.comprador_id, comprador_nome = g.comprador_nome, distribuido_em = now(), distribuido_auto = true, atualizado_em = now()
      from public.compras_comprador_grupos g
     where i.status = 'aprovado' and i.comprador_id is null and g.grupo = upper(btrim(coalesce(i.grupo,'')))
    returning i.id, i.solicitacao_id, g.comprador_nome)
  insert into _compras_dist select * from alvo;
  select count(*) into v_n from _compras_dist;
  for r in select solicitacao_id, comprador_nome, count(*) n from _compras_dist group by 1, 2 loop
    perform public._compras_evento(r.solicitacao_id, 'distribuida', r.n || ' item(ns) para ' || r.comprador_nome || ' (regra por grupo)', v_nome);
  end loop;
  return v_n;
end $$;

-- Mesa de compras: cancelar itens aprovados que não serão mais comprados.
create or replace function public.compras_itens_cancelar(p_itens bigint[], p_motivo text)
returns integer language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_n int; r record;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo do cancelamento.' using errcode = 'P0001'; end if;
  update public.compras_solicitacao_itens set status = 'cancelado', motivo = btrim(p_motivo), atualizado_em = now()
   where id = any(p_itens) and status = 'aprovado';
  get diagnostics v_n = row_count;
  for r in select solicitacao_id, count(*) n from public.compras_solicitacao_itens where id = any(p_itens) and status = 'cancelado' group by 1 loop
    perform public._compras_evento(r.solicitacao_id, 'item_cancelado', r.n || ' item(ns) cancelado(s) na mesa: ' || btrim(p_motivo), v_nome);
  end loop;
  return v_n;
end $$;

revoke all on function public.compras_acesso() from public, anon;
revoke all on function public.compras_pode_aprovar(text) from public, anon;
revoke all on function public._compras_evento(bigint, text, text, text) from public, anon, authenticated;
revoke all on function public.compras_sc_salvar(jsonb) from public, anon;
revoke all on function public.compras_sc_cancelar(bigint, text) from public, anon;
revoke all on function public.compras_sc_decidir(bigint, text, text, jsonb) from public, anon;
revoke all on function public.compras_distribuir(bigint[], uuid) from public, anon;
revoke all on function public.compras_distribuir_auto() from public, anon;
revoke all on function public.compras_itens_cancelar(bigint[], text) from public, anon;
grant execute on function public.compras_acesso() to authenticated;
grant execute on function public.compras_pode_aprovar(text) to authenticated;
grant execute on function public.compras_sc_salvar(jsonb) to authenticated;
grant execute on function public.compras_sc_cancelar(bigint, text) to authenticated;
grant execute on function public.compras_sc_decidir(bigint, text, text, jsonb) to authenticated;
grant execute on function public.compras_distribuir(bigint[], uuid) to authenticated;
grant execute on function public.compras_distribuir_auto() to authenticated;
grant execute on function public.compras_itens_cancelar(bigint[], text) to authenticated;
