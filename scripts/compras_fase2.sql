-- Compras · Fase 2: fornecedores, cotação (certame) trazida do Painel de Suprimentos, pedido de compra gerado
-- pelo mapa comparativo e aprovação do pedido em três ou mais alçadas.
--
-- Rodar DEPOIS de scripts/compras_fase1.sql, uma vez, no SQL Editor do Supabase (projeto Estoque).
-- Pode rodar de novo sem problema.
--
-- Fluxo:
--   1. Mesa de compras → "Nova cotação": os itens aprovados escolhidos viram os itens da cotação (o mesmo
--      produto de solicitações diferentes vira um item só, com a soma das quantidades). Itens ficam "em cotação".
--   2. Convites: um link exclusivo por fornecedor (cotacao/?t=<token>), enviado pelo WhatsApp. O fornecedor
--      responde sem login, só pelas funções compras_portal_obter / compras_portal_responder, e nunca vê os preços
--      dos concorrentes. O comprador também pode lançar a resposta à mão.
--   3. Mapa comparativo pelo custo líquido (preço + IBS/CBS por fora − crédito de IBS/CBS), vencedor por item
--      ou global; justificativa obrigatória quando o vencedor não é o menor custo líquido.
--   4. "Gerar pedidos": um pedido de compra por fornecedor vencedor e por obra. O que o fornecedor não ofertou
--      (ou ofertou a menos) volta para a mesa de compras.
--   5. Aprovação do pedido em alçadas sequenciais (mínimo de 3 níveis). Cada nível entra conforme o valor do
--      pedido e tem um ou mais aprovadores; regra "um aprova" ou "todos aprovam". Reprovação devolve ao
--      comprador; alteração e reenvio recomeçam a cadeia.
--
-- Como na fase 1, só o administrador lê as tabelas (compras_acesso()) e toda gravação de solicitação, cotação
-- e pedido passa pelas funções compras_*. Cadastros (fornecedores, alçadas) o administrador grava direto.

-- =====================================================================================================
-- Fornecedores
-- =====================================================================================================
create table if not exists public.compras_fornecedores (
  id               bigint generated always as identity primary key,
  nome             text        not null check (length(btrim(nome)) > 0),
  cnpj             text,
  contato          text,
  telefone         text,                   -- WhatsApp: só dígitos com DDI (ex.: 5591999999999)
  email            text,
  cidade           text,
  uf               text,
  insumos          text,                   -- o que costuma fornecer (ajuda a escolher quem convidar)
  observacao       text,
  regime_ibs_cbs   text check (regime_ibs_cbs is null or regime_ibs_cbs in ('regular','simples','simples_por_fora')),
  aliq_cbs_padrao  numeric check (aliq_cbs_padrao is null or aliq_cbs_padrao between 0 and 100),
  aliq_ibs_padrao  numeric check (aliq_ibs_padrao is null or aliq_ibs_padrao between 0 and 100),
  ativo            boolean     not null default true,
  painel_id        bigint,                 -- id em cotacao_fornecedores do Painel, quando veio de lá
  criado_por_nome  text,
  criado_em        timestamptz not null default now(),
  atualizado_em    timestamptz not null default now()
);
create unique index if not exists compras_fornecedores_cnpj_un
  on public.compras_fornecedores ((regexp_replace(cnpj, '\D', '', 'g')))
  where cnpj is not null and length(regexp_replace(cnpj, '\D', '', 'g')) > 0;

-- =====================================================================================================
-- Cotação (certame)
-- =====================================================================================================
create table if not exists public.compras_cotacoes (
  id                  bigint generated always as identity primary key,
  titulo              text        not null,
  empresa_solicitante text,
  localidade_entrega  text,
  comprador_nome      text,
  comprador_telefone  text,
  prazo_resposta      timestamptz,
  criterio            text        not null default 'item' check (criterio in ('item','global')),
  credito_ibs_cbs_pct numeric     not null default 100 check (credito_ibs_cbs_pct between 0 and 100),
  status              text        not null default 'rascunho'
                        check (status in ('rascunho','em_cotacao','em_analise','concluida','cancelada')),
  observacao          text,       -- aparece para o fornecedor
  vencedor_convite_id bigint,     -- critério global
  justificativa       text,
  concluido_em        timestamptz,
  concluido_por_nome  text,
  pedidos_gerados_em  timestamptz,
  motivo_cancelamento text,
  criado_por          uuid        default auth.uid(),
  criado_por_nome     text,
  criado_em           timestamptz not null default now()
);

create table if not exists public.compras_cotacao_itens (
  id                  bigint generated always as identity primary key,
  cotacao_id          bigint      not null references public.compras_cotacoes(id) on delete cascade,
  ordem               integer     not null default 0,
  code                text,
  insumo              text        not null,
  detalhe             text,
  unidade             text,
  quantidade          numeric     not null check (quantidade > 0),
  obras               text,       -- obras atendidas (texto para a tela e para o fornecedor)
  vencedor_convite_id bigint,
  justificativa       text
);
create index if not exists compras_cot_itens_cot_idx on public.compras_cotacao_itens (cotacao_id);

-- de quais itens de solicitação veio cada item cotado
create table if not exists public.compras_cotacao_item_scs (
  cotacao_item_id bigint not null references public.compras_cotacao_itens(id) on delete cascade,
  sc_item_id      bigint not null references public.compras_solicitacao_itens(id),
  quantidade      numeric not null,
  primary key (cotacao_item_id, sc_item_id)
);

create table if not exists public.compras_cotacao_convites (
  id                 bigint generated always as identity primary key,
  cotacao_id         bigint      not null references public.compras_cotacoes(id) on delete cascade,
  fornecedor_id      bigint      not null references public.compras_fornecedores(id),
  token              uuid        not null default gen_random_uuid() unique,
  status             text        not null default 'pendente' check (status in ('pendente','enviado','respondido','declinou')),
  enviado_em         timestamptz,
  respondido_em      timestamptz,
  respondido_via     text        check (respondido_via in ('link','manual')),
  condicao_pagamento text,
  prazo_entrega      text,
  validade_proposta  date,
  frete_total        numeric     not null default 0 check (frete_total >= 0),
  regime_tributario  text        check (regime_tributario is null or regime_tributario in ('regular','simples','simples_por_fora')),
  observacao         text,
  termo_aceito_em    timestamptz,
  termo_nome         text,
  termo_cargo        text,
  termo_versao       text,
  termo_texto        text,
  editado_em         timestamptz,
  editado_por_nome   text,
  unique (cotacao_id, fornecedor_id)
);
create index if not exists compras_cot_conv_cot_idx on public.compras_cotacao_convites (cotacao_id);

create table if not exists public.compras_cotacao_respostas (
  id                    bigint generated always as identity primary key,
  convite_id            bigint  not null references public.compras_cotacao_convites(id) on delete cascade,
  item_id               bigint  not null references public.compras_cotacao_itens(id) on delete cascade,
  valor_unitario        numeric check (valor_unitario is null or valor_unitario >= 0),
  aliq_cbs              numeric check (aliq_cbs is null or aliq_cbs between 0 and 100),
  aliq_ibs              numeric check (aliq_ibs is null or aliq_ibs between 0 and 100),
  marca                 text,
  observacao            text,
  disponivel            boolean not null default true,
  quantidade_ofertada   numeric check (quantidade_ofertada is null or quantidade_ofertada > 0),  -- nula = atende tudo
  quantidade_solicitada numeric,
  atualizado_em         timestamptz not null default now(),
  unique (convite_id, item_id)
);

alter table public.compras_cotacoes drop constraint if exists compras_cotacoes_vencedor_fk;
alter table public.compras_cotacoes add constraint compras_cotacoes_vencedor_fk
  foreign key (vencedor_convite_id) references public.compras_cotacao_convites(id) on delete set null;
alter table public.compras_cotacao_itens drop constraint if exists compras_cot_itens_vencedor_fk;
alter table public.compras_cotacao_itens add constraint compras_cot_itens_vencedor_fk
  foreign key (vencedor_convite_id) references public.compras_cotacao_convites(id) on delete set null;

-- =====================================================================================================
-- Pedido de compra e alçadas
-- =====================================================================================================
create table if not exists public.compras_config (
  id                     integer primary key default 1 check (id = 1),
  aprovadores_distintos  boolean not null default true,   -- quem cria não aprova; uma pessoa aprova um nível só
  atualizado_em          timestamptz not null default now()
);
insert into public.compras_config (id) values (1) on conflict (id) do nothing;

create table if not exists public.compras_alcadas (
  nivel         integer primary key check (nivel between 1 and 20),
  nome          text    not null,            -- cargo/papel do nível (ex.: Coordenador de compras)
  valor_minimo  numeric not null default 0 check (valor_minimo >= 0),  -- entra quando o pedido passa deste valor (0 = sempre)
  regra         text    not null default 'um' check (regra in ('um','todos')),
  ativo         boolean not null default true
);
create table if not exists public.compras_alcada_aprovadores (
  nivel         integer not null references public.compras_alcadas(nivel) on delete cascade,
  usuario_id    uuid    not null,
  usuario_nome  text,
  primary key (nivel, usuario_id)
);
-- cadeia sugerida (só na primeira vez): três níveis sempre e mais dois por valor; os valores são exemplos
insert into public.compras_alcadas (nivel, nome, valor_minimo, regra)
select * from (values (1,'Coordenador de compras',0,'um'),(2,'Gestor do centro de custo',0,'um'),(3,'Gerente de suprimentos',0,'um'),
                      (4,'Diretoria',50000,'um'),(5,'Diretoria financeira',200000,'um')) v(n,nm,vm,rg)
where not exists (select 1 from public.compras_alcadas);

create table if not exists public.compras_pedidos (
  id                  bigint generated always as identity primary key,
  origem              text        not null default 'cotacao' check (origem in ('cotacao','direta')),
  cotacao_id          bigint      references public.compras_cotacoes(id),
  convite_id          bigint      references public.compras_cotacao_convites(id),
  fornecedor_id       bigint      not null references public.compras_fornecedores(id),
  fornecedor_nome     text,
  fornecedor_cnpj     text,
  fornecedor_telefone text,
  fornecedor_email    text,
  regime_tributario   text,
  obra_id             text        not null,
  obra_nome           text,
  empresa_faturada    text,
  local_entrega       text,
  condicao_pagamento  text,
  prazo_entrega       text,
  validade_proposta   date,
  frete               numeric     not null default 0 check (frete >= 0),
  valor_itens         numeric     not null default 0,
  valor_total         numeric     not null default 0,
  observacao          text,
  justificativa       text,       -- compra direta, ou vencedor que não foi o menor preço
  status              text        not null default 'rascunho'
                        check (status in ('rascunho','em_aprovacao','aprovado','reprovado','cancelado')),
  ciclo               integer     not null default 0,     -- cada envio para aprovação abre um ciclo novo
  niveis              integer[]   not null default '{}',  -- níveis exigidos no ciclo atual
  nivel_atual         integer,
  enviado_em          timestamptz,
  aprovado_em         timestamptz,
  motivo              text,       -- reprovação ou cancelamento
  criado_por          uuid        default auth.uid(),
  criado_por_nome     text,
  criado_em           timestamptz not null default now(),
  atualizado_em       timestamptz not null default now()
);
create index if not exists compras_pedidos_status_idx on public.compras_pedidos (status);

create table if not exists public.compras_pedido_itens (
  id                  bigint generated always as identity primary key,
  pedido_id           bigint      not null references public.compras_pedidos(id) on delete cascade,
  sc_item_id          bigint      references public.compras_solicitacao_itens(id),
  cotacao_item_id     bigint      references public.compras_cotacao_itens(id),
  code                text,
  descricao           text,
  unidade             text,
  marca               text,
  quantidade          numeric     not null check (quantidade > 0),
  valor_unitario      numeric     not null check (valor_unitario >= 0),
  aliq_cbs            numeric,
  aliq_ibs            numeric,
  valor_total         numeric     not null default 0,
  quantidade_recebida numeric     not null default 0
);
create index if not exists compras_pedido_itens_pc_idx on public.compras_pedido_itens (pedido_id);

create table if not exists public.compras_pedido_aprovacoes (
  id            bigint generated always as identity primary key,
  pedido_id     bigint      not null references public.compras_pedidos(id) on delete cascade,
  ciclo         integer     not null,
  nivel         integer     not null,
  usuario_id    uuid        not null default auth.uid(),
  usuario_nome  text,
  decisao       text        not null check (decisao in ('aprovado','reprovado')),
  motivo        text,
  criado_em     timestamptz not null default now(),
  unique (pedido_id, ciclo, nivel, usuario_id)
);

alter table public.compras_eventos add column if not exists cotacao_id bigint references public.compras_cotacoes(id) on delete cascade;
alter table public.compras_eventos add column if not exists pedido_id  bigint references public.compras_pedidos(id) on delete cascade;
create index if not exists compras_eventos_cot_idx on public.compras_eventos (cotacao_id);
create index if not exists compras_eventos_pc_idx on public.compras_eventos (pedido_id);

-- =====================================================================================================
-- RLS
-- =====================================================================================================
do $$
declare t text;
begin
  foreach t in array array['compras_fornecedores','compras_cotacoes','compras_cotacao_itens','compras_cotacao_item_scs',
                           'compras_cotacao_convites','compras_cotacao_respostas','compras_config','compras_alcadas',
                           'compras_alcada_aprovadores','compras_pedidos','compras_pedido_itens','compras_pedido_aprovacoes'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists "compras: leitura" on public.%I', t);
    execute format('create policy "compras: leitura" on public.%I for select to authenticated using (public.compras_acesso() is not null)', t);
  end loop;
  -- cadastros que o administrador grava direto
  foreach t in array array['compras_fornecedores','compras_config','compras_alcadas','compras_alcada_aprovadores'] loop
    execute format('drop policy if exists "compras: configurar" on public.%I', t);
    execute format('create policy "compras: configurar" on public.%I for all to authenticated using (public.compras_acesso() is not null) with check (public.compras_acesso() is not null)', t);
  end loop;
end $$;

-- =====================================================================================================
-- Auxiliares
-- =====================================================================================================
create or replace function public._compras_evento2(p_sc bigint, p_cot bigint, p_pc bigint, p_tipo text, p_desc text, p_nome text)
returns void language sql security definer set search_path = public as $$
  insert into public.compras_eventos (solicitacao_id, cotacao_id, pedido_id, tipo, descricao, usuario_nome)
  values (p_sc, p_cot, p_pc, p_tipo, p_desc, p_nome);
$$;

-- custo líquido de um preço unitário (mesma regra do mapa do Painel):
--   regular / Simples com IBS/CBS por fora: nota = preço × (1 + t)   crédito = preço × t × a
--   Simples (IBS/CBS dentro do DAS):        nota = preço             crédito = preço × t × a
--   sem regime informado: sem crédito (custo = preço)
create or replace function public._compras_custo_liq(p_valor numeric, p_cbs numeric, p_ibs numeric, p_regime text, p_aprov_pct numeric)
returns numeric language sql immutable as $$
  select case when p_valor is null then null
              when p_regime is null then p_valor
              else (case when p_regime in ('regular','simples_por_fora') then p_valor * (1 + (coalesce(p_cbs,0)+coalesce(p_ibs,0))/100) else p_valor end)
                   - p_valor * (coalesce(p_cbs,0)+coalesce(p_ibs,0))/100 * coalesce(p_aprov_pct,100)/100
         end;
$$;

create or replace function public._compras_brl(p numeric) returns text language sql immutable as $$
  select 'R$ ' || translate(to_char(coalesce(p,0), 'FM999,999,999,990.00'), ',.', '.,');
$$;

create or replace function public._compras_termo_versao() returns text language sql immutable as $$ select 'v1-2026-12'::text $$;
create or replace function public._compras_termo_texto() returns text language sql immutable as $$
  select 'Declaro, em nome da empresa, que os preços, condições de pagamento, prazos de entrega e informações tributárias desta proposta são verdadeiros e me comprometo a mantê-los até a data de validade informada. Se a compra for confirmada dentro desse prazo, o fornecimento seguirá exatamente as condições desta proposta.'::text
$$;

-- grava a proposta de um convite (usada pela página do fornecedor e pelo lançamento manual)
create or replace function public._compras_gravar_proposta(p_conv bigint, p_dados jsonb, p_via text, p_nome text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  c public.compras_cotacao_convites%rowtype; it jsonb; v_item bigint; v_valor numeric; v_disp boolean; v_validade date;
  v_frete numeric; v_qtd int := 0; v_regime text; v_cbs numeric; v_ibs numeric; v_qof numeric; v_qsol numeric;
  v_tn text; v_tc text;
begin
  select * into c from public.compras_cotacao_convites where id = p_conv for update;
  if coalesce((p_dados->>'declinar')::boolean, false) then
    update public.compras_cotacao_convites set status = 'declinou', respondido_em = now(), respondido_via = p_via,
           observacao = left(nullif(btrim(p_dados->>'observacao'), ''), 1000),
           editado_em = case when p_via = 'manual' then now() end, editado_por_nome = case when p_via = 'manual' then p_nome end
     where id = c.id;
    return jsonb_build_object('ok', true, 'declinou', true);
  end if;
  if p_via = 'link' then
    v_tn := left(nullif(btrim(p_dados->>'termo_nome'), ''), 120); v_tc := left(nullif(btrim(p_dados->>'termo_cargo'), ''), 80);
    if not coalesce((p_dados->>'termo_aceito')::boolean, false) or v_tn is null then
      return jsonb_build_object('erro', 'Para enviar a proposta, aceite o termo de responsabilidade e informe o nome de quem responde.'); end if;
  end if;
  begin v_validade := nullif(p_dados->>'validade_proposta', '')::date; exception when others then v_validade := null; end;
  if nullif(btrim(p_dados->>'prazo_entrega'), '') is null then return jsonb_build_object('erro', 'Informe o prazo de entrega.'); end if;
  if nullif(btrim(p_dados->>'condicao_pagamento'), '') is null then return jsonb_build_object('erro', 'Informe a condição de pagamento.'); end if;
  if v_validade is null then return jsonb_build_object('erro', 'Informe a validade da proposta.'); end if;
  if v_validade < current_date then return jsonb_build_object('erro', 'A validade da proposta não pode ser anterior a hoje.'); end if;
  begin v_frete := greatest(coalesce(nullif(p_dados->>'frete_total', '')::numeric, 0), 0);
  exception when others then return jsonb_build_object('erro', 'Valor de frete inválido.'); end;
  v_regime := nullif(btrim(p_dados->>'regime_tributario'), '');
  if v_regime is not null and v_regime not in ('regular','simples','simples_por_fora') then return jsonb_build_object('erro', 'Regime tributário inválido.'); end if;

  -- 1ª passada: valida tudo antes de gravar
  for it in select * from jsonb_array_elements(coalesce(p_dados->'itens', '[]'::jsonb)) loop
    begin
      v_valor := nullif(it->>'valor_unitario', '')::numeric; v_cbs := nullif(it->>'aliq_cbs', '')::numeric;
      v_ibs := nullif(it->>'aliq_ibs', '')::numeric; v_qof := nullif(it->>'quantidade_ofertada', '')::numeric;
    exception when others then return jsonb_build_object('erro', 'Há um número com formato inválido (preço, alíquota ou quantidade).'); end;
    v_disp := coalesce((it->>'disponivel')::boolean, true);
    if v_valor is not null and v_valor < 0 then return jsonb_build_object('erro', 'Preço não pode ser negativo.'); end if;
    if (v_cbs is not null and (v_cbs < 0 or v_cbs > 100)) or (v_ibs is not null and (v_ibs < 0 or v_ibs > 100)) then
      return jsonb_build_object('erro', 'As alíquotas de IBS e CBS devem ficar entre 0% e 100%.'); end if;
    if v_disp and v_qof is not null and v_qof <= 0 then
      return jsonb_build_object('erro', 'A quantidade disponível deve ser maior que zero (ou marque "Não forneço este item").'); end if;
    if v_disp and v_valor is not null and exists (select 1 from public.compras_cotacao_itens where id = nullif(it->>'id','')::bigint and cotacao_id = c.cotacao_id) then
      v_qtd := v_qtd + 1; end if;
  end loop;
  if v_qtd = 0 then return jsonb_build_object('erro', 'Informe o preço de pelo menos um item (ou use "Não vou cotar").'); end if;

  for it in select * from jsonb_array_elements(coalesce(p_dados->'itens', '[]'::jsonb)) loop
    v_item := nullif(it->>'id', '')::bigint;
    select quantidade into v_qsol from public.compras_cotacao_itens where id = v_item and cotacao_id = c.cotacao_id;
    if not found then continue; end if;
    v_disp := coalesce((it->>'disponivel')::boolean, true);
    v_valor := nullif(it->>'valor_unitario', '')::numeric; v_cbs := nullif(it->>'aliq_cbs', '')::numeric;
    v_ibs := nullif(it->>'aliq_ibs', '')::numeric; v_qof := nullif(it->>'quantidade_ofertada', '')::numeric;
    if not v_disp then v_valor := null; v_cbs := null; v_ibs := null; v_qof := null; end if;
    if v_qof is not null and v_qof = v_qsol then v_qof := null; end if;
    insert into public.compras_cotacao_respostas (convite_id, item_id, valor_unitario, aliq_cbs, aliq_ibs, marca, observacao, disponivel,
                                                  quantidade_ofertada, quantidade_solicitada, atualizado_em)
    values (c.id, v_item, v_valor, v_cbs, v_ibs, left(nullif(btrim(it->>'marca'), ''), 200), left(nullif(btrim(it->>'observacao'), ''), 500),
            v_disp, v_qof, v_qsol, now())
    on conflict (convite_id, item_id) do update
      set valor_unitario = excluded.valor_unitario, aliq_cbs = excluded.aliq_cbs, aliq_ibs = excluded.aliq_ibs, marca = excluded.marca,
          observacao = excluded.observacao, disponivel = excluded.disponivel, quantidade_ofertada = excluded.quantidade_ofertada,
          quantidade_solicitada = excluded.quantidade_solicitada, atualizado_em = now();
  end loop;

  update public.compras_cotacao_convites
     set status = 'respondido', respondido_em = coalesce(case when p_via = 'manual' then respondido_em end, now()), respondido_via = p_via,
         condicao_pagamento = left(nullif(btrim(p_dados->>'condicao_pagamento'), ''), 300),
         prazo_entrega = left(nullif(btrim(p_dados->>'prazo_entrega'), ''), 300),
         validade_proposta = v_validade, frete_total = v_frete, regime_tributario = coalesce(v_regime, regime_tributario),
         observacao = left(nullif(btrim(p_dados->>'observacao'), ''), 1000),
         termo_aceito_em = case when p_via = 'link' then now() else termo_aceito_em end,
         termo_nome = case when p_via = 'link' then v_tn else termo_nome end,
         termo_cargo = case when p_via = 'link' then v_tc else termo_cargo end,
         termo_versao = case when p_via = 'link' then public._compras_termo_versao() else termo_versao end,
         termo_texto = case when p_via = 'link' then public._compras_termo_texto() else termo_texto end,
         editado_em = case when p_via = 'manual' then now() else editado_em end,
         editado_por_nome = case when p_via = 'manual' then p_nome else editado_por_nome end
   where id = c.id;
  return jsonb_build_object('ok', true, 'itens_cotados', v_qtd);
end $$;

-- =====================================================================================================
-- Página do fornecedor (sem login, pelo token do convite)
-- =====================================================================================================
create or replace function public.compras_portal_obter(p_token uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.compras_cotacao_convites%rowtype; p public.compras_cotacoes%rowtype; f public.compras_fornecedores%rowtype;
begin
  select * into c from public.compras_cotacao_convites where token = p_token;
  if not found then return jsonb_build_object('erro', 'Convite não encontrado. Confira o link recebido.'); end if;
  select * into p from public.compras_cotacoes where id = c.cotacao_id;
  if p.status = 'rascunho' then return jsonb_build_object('erro', 'Esta cotação ainda não foi aberta. Aguarde o contato do comprador.'); end if;
  select * into f from public.compras_fornecedores where id = c.fornecedor_id;
  return jsonb_build_object(
    'processo', jsonb_build_object('numero', p.id, 'titulo', p.titulo, 'empresa', p.empresa_solicitante, 'localidade', p.localidade_entrega,
      'prazo', p.prazo_resposta, 'observacao', p.observacao, 'status', p.status,
      'comprador_nome', p.comprador_nome, 'comprador_telefone', p.comprador_telefone,
      'aberto', p.status = 'em_cotacao' and (p.prazo_resposta is null or now() <= p.prazo_resposta)),
    'fornecedor', jsonb_build_object('nome', f.nome, 'regime_ibs_cbs', f.regime_ibs_cbs,
      'aliq_cbs_padrao', f.aliq_cbs_padrao, 'aliq_ibs_padrao', f.aliq_ibs_padrao),
    'convite', jsonb_build_object('status', c.status, 'respondido_em', c.respondido_em,
      'condicao_pagamento', c.condicao_pagamento, 'prazo_entrega', c.prazo_entrega, 'validade_proposta', c.validade_proposta,
      'frete_total', c.frete_total, 'observacao', c.observacao, 'regime_tributario', c.regime_tributario,
      'termo_aceito_em', c.termo_aceito_em, 'termo_nome', c.termo_nome, 'termo_cargo', c.termo_cargo),
    'termo', jsonb_build_object('versao', public._compras_termo_versao(), 'texto', public._compras_termo_texto()),
    'itens', coalesce((
      select jsonb_agg(jsonb_build_object('id', i.id, 'insumo', i.insumo, 'detalhe', i.detalhe, 'unidade', i.unidade, 'quantidade', i.quantidade,
               'valor_unitario', r.valor_unitario, 'marca', r.marca, 'aliq_cbs', r.aliq_cbs, 'aliq_ibs', r.aliq_ibs,
               'quantidade_ofertada', r.quantidade_ofertada, 'quantidade_solicitada', r.quantidade_solicitada,
               'observacao', r.observacao, 'disponivel', coalesce(r.disponivel, true)) order by i.ordem, i.id)
        from public.compras_cotacao_itens i
        left join public.compras_cotacao_respostas r on r.item_id = i.id and r.convite_id = c.id
       where i.cotacao_id = p.id), '[]'::jsonb));
end $$;

create or replace function public.compras_portal_responder(p_token uuid, p_dados jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.compras_cotacao_convites%rowtype; p public.compras_cotacoes%rowtype;
begin
  select * into c from public.compras_cotacao_convites where token = p_token for update;
  if not found then return jsonb_build_object('erro', 'Convite não encontrado.'); end if;
  select * into p from public.compras_cotacoes where id = c.cotacao_id;
  if p.status <> 'em_cotacao' or (p.prazo_resposta is not null and now() > p.prazo_resposta) then
    return jsonb_build_object('erro', 'Esta cotação não está mais recebendo propostas.'); end if;
  return public._compras_gravar_proposta(c.id, p_dados, 'link', null);
end $$;

-- =====================================================================================================
-- Cotação: comprador
-- =====================================================================================================
-- p: { titulo, empresa_solicitante, localidade_entrega, prazo_resposta (timestamptz), criterio, credito_ibs_cbs_pct,
--      observacao, comprador_telefone, sc_itens: [ids de itens aprovados na mesa] }
create or replace function public.compras_cot_criar(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_id bigint; v_ids bigint[]; v_n int; g record; v_item bigint; v_ord int := 0; v_prazo timestamptz;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if nullif(btrim(p->>'titulo'),'') is null then raise exception 'Informe o título da cotação.' using errcode = 'P0001'; end if;
  select array_agg(x::bigint) into v_ids from jsonb_array_elements_text(coalesce(p->'sc_itens','[]'::jsonb)) x;
  if v_ids is null then raise exception 'Escolha os itens da mesa de compras.' using errcode = 'P0001'; end if;
  perform 1 from public.compras_solicitacao_itens where id = any(v_ids) for update;
  select count(*) into v_n from public.compras_solicitacao_itens where id = any(v_ids) and status = 'aprovado';
  if v_n <> cardinality(v_ids) then raise exception 'Algum item escolhido não está mais na mesa de compras. Atualize a tela.' using errcode = 'P0001'; end if;
  begin v_prazo := nullif(p->>'prazo_resposta','')::timestamptz; exception when others then raise exception 'Prazo de resposta inválido.' using errcode = 'P0001'; end;
  if v_prazo is not null and v_prazo < now() then raise exception 'O prazo de resposta já passou.' using errcode = 'P0001'; end if;

  insert into public.compras_cotacoes (titulo, empresa_solicitante, localidade_entrega, comprador_nome, comprador_telefone, prazo_resposta,
                                       criterio, credito_ibs_cbs_pct, observacao, criado_por_nome)
  values (btrim(p->>'titulo'), nullif(btrim(p->>'empresa_solicitante'),''), nullif(btrim(p->>'localidade_entrega'),''), v_nome,
          nullif(regexp_replace(coalesce(p->>'comprador_telefone',''),'\D','','g'),''), v_prazo,
          coalesce(nullif(p->>'criterio',''),'item'), coalesce(nullif(p->>'credito_ibs_cbs_pct','')::numeric, 100),
          nullif(btrim(p->>'observacao'),''), v_nome)
  returning id into v_id;

  -- o mesmo produto (código + unidade) de várias solicitações vira um item só
  for g in select i.code, coalesce(i.unidade,'') un, min(i.descricao) descr,
                  sum(coalesce(i.quantidade_aprovada, i.quantidade)) qtd,
                  string_agg(distinct nullif(btrim(i.observacao),''), ' · ') obs,
                  string_agg(distinct coalesce(s.obra_nome, i.obra_id), ', ') obras,
                  array_agg(i.id order by i.id) ids
             from public.compras_solicitacao_itens i join public.compras_solicitacoes s on s.id = i.solicitacao_id
            where i.id = any(v_ids) group by i.code, coalesce(i.unidade,'') order by min(i.descricao) loop
    v_ord := v_ord + 1;
    insert into public.compras_cotacao_itens (cotacao_id, ordem, code, insumo, detalhe, unidade, quantidade, obras)
    values (v_id, v_ord, g.code, coalesce(g.descr, g.code), g.obs, nullif(g.un,''), g.qtd, g.obras) returning id into v_item;
    insert into public.compras_cotacao_item_scs (cotacao_item_id, sc_item_id, quantidade)
    select v_item, i.id, coalesce(i.quantidade_aprovada, i.quantidade) from public.compras_solicitacao_itens i where i.id = any(g.ids);
  end loop;
  update public.compras_solicitacao_itens set status = 'em_cotacao', atualizado_em = now() where id = any(v_ids);
  perform public._compras_evento2(s, v_id, null, 'em_cotacao', 'Itens em cotação na COT-' || lpad(v_id::text, 4, '0'), v_nome)
     from (select distinct solicitacao_id s from public.compras_solicitacao_itens where id = any(v_ids)) x;
  perform public._compras_evento2(null, v_id, null, 'criada', 'Cotação criada com ' || v_ord || ' item(ns)', v_nome);
  return jsonb_build_object('id', v_id, 'itens', v_ord);
end $$;

-- itens da cotação voltam para a mesa (cancelamento, ou tirar um item enquanto rascunho)
create or replace function public._compras_cot_devolver_itens(p_cot_itens bigint[], p_nome text, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare r record;
begin
  update public.compras_solicitacao_itens i set status = 'aprovado', atualizado_em = now()
    from public.compras_cotacao_item_scs l
   where l.cotacao_item_id = any(p_cot_itens) and l.sc_item_id = i.id and i.status = 'em_cotacao';
  for r in select distinct i.solicitacao_id s from public.compras_cotacao_item_scs l join public.compras_solicitacao_itens i on i.id = l.sc_item_id
            where l.cotacao_item_id = any(p_cot_itens) loop
    perform public._compras_evento2(r.s, null, null, 'volta_mesa', p_motivo, p_nome);
  end loop;
end $$;

create or replace function public.compras_cot_remover_item(p_item bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_cot bigint; v_st text;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select c.id, c.status into v_cot, v_st from public.compras_cotacao_itens i join public.compras_cotacoes c on c.id = i.cotacao_id where i.id = p_item for update of c;
  if not found then raise exception 'Item não encontrado.' using errcode = 'P0001'; end if;
  if v_st <> 'rascunho' then raise exception 'Só dá para tirar item de uma cotação em rascunho.' using errcode = 'P0001'; end if;
  perform public._compras_cot_devolver_itens(array[p_item], v_nome, 'Item retirado da COT-' || lpad(v_cot::text,4,'0') || ', voltou para a mesa');
  delete from public.compras_cotacao_itens where id = p_item;
end $$;

create or replace function public.compras_cot_convidar(p_cot bigint, p_fornecedores bigint[])
returns integer language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_st text; v_n int;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select status into v_st from public.compras_cotacoes where id = p_cot for update;
  if v_st not in ('rascunho','em_cotacao') then raise exception 'A cotação não aceita mais convites.' using errcode = 'P0001'; end if;
  insert into public.compras_cotacao_convites (cotacao_id, fornecedor_id, regime_tributario)
  select p_cot, f.id, f.regime_ibs_cbs from public.compras_fornecedores f where f.id = any(p_fornecedores) and f.ativo
  on conflict (cotacao_id, fornecedor_id) do nothing;
  get diagnostics v_n = row_count;
  if v_n > 0 then perform public._compras_evento2(null, p_cot, null, 'convite', v_n || ' fornecedor(es) convidado(s)', v_nome); end if;
  return v_n;
end $$;

create or replace function public.compras_cot_convite_remover(p_conv bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); c record;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select v.status, v.cotacao_id, q.status cst into c from public.compras_cotacao_convites v join public.compras_cotacoes q on q.id = v.cotacao_id where v.id = p_conv;
  if not found then raise exception 'Convite não encontrado.' using errcode = 'P0001'; end if;
  if c.status = 'respondido' then raise exception 'O fornecedor já respondeu: o convite não pode ser retirado.' using errcode = 'P0001'; end if;
  if c.cst in ('concluida','cancelada') then raise exception 'Cotação encerrada.' using errcode = 'P0001'; end if;
  delete from public.compras_cotacao_convites where id = p_conv;
end $$;

create or replace function public.compras_cot_marcar_enviado(p_conv bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.compras_acesso() is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  update public.compras_cotacao_convites set status = 'enviado', enviado_em = now() where id = p_conv and status = 'pendente';
end $$;

-- abrir (rascunho → em_cotacao), encerrar recebimento (→ em_analise), reabrir (em_analise → em_cotacao) e cancelar
create or replace function public.compras_cot_status(p_cot bigint, p_acao text, p_motivo text)
returns text language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); c public.compras_cotacoes%rowtype; v_novo text; v_itens bigint[];
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into c from public.compras_cotacoes where id = p_cot for update;
  if not found then raise exception 'Cotação não encontrada.' using errcode = 'P0001'; end if;
  if p_acao = 'abrir' then
    if c.status <> 'rascunho' then raise exception 'A cotação já foi aberta.' using errcode = 'P0001'; end if;
    if not exists (select 1 from public.compras_cotacao_itens where cotacao_id = p_cot) then raise exception 'A cotação não tem itens.' using errcode = 'P0001'; end if;
    if not exists (select 1 from public.compras_cotacao_convites where cotacao_id = p_cot) then raise exception 'Convide pelo menos um fornecedor.' using errcode = 'P0001'; end if;
    v_novo := 'em_cotacao';
  elsif p_acao = 'encerrar' then
    if c.status <> 'em_cotacao' then raise exception 'A cotação não está recebendo propostas.' using errcode = 'P0001'; end if;
    v_novo := 'em_analise';
  elsif p_acao = 'reabrir' then
    if c.status not in ('em_analise','concluida') or c.pedidos_gerados_em is not null then
      raise exception 'Só dá para reabrir uma cotação em análise, ou concluída e ainda sem pedidos.' using errcode = 'P0001'; end if;
    v_novo := 'em_cotacao';
    update public.compras_cotacoes set concluido_em = null, concluido_por_nome = null where id = p_cot;
  elsif p_acao = 'cancelar' then
    if c.status = 'cancelada' or c.pedidos_gerados_em is not null then raise exception 'Esta cotação não pode ser cancelada.' using errcode = 'P0001'; end if;
    if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo do cancelamento.' using errcode = 'P0001'; end if;
    select array_agg(id) into v_itens from public.compras_cotacao_itens where cotacao_id = p_cot;
    if v_itens is not null then
      perform public._compras_cot_devolver_itens(v_itens, v_nome, 'COT-' || lpad(p_cot::text,4,'0') || ' cancelada: itens voltaram para a mesa');
    end if;
    update public.compras_cotacoes set motivo_cancelamento = btrim(p_motivo) where id = p_cot;
    v_novo := 'cancelada';
  else raise exception 'Ação inválida.' using errcode = 'P0001';
  end if;
  update public.compras_cotacoes set status = v_novo where id = p_cot;
  perform public._compras_evento2(null, p_cot, null, p_acao,
    case p_acao when 'abrir' then 'Aberta para propostas' when 'encerrar' then 'Recebimento de propostas encerrado'
                when 'reabrir' then 'Reaberta para propostas' else 'Cancelada: ' || btrim(p_motivo) end, v_nome);
  return v_novo;
end $$;

create or replace function public.compras_cot_resposta_manual(p_conv bigint, p_dados jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_st text; r jsonb;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select q.status into v_st from public.compras_cotacao_convites v join public.compras_cotacoes q on q.id = v.cotacao_id where v.id = p_conv;
  if not found then raise exception 'Convite não encontrado.' using errcode = 'P0001'; end if;
  if v_st not in ('em_cotacao','em_analise') then raise exception 'A cotação precisa estar aberta ou em análise para lançar proposta.' using errcode = 'P0001'; end if;
  r := public._compras_gravar_proposta(p_conv, p_dados, 'manual', v_nome);
  if r ? 'erro' then raise exception '%', r->>'erro' using errcode = 'P0001'; end if;
  return r;
end $$;

-- Conclusão: p_vencedores [{ item_id, convite_id, justificativa }] (critério por item) ou p_global (critério global).
-- O vencedor precisa ter preço no item; se não for o menor custo líquido, a justificativa é obrigatória.
create or replace function public.compras_cot_concluir(p_cot bigint, p_vencedores jsonb, p_global bigint, p_justificativa text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_acesso(); c public.compras_cotacoes%rowtype; i record; v_conv bigint; v_just text;
  v_custo numeric; v_min numeric; v_com int := 0; v_sem int := 0; v_total_g numeric; v_min_g numeric; v_cot_g int; v_n int;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into c from public.compras_cotacoes where id = p_cot for update;
  if not found then raise exception 'Cotação não encontrada.' using errcode = 'P0001'; end if;
  if c.status not in ('em_cotacao','em_analise') then raise exception 'A cotação precisa estar aberta ou em análise.' using errcode = 'P0001'; end if;
  select count(*) into v_n from public.compras_cotacao_itens where cotacao_id = p_cot;

  if c.criterio = 'global' then
    if p_global is null then raise exception 'Indique o fornecedor vencedor.' using errcode = 'P0001'; end if;
    -- custo total líquido de cada fornecedor que respondeu (itens cotados + frete)
    select sum(public._compras_custo_liq(r.valor_unitario, r.aliq_cbs, r.aliq_ibs, v.regime_tributario, c.credito_ibs_cbs_pct) * it.quantidade) + max(v.frete_total),
           count(*)
      into v_total_g, v_cot_g
      from public.compras_cotacao_convites v join public.compras_cotacao_respostas r on r.convite_id = v.id
      join public.compras_cotacao_itens it on it.id = r.item_id
     where v.id = p_global and v.cotacao_id = p_cot and v.status = 'respondido' and r.disponivel and r.valor_unitario is not null;
    if coalesce(v_cot_g,0) = 0 then raise exception 'O fornecedor indicado não cotou nenhum item.' using errcode = 'P0001'; end if;
    select min(t) into v_min_g from (
      select sum(public._compras_custo_liq(r.valor_unitario, r.aliq_cbs, r.aliq_ibs, v.regime_tributario, c.credito_ibs_cbs_pct) * it.quantidade) + max(v.frete_total) t, count(*) n
        from public.compras_cotacao_convites v join public.compras_cotacao_respostas r on r.convite_id = v.id
        join public.compras_cotacao_itens it on it.id = r.item_id
       where v.cotacao_id = p_cot and v.status = 'respondido' and r.disponivel and r.valor_unitario is not null
       group by v.id) x where n = v_n;
    if (v_cot_g < v_n or (v_min_g is not null and v_total_g > v_min_g + 0.005)) and nullif(btrim(p_justificativa),'') is null then
      raise exception 'Justifique a escolha: o fornecedor indicado não é o menor custo global ou não cotou todos os itens.' using errcode = 'P0001'; end if;
    update public.compras_cotacao_itens it set vencedor_convite_id =
      case when exists (select 1 from public.compras_cotacao_respostas r where r.item_id = it.id and r.convite_id = p_global and r.disponivel and r.valor_unitario is not null)
           then p_global end, justificativa = null
     where it.cotacao_id = p_cot;
    select count(*) filter (where vencedor_convite_id is not null), count(*) filter (where vencedor_convite_id is null)
      into v_com, v_sem from public.compras_cotacao_itens where cotacao_id = p_cot;
    update public.compras_cotacoes set vencedor_convite_id = p_global, justificativa = nullif(btrim(p_justificativa),'') where id = p_cot;
  else
    for i in select * from public.compras_cotacao_itens where cotacao_id = p_cot loop
      select (x->>'convite_id')::bigint, nullif(btrim(x->>'justificativa'),'') into v_conv, v_just
        from jsonb_array_elements(coalesce(p_vencedores,'[]'::jsonb)) x where (x->>'item_id')::bigint = i.id limit 1;
      if v_conv is null then
        update public.compras_cotacao_itens set vencedor_convite_id = null, justificativa = null where id = i.id; v_sem := v_sem + 1; continue;
      end if;
      select public._compras_custo_liq(r.valor_unitario, r.aliq_cbs, r.aliq_ibs, v.regime_tributario, c.credito_ibs_cbs_pct) into v_custo
        from public.compras_cotacao_respostas r join public.compras_cotacao_convites v on v.id = r.convite_id
       where r.item_id = i.id and r.convite_id = v_conv and v.cotacao_id = p_cot and v.status = 'respondido' and r.disponivel and r.valor_unitario is not null;
      if v_custo is null then raise exception 'O vencedor indicado para % não cotou o item.', i.insumo using errcode = 'P0001'; end if;
      select min(public._compras_custo_liq(r.valor_unitario, r.aliq_cbs, r.aliq_ibs, v.regime_tributario, c.credito_ibs_cbs_pct)) into v_min
        from public.compras_cotacao_respostas r join public.compras_cotacao_convites v on v.id = r.convite_id
       where r.item_id = i.id and v.cotacao_id = p_cot and v.status = 'respondido' and r.disponivel and r.valor_unitario is not null;
      v_just := coalesce(v_just, nullif(btrim(p_justificativa),''));
      if v_custo > v_min + 0.005 and v_just is null then
        raise exception 'Justifique a escolha em %: o vencedor indicado não é o menor custo líquido.', i.insumo using errcode = 'P0001'; end if;
      update public.compras_cotacao_itens set vencedor_convite_id = v_conv, justificativa = v_just where id = i.id;
      v_com := v_com + 1;
    end loop;
    update public.compras_cotacoes set justificativa = nullif(btrim(p_justificativa),''), vencedor_convite_id = null where id = p_cot;
  end if;
  if v_com = 0 then raise exception 'Nenhum item tem vencedor.' using errcode = 'P0001'; end if;
  update public.compras_cotacoes set status = 'concluida', concluido_em = now(), concluido_por_nome = v_nome where id = p_cot;
  perform public._compras_evento2(null, p_cot, null, 'concluida', 'Vencedor indicado em ' || v_com || ' item(ns)' ||
    case when v_sem > 0 then ', ' || v_sem || ' sem vencedor' else '' end, v_nome);
  return jsonb_build_object('com_vencedor', v_com, 'sem_vencedor', v_sem);
end $$;

-- =====================================================================================================
-- Pedido de compra
-- =====================================================================================================
create or replace function public._compras_pc_totalizar(p_pc bigint)
returns void language sql security definer set search_path = public as $$
  update public.compras_pedidos p set valor_itens = coalesce(x.v,0), valor_total = coalesce(x.v,0) + p.frete, atualizado_em = now()
    from (select sum(valor_total) v from public.compras_pedido_itens where pedido_id = p_pc) x where p.id = p_pc;
$$;

-- Gera os pedidos de uma cotação concluída: um por fornecedor vencedor e por obra. O que não foi ofertado
-- (ou foi ofertado a menos) volta para a mesa de compras, separando o saldo num item novo da solicitação.
create or replace function public.compras_pc_gerar(p_cot bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_acesso(); c public.compras_cotacoes%rowtype; it record; l record; v_resp record; v_conv public.compras_cotacao_convites%rowtype;
  f public.compras_fornecedores%rowtype; v_disp numeric; v_aloc numeric; v_sc public.compras_solicitacao_itens%rowtype; v_qsc numeric;
  v_pc bigint; v_pcs bigint[] := '{}'; v_volta int := 0; v_soma numeric; rr record;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into c from public.compras_cotacoes where id = p_cot for update;
  if not found then raise exception 'Cotação não encontrada.' using errcode = 'P0001'; end if;
  if c.status <> 'concluida' then raise exception 'Conclua a cotação (indique o vencedor) antes de gerar os pedidos.' using errcode = 'P0001'; end if;
  if c.pedidos_gerados_em is not null then raise exception 'Os pedidos desta cotação já foram gerados.' using errcode = 'P0001'; end if;

  create temp table if not exists _pc_map (convite_id bigint, obra_id text, pedido_id bigint) on commit drop;
  delete from _pc_map where true;

  for it in select * from public.compras_cotacao_itens where cotacao_id = p_cot order by ordem loop
    v_disp := 0;
    if it.vencedor_convite_id is not null then
      select r.* into v_resp from public.compras_cotacao_respostas r where r.item_id = it.id and r.convite_id = it.vencedor_convite_id;
      v_disp := coalesce(v_resp.quantidade_ofertada, it.quantidade);
      select * into v_conv from public.compras_cotacao_convites where id = it.vencedor_convite_id;
      select * into f from public.compras_fornecedores where id = v_conv.fornecedor_id;
    end if;
    for l in select * from public.compras_cotacao_item_scs where cotacao_item_id = it.id order by sc_item_id loop
      select * into v_sc from public.compras_solicitacao_itens where id = l.sc_item_id for update;
      if v_sc.status <> 'em_cotacao' then continue; end if;
      v_qsc := coalesce(v_sc.quantidade_aprovada, v_sc.quantidade);
      v_aloc := least(v_disp, v_qsc); v_disp := v_disp - v_aloc;
      if v_aloc <= 0 then
        update public.compras_solicitacao_itens set status = 'aprovado', atualizado_em = now() where id = v_sc.id;
        v_volta := v_volta + 1; continue;
      end if;
      -- pedido do fornecedor nesta obra
      select pedido_id into v_pc from _pc_map where convite_id = v_conv.id and obra_id = v_sc.obra_id;
      if v_pc is null then
        insert into public.compras_pedidos (origem, cotacao_id, convite_id, fornecedor_id, fornecedor_nome, fornecedor_cnpj, fornecedor_telefone,
               fornecedor_email, regime_tributario, obra_id, obra_nome, empresa_faturada, local_entrega, condicao_pagamento, prazo_entrega,
               validade_proposta, justificativa, criado_por_nome)
        select 'cotacao', p_cot, v_conv.id, f.id, f.nome, f.cnpj, f.telefone, f.email, v_conv.regime_tributario, v_sc.obra_id, s.obra_nome,
               c.empresa_solicitante, coalesce(s.obra_nome, v_sc.obra_id), v_conv.condicao_pagamento, v_conv.prazo_entrega, v_conv.validade_proposta,
               coalesce(c.justificativa, it.justificativa), v_nome
          from public.compras_solicitacoes s where s.id = v_sc.solicitacao_id
        returning id into v_pc;
        insert into _pc_map values (v_conv.id, v_sc.obra_id, v_pc);
        v_pcs := v_pcs || v_pc;
      elsif it.justificativa is not null then
        update public.compras_pedidos set justificativa = coalesce(justificativa || ' · ', '') || it.justificativa where id = v_pc;
      end if;
      insert into public.compras_pedido_itens (pedido_id, sc_item_id, cotacao_item_id, code, descricao, unidade, marca, quantidade,
             valor_unitario, aliq_cbs, aliq_ibs, valor_total)
      values (v_pc, v_sc.id, it.id, v_sc.code, v_sc.descricao, v_sc.unidade, v_resp.marca, v_aloc, v_resp.valor_unitario,
              v_resp.aliq_cbs, v_resp.aliq_ibs, round(v_aloc * v_resp.valor_unitario, 2));
      if v_aloc < v_qsc then
        -- saldo não ofertado volta para a mesa como um item novo da mesma solicitação
        insert into public.compras_solicitacao_itens (solicitacao_id, obra_id, ordem, code, descricao, unidade, grupo, quantidade, quantidade_aprovada,
               valor_unit_estimado, observacao, origem_tipo, origem_id, origem_ref, status, motivo, comprador_id, comprador_nome, distribuido_em,
               distribuido_auto, aprovado_em)
        values (v_sc.solicitacao_id, v_sc.obra_id, v_sc.ordem, v_sc.code, v_sc.descricao, v_sc.unidade, v_sc.grupo, v_qsc - v_aloc, v_qsc - v_aloc,
               v_sc.valor_unit_estimado, v_sc.observacao, null, null, btrim(coalesce(v_sc.origem_ref,'') || ' (saldo)'), 'aprovado',
               'Saldo não ofertado na COT-' || lpad(p_cot::text,4,'0'), v_sc.comprador_id, v_sc.comprador_nome, v_sc.distribuido_em,
               v_sc.distribuido_auto, v_sc.aprovado_em);
        v_volta := v_volta + 1;
      end if;
      update public.compras_solicitacao_itens set status = 'em_pedido', quantidade_aprovada = v_aloc, atualizado_em = now() where id = v_sc.id;
    end loop;
  end loop;

  -- frete do fornecedor dividido entre os pedidos dele, na proporção do valor
  for rr in select m.convite_id, v.frete_total from (select distinct convite_id from _pc_map) m join public.compras_cotacao_convites v on v.id = m.convite_id loop
    select sum(i.valor_total) into v_soma from public.compras_pedido_itens i join _pc_map m on m.pedido_id = i.pedido_id where m.convite_id = rr.convite_id;
    update public.compras_pedidos p set frete = case when coalesce(v_soma,0) > 0 then round(rr.frete_total * x.v / v_soma, 2) else 0 end
      from (select pedido_id, sum(valor_total) v from public.compras_pedido_itens group by pedido_id) x, _pc_map m
     where x.pedido_id = p.id and m.pedido_id = p.id and m.convite_id = rr.convite_id;
  end loop;
  perform public._compras_pc_totalizar(x) from unnest(v_pcs) x;

  update public.compras_cotacoes set pedidos_gerados_em = now() where id = p_cot;
  perform public._compras_evento2(null, p_cot, null, 'pedidos', cardinality(v_pcs) || ' pedido(s) gerado(s)' ||
    case when v_volta > 0 then '; ' || v_volta || ' item(ns) ou saldo(s) voltaram para a mesa' else '' end, v_nome);
  perform public._compras_evento2(null, p_cot, x, 'gerado', 'Pedido gerado pela COT-' || lpad(p_cot::text,4,'0'), v_nome) from unnest(v_pcs) x;
  for rr in select distinct i.solicitacao_id s from public.compras_pedido_itens pi join public.compras_solicitacao_itens i on i.id = pi.sc_item_id
            where pi.pedido_id = any(v_pcs) loop
    perform public._compras_evento2(rr.s, p_cot, null, 'em_pedido', 'Itens em pedido de compra (COT-' || lpad(p_cot::text,4,'0') || ')', v_nome);
  end loop;
  return jsonb_build_object('pedidos', to_jsonb(v_pcs), 'voltaram', v_volta);
end $$;

-- Compra direta, sem cotação (justificativa obrigatória). p: { fornecedor_id, justificativa, condicao_pagamento, prazo_entrega,
--   frete, empresa_faturada, local_entrega, observacao, itens: [{ sc_item_id, valor_unitario, marca }] } — itens de uma mesma obra.
create or replace function public.compras_pc_direta(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); f public.compras_fornecedores%rowtype; x jsonb; v_sc public.compras_solicitacao_itens%rowtype;
        v_obra text; v_pc bigint; v_vu numeric; v_q numeric; v_n int := 0; v_frete numeric;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if nullif(btrim(p->>'justificativa'),'') is null then raise exception 'Compra direta exige justificativa.' using errcode = 'P0001'; end if;
  select * into f from public.compras_fornecedores where id = nullif(p->>'fornecedor_id','')::bigint and ativo;
  if not found then raise exception 'Escolha o fornecedor.' using errcode = 'P0001'; end if;
  if coalesce(jsonb_typeof(p->'itens'),'') <> 'array' or jsonb_array_length(p->'itens') = 0 then raise exception 'Escolha os itens.' using errcode = 'P0001'; end if;
  begin v_frete := greatest(coalesce(nullif(p->>'frete','')::numeric,0),0); exception when others then raise exception 'Frete inválido.' using errcode = 'P0001'; end;
  for x in select * from jsonb_array_elements(p->'itens') loop
    select * into v_sc from public.compras_solicitacao_itens where id = (x->>'sc_item_id')::bigint for update;
    if not found or v_sc.status <> 'aprovado' then raise exception 'Algum item não está mais na mesa de compras. Atualize a tela.' using errcode = 'P0001'; end if;
    if v_obra is null then v_obra := v_sc.obra_id; elsif v_obra <> v_sc.obra_id then
      raise exception 'Na compra direta, todos os itens precisam ser da mesma obra.' using errcode = 'P0001'; end if;
    begin v_vu := (x->>'valor_unitario')::numeric; exception when others then v_vu := null; end;
    if v_vu is null or v_vu < 0 then raise exception 'Informe o preço de %.', coalesce(v_sc.descricao, v_sc.code) using errcode = 'P0001'; end if;
    if v_pc is null then
      insert into public.compras_pedidos (origem, fornecedor_id, fornecedor_nome, fornecedor_cnpj, fornecedor_telefone, fornecedor_email, regime_tributario,
             obra_id, obra_nome, empresa_faturada, local_entrega, condicao_pagamento, prazo_entrega, frete, observacao, justificativa, criado_por_nome)
      select 'direta', f.id, f.nome, f.cnpj, f.telefone, f.email, f.regime_ibs_cbs, v_sc.obra_id, s.obra_nome,
             nullif(btrim(p->>'empresa_faturada'),''), nullif(btrim(p->>'local_entrega'),''), nullif(btrim(p->>'condicao_pagamento'),''),
             nullif(btrim(p->>'prazo_entrega'),''), v_frete, nullif(btrim(p->>'observacao'),''), btrim(p->>'justificativa'), v_nome
        from public.compras_solicitacoes s where s.id = v_sc.solicitacao_id returning id into v_pc;
    end if;
    v_q := coalesce(v_sc.quantidade_aprovada, v_sc.quantidade);
    insert into public.compras_pedido_itens (pedido_id, sc_item_id, code, descricao, unidade, marca, quantidade, valor_unitario, aliq_cbs, aliq_ibs, valor_total)
    values (v_pc, v_sc.id, v_sc.code, v_sc.descricao, v_sc.unidade, nullif(btrim(x->>'marca'),''), v_q, v_vu, f.aliq_cbs_padrao, f.aliq_ibs_padrao, round(v_q * v_vu, 2));
    update public.compras_solicitacao_itens set status = 'em_pedido', atualizado_em = now() where id = v_sc.id;
    perform public._compras_evento2(v_sc.solicitacao_id, null, null, 'em_pedido', 'Item em compra direta (PC-' || lpad(v_pc::text,5,'0') || ')', v_nome);
    v_n := v_n + 1;
  end loop;
  perform public._compras_pc_totalizar(v_pc);
  perform public._compras_evento2(null, null, v_pc, 'gerado', 'Compra direta com ' || v_n || ' item(ns): ' || btrim(p->>'justificativa'), v_nome);
  return jsonb_build_object('id', v_pc);
end $$;

-- Alterar o cabeçalho de um pedido em rascunho ou reprovado.
create or replace function public.compras_pc_salvar(p jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_id bigint := (p->>'id')::bigint; v_st text; v_frete numeric;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select status into v_st from public.compras_pedidos where id = v_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if v_st not in ('rascunho','reprovado') then raise exception 'Só dá para alterar pedido em rascunho ou reprovado.' using errcode = 'P0001'; end if;
  begin v_frete := greatest(coalesce(nullif(p->>'frete','')::numeric,0),0); exception when others then raise exception 'Frete inválido.' using errcode = 'P0001'; end;
  update public.compras_pedidos set empresa_faturada = nullif(btrim(p->>'empresa_faturada'),''), local_entrega = nullif(btrim(p->>'local_entrega'),''),
         condicao_pagamento = nullif(btrim(p->>'condicao_pagamento'),''), prazo_entrega = nullif(btrim(p->>'prazo_entrega'),''),
         observacao = nullif(btrim(p->>'observacao'),''), frete = v_frete, atualizado_em = now()
   where id = v_id;
  perform public._compras_pc_totalizar(v_id);
  perform public._compras_evento2(null, null, v_id, 'alterado', 'Condições do pedido alteradas', v_nome);
end $$;

-- Níveis exigidos para um valor: os ativos com valor_minimo = 0 e os que o valor ultrapassa.
create or replace function public.compras_niveis_para(p_valor numeric)
returns integer[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(nivel order by nivel), '{}') from public.compras_alcadas where ativo and (valor_minimo = 0 or p_valor > valor_minimo);
$$;

create or replace function public.compras_pc_enviar(p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); pc public.compras_pedidos%rowtype; v_niv integer[]; v_sem text;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into pc from public.compras_pedidos where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if pc.status not in ('rascunho','reprovado') then raise exception 'O pedido já foi enviado para aprovação.' using errcode = 'P0001'; end if;
  if nullif(btrim(pc.condicao_pagamento),'') is null or nullif(btrim(pc.prazo_entrega),'') is null then
    raise exception 'Informe a condição de pagamento e o prazo de entrega antes de enviar.' using errcode = 'P0001'; end if;
  if (select count(*) from public.compras_alcadas where ativo and valor_minimo = 0) < 3 then
    raise exception 'A aprovação de pedidos precisa de pelo menos 3 alçadas que valham para qualquer valor. Ajuste em Configuração.' using errcode = 'P0001'; end if;
  v_niv := public.compras_niveis_para(pc.valor_total);
  select string_agg(a.nivel || ' (' || a.nome || ')', ', ') into v_sem from public.compras_alcadas a
   where a.nivel = any(v_niv) and not exists (select 1 from public.compras_alcada_aprovadores x where x.nivel = a.nivel);
  if v_sem is not null then raise exception 'Alçada sem aprovador: %. Cadastre em Configuração.', v_sem using errcode = 'P0001'; end if;
  update public.compras_pedidos set status = 'em_aprovacao', ciclo = ciclo + 1, niveis = v_niv, nivel_atual = v_niv[1],
         enviado_em = now(), aprovado_em = null, motivo = null, atualizado_em = now() where id = p_id;
  perform public._compras_evento2(null, null, p_id, 'enviado', 'Enviado para aprovação · ' || cardinality(v_niv) || ' alçada(s) · ' ||
    public._compras_brl(pc.valor_total), v_nome);
  return jsonb_build_object('niveis', to_jsonb(v_niv));
end $$;

-- Aprovador do nível atual decide. 'aprovar' avança (regra um/todos); 'reprovar' devolve ao comprador.
create or replace function public.compras_pc_decidir(p_id bigint, p_acao text, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_acesso(); pc public.compras_pedidos%rowtype; a public.compras_alcadas%rowtype; cfg public.compras_config%rowtype;
  v_uid uuid := auth.uid(); v_falta int; v_idx int; v_prox int;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into pc from public.compras_pedidos where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if pc.status <> 'em_aprovacao' then raise exception 'O pedido não está aguardando aprovação.' using errcode = 'P0001'; end if;
  select * into a from public.compras_alcadas where nivel = pc.nivel_atual;
  if not exists (select 1 from public.compras_alcada_aprovadores where nivel = pc.nivel_atual and usuario_id = v_uid) then
    raise exception 'Você não é aprovador da alçada % (%).', pc.nivel_atual, a.nome using errcode = 'P0001'; end if;
  select * into cfg from public.compras_config where id = 1;
  if coalesce(cfg.aprovadores_distintos, true) then
    if pc.criado_por = v_uid then raise exception 'Quem gerou o pedido não pode aprová-lo.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.compras_pedido_aprovacoes where pedido_id = p_id and ciclo = pc.ciclo and usuario_id = v_uid and nivel <> pc.nivel_atual) then
      raise exception 'Você já aprovou outra alçada deste pedido: cada pessoa aprova um nível só.' using errcode = 'P0001'; end if;
  end if;
  if exists (select 1 from public.compras_pedido_aprovacoes where pedido_id = p_id and ciclo = pc.ciclo and nivel = pc.nivel_atual and usuario_id = v_uid) then
    raise exception 'Você já decidiu esta alçada.' using errcode = 'P0001'; end if;

  if p_acao = 'reprovar' then
    if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo da reprovação.' using errcode = 'P0001'; end if;
    insert into public.compras_pedido_aprovacoes (pedido_id, ciclo, nivel, usuario_nome, decisao, motivo) values (p_id, pc.ciclo, pc.nivel_atual, v_nome, 'reprovado', btrim(p_motivo));
    update public.compras_pedidos set status = 'reprovado', nivel_atual = null, motivo = btrim(p_motivo), atualizado_em = now() where id = p_id;
    perform public._compras_evento2(null, null, p_id, 'reprovado', 'Reprovado na alçada ' || pc.nivel_atual || ' (' || a.nome || '): ' || btrim(p_motivo), v_nome);
    return jsonb_build_object('status', 'reprovado');
  elsif p_acao <> 'aprovar' then raise exception 'Ação inválida.' using errcode = 'P0001';
  end if;

  insert into public.compras_pedido_aprovacoes (pedido_id, ciclo, nivel, usuario_nome, decisao, motivo) values (p_id, pc.ciclo, pc.nivel_atual, v_nome, 'aprovado', nullif(btrim(p_motivo),''));
  perform public._compras_evento2(null, null, p_id, 'aprovado_nivel', 'Aprovado na alçada ' || pc.nivel_atual || ' (' || a.nome || ')', v_nome);
  if a.regra = 'todos' then
    select count(*) into v_falta from public.compras_alcada_aprovadores x
     where x.nivel = pc.nivel_atual and not exists (select 1 from public.compras_pedido_aprovacoes d where d.pedido_id = p_id and d.ciclo = pc.ciclo
                                                     and d.nivel = pc.nivel_atual and d.usuario_id = x.usuario_id and d.decisao = 'aprovado');
    if v_falta > 0 then return jsonb_build_object('status', 'em_aprovacao', 'nivel', pc.nivel_atual, 'faltam', v_falta); end if;
  end if;
  v_idx := array_position(pc.niveis, pc.nivel_atual);
  v_prox := pc.niveis[v_idx + 1];
  if v_prox is null then
    update public.compras_pedidos set status = 'aprovado', nivel_atual = null, aprovado_em = now(), atualizado_em = now() where id = p_id;
    perform public._compras_evento2(null, null, p_id, 'aprovado', 'Pedido aprovado em todas as alçadas', v_nome);
    return jsonb_build_object('status', 'aprovado');
  end if;
  update public.compras_pedidos set nivel_atual = v_prox, atualizado_em = now() where id = p_id;
  return jsonb_build_object('status', 'em_aprovacao', 'nivel', v_prox);
end $$;

-- Cancelar o pedido (antes de ir ao fornecedor): os itens voltam para a mesa de compras.
create or replace function public.compras_pc_cancelar(p_id bigint, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_st text; r record;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo do cancelamento.' using errcode = 'P0001'; end if;
  select status into v_st from public.compras_pedidos where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if v_st = 'cancelado' then raise exception 'O pedido já está cancelado.' using errcode = 'P0001'; end if;
  update public.compras_solicitacao_itens i set status = 'aprovado', atualizado_em = now()
    from public.compras_pedido_itens pi where pi.pedido_id = p_id and pi.sc_item_id = i.id and i.status = 'em_pedido';
  for r in select distinct i.solicitacao_id s from public.compras_pedido_itens pi join public.compras_solicitacao_itens i on i.id = pi.sc_item_id where pi.pedido_id = p_id loop
    perform public._compras_evento2(r.s, null, null, 'volta_mesa', 'PC-' || lpad(p_id::text,5,'0') || ' cancelado: itens voltaram para a mesa', v_nome);
  end loop;
  update public.compras_pedidos set status = 'cancelado', nivel_atual = null, motivo = btrim(p_motivo), atualizado_em = now() where id = p_id;
  perform public._compras_evento2(null, null, p_id, 'cancelado', 'Cancelado: ' || btrim(p_motivo), v_nome);
end $$;

-- =====================================================================================================
-- Permissões
-- =====================================================================================================
revoke all on function public._compras_evento2(bigint, bigint, bigint, text, text, text) from public, anon, authenticated;
revoke all on function public._compras_gravar_proposta(bigint, jsonb, text, text) from public, anon, authenticated;
revoke all on function public._compras_cot_devolver_itens(bigint[], text, text) from public, anon, authenticated;
revoke all on function public._compras_pc_totalizar(bigint) from public, anon, authenticated;
revoke all on function public._compras_brl(numeric) from public, anon;
revoke all on function public.compras_portal_obter(uuid) from public;
revoke all on function public.compras_portal_responder(uuid, jsonb) from public;
grant execute on function public.compras_portal_obter(uuid) to anon, authenticated;
grant execute on function public.compras_portal_responder(uuid, jsonb) to anon, authenticated;
do $$
declare f text;
begin
  foreach f in array array['compras_cot_criar(jsonb)','compras_cot_remover_item(bigint)','compras_cot_convidar(bigint, bigint[])',
    'compras_cot_convite_remover(bigint)','compras_cot_marcar_enviado(bigint)','compras_cot_status(bigint, text, text)',
    'compras_cot_resposta_manual(bigint, jsonb)','compras_cot_concluir(bigint, jsonb, bigint, text)','compras_pc_gerar(bigint)',
    'compras_pc_direta(jsonb)','compras_pc_salvar(jsonb)','compras_niveis_para(numeric)','compras_pc_enviar(bigint)',
    'compras_pc_decidir(bigint, text, text)','compras_pc_cancelar(bigint, text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;
