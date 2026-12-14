-- Módulo Financeiro — Fase 3: contas a pagar das notas recebidas, conferência nota × pedido e fluxo de caixa por obra.
-- Rodar UMA vez no SQL Editor do projeto do Estoque, depois de fiscal_fase1.sql (pode rodar de novo: nada é apagado).
--
-- * Contas a pagar (fin_titulos): uma linha por parcela. As notas recebidas no Fiscal (fiscal_notas) com o XML completo
--   geram os títulos sozinhas, pelas duplicatas da nota (NF-e); sem duplicata (CT-e, NFS-e, nota à vista) vira uma
--   parcela só, com vencimento estimado = emissão + prazo padrão (ajustável). Nota cancelada, desconhecida ou com
--   operação não realizada cancela os títulos em aberto. Também dá para lançar título avulso (sem nota).
-- * Obra do título: a obra da entrada no estoque, ou a obra do pedido de compra vinculado.
-- * Conferência nota × pedido: o comprador/financeiro vincula a nota ao pedido de compra, compara itens, preços,
--   total e condição de pagamento, e marca "conferida" ou "divergente".
-- * Fluxo de caixa por obra: a pagar (por vencimento), pago (por data de pagamento) e pedidos aprovados ainda sem nota.
--
-- Quem acessa:
--   * gestor financeiro (baixa, edita, lança, configura): administrador, setor financeiro ou profiles.acesso_financeiro;
--   * leitor (vê títulos e fluxo, faz a conferência nota × pedido): o gestor, setor fiscal e compras.

-- ---------------------------------------------------------------------------------------------
-- Acesso
alter table public.profiles add column if not exists acesso_financeiro boolean;
comment on column public.profiles.acesso_financeiro is 'Gestor do módulo Financeiro (baixa de títulos). null/false = pelo papel/setor.';

create or replace function public.fin_gestor()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário') from public.profiles p
   where p.id = auth.uid() and p.ativo
     and (p.papel = 'admin' or coalesce(p.acesso_financeiro, false) or p.setor = 'financeiro');
$$;

create or replace function public.fin_leitor()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário') from public.profiles p
   where p.id = auth.uid() and p.ativo
     and (p.papel = 'admin' or coalesce(p.acesso_financeiro, false) or p.setor in ('financeiro', 'fiscal', 'compras'));
$$;

-- número em texto vindo do XML ("1234.56"); null se não for número
create or replace function public.fin_num(p text)
returns numeric language plpgsql immutable as $$
begin
  if p is null or btrim(p) = '' then return null; end if;
  return btrim(p)::numeric;
exception when others then return null;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Tabelas

create table if not exists public.fin_config (
  id int primary key default 1 check (id = 1),
  gerar_automatico boolean not null default true,        -- notas com XML viram títulos sozinhas
  gerar_desde date not null default date_trunc('month', current_date)::date,   -- só notas emitidas a partir desta data
  prazo_padrao int not null default 28 check (prazo_padrao between 0 and 365), -- nota sem duplicata: emissão + N dias
  atualizado_por text,
  atualizado_em timestamptz not null default now()
);
insert into public.fin_config (id) values (1) on conflict do nothing;

create table if not exists public.fin_titulos (
  id bigint generated always as identity primary key,
  origem text not null default 'nota' check (origem in ('nota', 'manual')),
  nota_id bigint references public.fiscal_notas(id) on delete set null,
  parcela text,                                           -- nDup da duplicata (ou "1/1")
  pedido_id bigint,
  fornecedor_nome text,
  fornecedor_cnpj text,
  empresa_cnpj text,                                      -- empresa do grupo que paga
  obra_id text,
  obra_nome text,
  documento text,                                         -- "NF-e 1234", "CT-e 55"...
  descricao text,
  categoria text not null default 'material' check (categoria in ('material', 'servico', 'frete', 'imposto', 'outros')),
  emissao date,
  vencimento date not null,
  vencimento_original date,
  vencimento_estimado boolean not null default false,     -- nota sem duplicata: confira o vencimento
  valor numeric not null check (valor > 0),
  status text not null default 'aberto' check (status in ('aberto', 'pago', 'cancelado')),
  pago_em date,
  valor_pago numeric,
  juros numeric not null default 0 check (juros >= 0),
  desconto numeric not null default 0 check (desconto >= 0),
  forma_pagamento text,
  conta text,
  observacao text,
  baixado_por text,
  baixado_em timestamptz,
  motivo_cancelamento text,
  criado_por text,
  criado_em timestamptz not null default now(),
  atualizado_por text,
  atualizado_em timestamptz not null default now()
);
alter table public.fin_titulos add column if not exists alerta text;   -- ex.: nota cancelada depois do pagamento
create unique index if not exists fin_titulos_nota_parcela_un on public.fin_titulos (nota_id, parcela) where nota_id is not null;
create index if not exists fin_titulos_venc_idx on public.fin_titulos (vencimento) where status = 'aberto';
create index if not exists fin_titulos_obra_idx on public.fin_titulos (obra_id);
create index if not exists fin_titulos_pedido_idx on public.fin_titulos (pedido_id);

-- conferência nota × pedido (na própria nota)
alter table public.fiscal_notas add column if not exists conferencia text check (conferencia in ('ok', 'divergente'));
alter table public.fiscal_notas add column if not exists conferencia_obs text;
alter table public.fiscal_notas add column if not exists conferido_por text;
alter table public.fiscal_notas add column if not exists conferido_em timestamptz;

alter table public.fin_config enable row level security;
alter table public.fin_titulos enable row level security;
revoke all on public.fin_config, public.fin_titulos from anon;
grant select on public.fin_config, public.fin_titulos to authenticated;
drop policy if exists fin_titulos_ler on public.fin_titulos;
create policy fin_titulos_ler on public.fin_titulos for select to authenticated using (public.fin_leitor() is not null);
drop policy if exists fin_config_ler on public.fin_config;
create policy fin_config_ler on public.fin_config for select to authenticated using (public.fin_leitor() is not null);

-- ---------------------------------------------------------------------------------------------
-- Pedido de compra da nota: o vinculado na conferência, ou o recebido pela entrada no estoque (compras_pc_recebimentos)
create or replace function public.fin_pedido_da_nota(n public.fiscal_notas)
returns bigint language plpgsql stable security definer set search_path = public as $$
declare v bigint;
begin
  if n.pedido_id is not null then return n.pedido_id; end if;
  if n.entrada_ref is null or to_regclass('public.compras_pc_recebimentos') is null then return null; end if;
  execute 'select min(pedido_id) from public.compras_pc_recebimentos where nota_id = $1' into v using n.entrada_ref;
  return v;
end $$;

-- Gera os títulos de uma nota (se ainda não tiver nenhum). p_forcar ignora a data inicial e a geração automática.
create or replace function public.fin_gerar_titulos_nota(p_nota_id bigint, p_forcar boolean default false, p_usuario text default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  n public.fiscal_notas; cfg public.fin_config; v_ped bigint; v_obra text; v_obra_nome text; v_total numeric;
  v_doc text; v_cat text; d jsonb; v_qtd int := 0; v_ndup int;
begin
  select * into n from public.fiscal_notas where id = p_nota_id;
  if not found then return 0; end if;
  select * into cfg from public.fin_config where id = 1;
  if n.situacao <> 'autorizada' or coalesce(n.manifestacao, '') in ('desconhecida', 'nao_realizada') or not n.tem_xml then return 0; end if;
  if not p_forcar and (not coalesce(cfg.gerar_automatico, true) or n.data_emissao < cfg.gerar_desde) then return 0; end if;
  if exists (select 1 from public.fin_titulos where nota_id = n.id) then return 0; end if;

  v_ped := public.fin_pedido_da_nota(n);
  v_obra := n.entrada_obra;
  if v_ped is not null then
    select coalesce(v_obra, p.obra_id), case when v_obra is null or v_obra = p.obra_id then p.obra_nome end
      into v_obra, v_obra_nome from public.compras_pedidos p where p.id = v_ped;
  end if;
  v_doc := case n.tipo when 'nfe' then 'NF-e ' when 'cte' then 'CT-e ' else 'NFS-e ' end || coalesce(n.numero, '');
  v_cat := case n.tipo when 'cte' then 'frete' when 'nfse' then 'servico' else 'material' end;
  -- NFS-e: paga-se o líquido (descontadas as retenções)
  v_total := case when n.tipo = 'nfse' then coalesce(public.fin_num(n.dados->>'valorLiquido'), n.valor) else n.valor end;

  select count(*) into v_ndup from jsonb_array_elements(case when jsonb_typeof(n.dados->'duplicatas') = 'array' then n.dados->'duplicatas' else '[]'::jsonb end) x
   where coalesce(public.fin_num(x->>'vDup'), 0) > 0;
  if v_ndup > 0 then
    for d in select x from jsonb_array_elements(n.dados->'duplicatas') x where coalesce(public.fin_num(x->>'vDup'), 0) > 0 loop
      v_qtd := v_qtd + 1;
      insert into public.fin_titulos (origem, nota_id, parcela, pedido_id, fornecedor_nome, fornecedor_cnpj, empresa_cnpj, obra_id, obra_nome,
                                      documento, categoria, emissao, vencimento, vencimento_original, vencimento_estimado, valor, criado_por)
      values ('nota', n.id, coalesce(nullif(d->>'nDup', ''), v_qtd::text), v_ped, n.emitente, n.cnpj_emitente, n.cnpj_interessado, v_obra, v_obra_nome,
              v_doc, v_cat, n.data_emissao,
              coalesce((case when d->>'dVenc' ~ '^\d{4}-\d{2}-\d{2}' then left(d->>'dVenc', 10)::date end), n.data_emissao + cfg.prazo_padrao),
              coalesce((case when d->>'dVenc' ~ '^\d{4}-\d{2}-\d{2}' then left(d->>'dVenc', 10)::date end), n.data_emissao + cfg.prazo_padrao),
              d->>'dVenc' is null or d->>'dVenc' !~ '^\d{4}-\d{2}-\d{2}', public.fin_num(d->>'vDup'), coalesce(p_usuario, 'automático'))
      on conflict do nothing;
    end loop;
  elsif coalesce(v_total, 0) > 0 then
    v_qtd := 1;
    insert into public.fin_titulos (origem, nota_id, parcela, pedido_id, fornecedor_nome, fornecedor_cnpj, empresa_cnpj, obra_id, obra_nome,
                                    documento, categoria, emissao, vencimento, vencimento_original, vencimento_estimado, valor, criado_por)
    values ('nota', n.id, '1/1', v_ped, n.emitente, n.cnpj_emitente, n.cnpj_interessado, v_obra, v_obra_nome, v_doc, v_cat, n.data_emissao,
            coalesce(n.data_emissao, current_date) + cfg.prazo_padrao, coalesce(n.data_emissao, current_date) + cfg.prazo_padrao, true, v_total,
            coalesce(p_usuario, 'automático'))
    on conflict do nothing;
  end if;
  return v_qtd;
end $$;

-- Gatilho na nota: gera, cancela ou completa (obra/pedido) os títulos
create or replace function public.fin_nota_mudou()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_ped bigint; v_obra text; v_obra_nome text;
begin
  if new.situacao <> 'autorizada' or coalesce(new.manifestacao, '') in ('desconhecida', 'nao_realizada') then
    update public.fin_titulos set status = 'cancelado', atualizado_em = now(), atualizado_por = 'automático',
           motivo_cancelamento = case when new.situacao <> 'autorizada' then 'Nota ' || new.situacao
                                      when new.manifestacao = 'desconhecida' then 'Operação desconhecida (manifestação)'
                                      else 'Operação não realizada (manifestação)' end
     where nota_id = new.id and status = 'aberto';
    -- já pago: avisa (estorno/devolução com o fornecedor)
    update public.fin_titulos set alerta = case when new.situacao <> 'autorizada' then 'Nota ' || new.situacao || ' depois do pagamento: cobrar devolução do fornecedor'
                                           else 'Manifestação de ' || case when new.manifestacao = 'desconhecida' then 'desconhecimento' else 'operação não realizada' end || ' com título pago' end,
           atualizado_em = now()
     where nota_id = new.id and status = 'pago' and alerta is null;
    return new;
  end if;
  if not exists (select 1 from public.fin_titulos where nota_id = new.id) then
    perform public.fin_gerar_titulos_nota(new.id);
    return new;
  end if;
  -- completa obra e pedido nos títulos que ainda não têm
  v_ped := public.fin_pedido_da_nota(new);
  v_obra := new.entrada_obra;
  if v_ped is not null then
    select coalesce(v_obra, p.obra_id), case when v_obra is null or v_obra = p.obra_id then p.obra_nome end
      into v_obra, v_obra_nome from public.compras_pedidos p where p.id = v_ped;
  end if;
  update public.fin_titulos t set pedido_id = coalesce(t.pedido_id, v_ped),
         obra_id = coalesce(t.obra_id, v_obra), obra_nome = case when t.obra_id is null then v_obra_nome else t.obra_nome end
   where t.nota_id = new.id and t.status <> 'cancelado'
     and ((t.pedido_id is null and v_ped is not null) or (t.obra_id is null and v_obra is not null));
  return new;
end $$;
drop trigger if exists fin_nota_mudou on public.fiscal_notas;
create trigger fin_nota_mudou after insert or update of tem_xml, situacao, manifestacao, entrada_obra, entrada_ref, pedido_id
  on public.fiscal_notas for each row execute function public.fin_nota_mudou();

revoke all on function public.fin_gerar_titulos_nota(bigint, boolean, text) from public, anon, authenticated;
revoke all on function public.fin_pedido_da_nota(public.fiscal_notas) from public, anon, authenticated;
revoke all on function public.fin_nota_mudou() from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- RPCs da tela

create or replace function public.fin_acesso()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('gestor', public.fin_gestor() is not null, 'leitor', public.fin_leitor() is not null,
                            'config', (select to_jsonb(c) from public.fin_config c where id = 1));
$$;

create or replace function public.fin_config_salvar(p_gerar_automatico boolean, p_gerar_desde date, p_prazo_padrao int)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro altera a configuração.' using errcode = '42501'; end if;
  update public.fin_config set gerar_automatico = coalesce(p_gerar_automatico, gerar_automatico), gerar_desde = coalesce(p_gerar_desde, gerar_desde),
         prazo_padrao = coalesce(p_prazo_padrao, prazo_padrao), atualizado_por = v_nome, atualizado_em = now() where id = 1;
  -- notas já recebidas que agora entram na regra
  if coalesce(p_gerar_automatico, true) then
    perform public.fin_gerar_titulos_nota(n.id, false, v_nome) from public.fiscal_notas n
     where n.tem_xml and n.situacao = 'autorizada' and n.data_emissao >= (select gerar_desde from public.fin_config where id = 1)
       and not exists (select 1 from public.fin_titulos t where t.nota_id = n.id);
  end if;
end $$;

-- gera agora os títulos de uma nota (mesmo fora da data inicial)
create or replace function public.fin_gerar_da_nota(p_nota_id bigint)
returns int language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor(); v int;
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro gera títulos.' using errcode = '42501'; end if;
  if exists (select 1 from public.fin_titulos where nota_id = p_nota_id) then raise exception 'Esta nota já tem títulos.' using errcode = 'P0001'; end if;
  v := public.fin_gerar_titulos_nota(p_nota_id, true, v_nome);
  if v = 0 then raise exception 'A nota precisa estar autorizada, com o XML completo e sem desconhecimento/operação não realizada.' using errcode = 'P0001'; end if;
  return v;
end $$;

-- baixa (pagamento) de um ou mais títulos. Em lote, paga o valor de cada título (sem juros/desconto).
create or replace function public.fin_titulo_baixar(p_ids bigint[], p_pago_em date, p_forma text, p_conta text,
                                                    p_juros numeric default 0, p_desconto numeric default 0, p_obs text default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor(); v_n int;
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro baixa títulos.' using errcode = '42501'; end if;
  if p_pago_em is null then raise exception 'Informe a data do pagamento.' using errcode = 'P0001'; end if;
  if p_pago_em > current_date + 1 then raise exception 'A data do pagamento não pode ser futura.' using errcode = 'P0001'; end if;
  if coalesce(array_length(p_ids, 1), 0) = 0 then raise exception 'Escolha ao menos um título.' using errcode = 'P0001'; end if;
  if array_length(p_ids, 1) > 1 and (coalesce(p_juros, 0) <> 0 or coalesce(p_desconto, 0) <> 0) then
    raise exception 'Juros e desconto só na baixa de um título por vez.' using errcode = 'P0001'; end if;
  if coalesce(p_juros, 0) < 0 or coalesce(p_desconto, 0) < 0 then raise exception 'Juros e desconto não podem ser negativos.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.fin_titulos where id = any(p_ids) and status <> 'aberto') then
    raise exception 'Há título já pago ou cancelado na seleção.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.fin_titulos where id = any(p_ids) and valor + coalesce(p_juros, 0) - coalesce(p_desconto, 0) <= 0) then
    raise exception 'O desconto não pode ser maior que o valor.' using errcode = 'P0001'; end if;
  update public.fin_titulos set status = 'pago', pago_em = p_pago_em, juros = coalesce(p_juros, 0), desconto = coalesce(p_desconto, 0),
         valor_pago = valor + coalesce(p_juros, 0) - coalesce(p_desconto, 0), forma_pagamento = nullif(btrim(p_forma), ''),
         conta = nullif(btrim(p_conta), ''), observacao = coalesce(nullif(btrim(p_obs), ''), observacao),
         baixado_por = v_nome, baixado_em = now(), atualizado_por = v_nome, atualizado_em = now()
   where id = any(p_ids) and status = 'aberto';
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.fin_titulo_estornar(p_id bigint, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro estorna baixas.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_motivo, ''))) < 5 then raise exception 'Informe o motivo do estorno.' using errcode = 'P0001'; end if;
  update public.fin_titulos set status = 'aberto', pago_em = null, valor_pago = null, juros = 0, desconto = 0, forma_pagamento = null, conta = null,
         baixado_por = null, baixado_em = null, atualizado_por = v_nome, atualizado_em = now(),
         observacao = concat_ws(E'\n', observacao, 'Baixa estornada por ' || v_nome || ' em ' || to_char(now() at time zone 'America/Belem', 'DD/MM/YYYY HH24:MI') || ': ' || btrim(p_motivo))
   where id = p_id and status = 'pago';
  if not found then raise exception 'Título não encontrado ou não está pago.' using errcode = 'P0001'; end if;
end $$;

create or replace function public.fin_titulo_cancelar(p_id bigint, p_motivo text, p_reabrir boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro cancela títulos.' using errcode = '42501'; end if;
  if p_reabrir then
    update public.fin_titulos set status = 'aberto', motivo_cancelamento = null, atualizado_por = v_nome, atualizado_em = now()
     where id = p_id and status = 'cancelado';
  else
    if length(btrim(coalesce(p_motivo, ''))) < 5 then raise exception 'Informe o motivo do cancelamento.' using errcode = 'P0001'; end if;
    update public.fin_titulos set status = 'cancelado', motivo_cancelamento = btrim(p_motivo), atualizado_por = v_nome, atualizado_em = now()
     where id = p_id and status = 'aberto';
  end if;
  if not found then raise exception 'Título não encontrado nessa situação.' using errcode = 'P0001'; end if;
end $$;

-- cria (p_id null: título avulso) ou edita um título em aberto
create or replace function public.fin_titulo_salvar(p_id bigint, p jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor(); t public.fin_titulos; v_id bigint; v_venc date; v_valor numeric;
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro lança ou edita títulos.' using errcode = '42501'; end if;
  v_venc := nullif(p->>'vencimento', '')::date;
  v_valor := public.fin_num(p->>'valor');
  if coalesce(p->>'categoria', 'outros') not in ('material', 'servico', 'frete', 'imposto', 'outros') then raise exception 'Categoria inválida.' using errcode = 'P0001'; end if;
  if p_id is null then
    if v_venc is null then raise exception 'Informe o vencimento.' using errcode = 'P0001'; end if;
    if coalesce(v_valor, 0) <= 0 then raise exception 'Informe o valor.' using errcode = 'P0001'; end if;
    if length(btrim(coalesce(p->>'fornecedor_nome', ''))) = 0 then raise exception 'Informe o favorecido.' using errcode = 'P0001'; end if;
    insert into public.fin_titulos (origem, fornecedor_nome, fornecedor_cnpj, empresa_cnpj, obra_id, obra_nome, documento, descricao, categoria,
                                    emissao, vencimento, vencimento_original, valor, observacao, criado_por, atualizado_por)
    values ('manual', btrim(p->>'fornecedor_nome'), nullif(regexp_replace(coalesce(p->>'fornecedor_cnpj', ''), '\D', '', 'g'), ''),
            nullif(regexp_replace(coalesce(p->>'empresa_cnpj', ''), '\D', '', 'g'), ''), nullif(p->>'obra_id', ''), nullif(p->>'obra_nome', ''),
            nullif(btrim(p->>'documento'), ''), nullif(btrim(p->>'descricao'), ''), coalesce(p->>'categoria', 'outros'),
            coalesce(nullif(p->>'emissao', '')::date, current_date), v_venc, v_venc, v_valor, nullif(btrim(p->>'observacao'), ''), v_nome, v_nome)
    returning id into v_id;
    return v_id;
  end if;
  select * into t from public.fin_titulos where id = p_id for update;
  if not found then raise exception 'Título não encontrado.' using errcode = 'P0001'; end if;
  if t.status <> 'aberto' then raise exception 'Só título em aberto pode ser editado.' using errcode = 'P0001'; end if;
  update public.fin_titulos set
         vencimento = coalesce(v_venc, vencimento),
         vencimento_estimado = case when v_venc is not null then false else vencimento_estimado end,
         valor = case when origem = 'manual' and coalesce(v_valor, 0) > 0 then v_valor else valor end,
         fornecedor_nome = case when origem = 'manual' and length(btrim(coalesce(p->>'fornecedor_nome', ''))) > 0 then btrim(p->>'fornecedor_nome') else fornecedor_nome end,
         documento = case when origem = 'manual' and p ? 'documento' then nullif(btrim(p->>'documento'), '') else documento end,
         empresa_cnpj = case when p ? 'empresa_cnpj' and origem = 'manual' then nullif(regexp_replace(coalesce(p->>'empresa_cnpj', ''), '\D', '', 'g'), '') else empresa_cnpj end,
         obra_id = case when p ? 'obra_id' then nullif(p->>'obra_id', '') else obra_id end,
         obra_nome = case when p ? 'obra_id' then nullif(p->>'obra_nome', '') else obra_nome end,
         descricao = case when p ? 'descricao' then nullif(btrim(p->>'descricao'), '') else descricao end,
         categoria = coalesce(nullif(p->>'categoria', ''), categoria),
         observacao = case when p ? 'observacao' then nullif(btrim(p->>'observacao'), '') else observacao end,
         atualizado_por = v_nome, atualizado_em = now()
   where id = p_id;
  return p_id;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Conferência nota × pedido

-- notas para conferir: NF-e/CT-e/NFS-e autorizadas com XML, a partir de p_desde
create or replace function public.fin_conferencia_lista(p_desde date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if public.fin_leitor() is null then raise exception 'Sem acesso ao módulo Financeiro.' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(x order by x.data_emissao desc, x.id desc) from (
    select n.id, n.tipo, n.numero, n.chave, n.emitente, n.cnpj_emitente, n.cnpj_interessado, n.valor, n.data_emissao, n.tem_xml,
           n.entrada, n.entrada_obra, n.conferencia, n.conferencia_obs, n.conferido_por, n.conferido_em,
           public.fin_pedido_da_nota(n) as pedido_id,
           (select count(*) from public.compras_pedidos p
             where regexp_replace(coalesce(p.fornecedor_cnpj, ''), '\D', '', 'g') = n.cnpj_emitente
               and p.status in ('aprovado', 'enviado', 'recebido_parcial', 'recebido')) as pedidos_fornecedor,
           (select coalesce(sum(t.valor), 0) from public.fin_titulos t where t.nota_id = n.id and t.status <> 'cancelado') as titulos
      from public.fiscal_notas n
     where n.data_emissao >= coalesce(p_desde, current_date - 90) and n.situacao = 'autorizada'
       and coalesce(n.manifestacao, '') not in ('desconhecida', 'nao_realizada')
     limit 1000) x), '[]'::jsonb);
end $$;

-- detalhe: XML da nota + pedidos candidatos (mesmo fornecedor) e o vinculado, com os itens
create or replace function public.fin_conferencia_detalhe(p_nota_id bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare n public.fiscal_notas; v_ped bigint;
begin
  if public.fin_leitor() is null then raise exception 'Sem acesso ao módulo Financeiro.' using errcode = '42501'; end if;
  select * into n from public.fiscal_notas where id = p_nota_id;
  if not found then raise exception 'Nota não encontrada.' using errcode = 'P0001'; end if;
  v_ped := public.fin_pedido_da_nota(n);
  return jsonb_build_object(
    'nota', jsonb_build_object('id', n.id, 'tipo', n.tipo, 'numero', n.numero, 'emitente', n.emitente, 'cnpj_emitente', n.cnpj_emitente,
             'cnpj_interessado', n.cnpj_interessado, 'valor', n.valor, 'data_emissao', n.data_emissao, 'dados', n.dados, 'xml', n.xml,
             'entrada', n.entrada, 'entrada_obra', n.entrada_obra, 'conferencia', n.conferencia, 'conferencia_obs', n.conferencia_obs,
             'conferido_por', n.conferido_por, 'conferido_em', n.conferido_em, 'pedido_id', v_ped),
    'pedidos', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'status', p.status, 'obra_id', p.obra_id, 'obra_nome', p.obra_nome,
             'empresa_faturada', p.empresa_faturada, 'condicao_pagamento', p.condicao_pagamento, 'frete', p.frete, 'valor_itens', p.valor_itens,
             'valor_total', p.valor_total, 'aprovado_em', p.aprovado_em, 'fornecedor_nome', p.fornecedor_nome,
             'faturado', (select coalesce(sum(t.valor), 0) from public.fin_titulos t where t.pedido_id = p.id and t.status <> 'cancelado' and t.nota_id is distinct from n.id),
             'itens', (select jsonb_agg(jsonb_build_object('id', i.id, 'code', i.code, 'descricao', i.descricao, 'unidade', i.unidade,
                        'quantidade', i.quantidade, 'recebida', i.quantidade_recebida, 'valor_unitario', i.valor_unitario, 'valor_total', i.valor_total) order by i.id)
                        from public.compras_pedido_itens i where i.pedido_id = p.id)) order by (p.id = v_ped) desc, p.id desc)
      from public.compras_pedidos p
     where p.id = v_ped
        or (regexp_replace(coalesce(p.fornecedor_cnpj, ''), '\D', '', 'g') = n.cnpj_emitente
            and p.status in ('aprovado', 'enviado', 'recebido_parcial', 'recebido')
            and coalesce(p.aprovado_em, p.criado_em) >= now() - interval '400 days')), '[]'::jsonb));
end $$;

create or replace function public.fin_conferir(p_nota_id bigint, p_pedido_id bigint, p_status text, p_obs text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_leitor(); v_obra text; v_obra_nome text;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo Financeiro.' using errcode = '42501'; end if;
  if p_status is not null and p_status not in ('ok', 'divergente') then raise exception 'Situação inválida.' using errcode = 'P0001'; end if;
  if p_status = 'divergente' and length(btrim(coalesce(p_obs, ''))) < 5 then raise exception 'Descreva a divergência.' using errcode = 'P0001'; end if;
  if p_pedido_id is not null then
    select obra_id, obra_nome into v_obra, v_obra_nome from public.compras_pedidos where id = p_pedido_id;
    if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  end if;
  update public.fiscal_notas set pedido_id = p_pedido_id, conferencia = p_status, conferencia_obs = nullif(btrim(p_obs), ''),
         conferido_por = case when p_status is null then null else v_nome end, conferido_em = case when p_status is null then null else now() end,
         atualizado_em = now()
   where id = p_nota_id;
  if not found then raise exception 'Nota não encontrada.' using errcode = 'P0001'; end if;
  -- títulos em aberto acompanham o pedido (e a obra dele, se ainda não tinham obra)
  update public.fin_titulos set pedido_id = p_pedido_id,
         obra_id = coalesce(obra_id, v_obra), obra_nome = case when obra_id is null then v_obra_nome else obra_nome end,
         atualizado_por = v_nome, atualizado_em = now()
   where nota_id = p_nota_id and status <> 'cancelado';
end $$;

-- ---------------------------------------------------------------------------------------------
-- Fluxo de caixa por obra (mês a mês)
-- Substituída por financeiro_fluxo_empresa.sql (filtro por empresa): se rodar este script de novo, rode aquele depois.
create or replace function public.fin_fluxo(p_desde date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_desde date := date_trunc('month', coalesce(p_desde, current_date))::date;
        v_ate date := (date_trunc('month', coalesce(p_ate, current_date + 90)) + interval '1 month - 1 day')::date;
begin
  if public.fin_leitor() is null then raise exception 'Sem acesso ao módulo Financeiro.' using errcode = '42501'; end if;
  return jsonb_build_object('desde', v_desde, 'ate', v_ate,
    -- a pagar por mês de vencimento (só o que ainda não venceu) e pago por mês de pagamento
    'meses', coalesce((select jsonb_agg(x order by x.obra_id nulls last, x.mes) from (
        select obra_id, max(obra_nome) as obra_nome, mes, sum(a_pagar) as a_pagar, sum(pago) as pago, sum(qtd) as qtd from (
          select obra_id, obra_nome, to_char(vencimento, 'YYYY-MM') as mes, valor as a_pagar, 0::numeric as pago, 1 as qtd
            from public.fin_titulos where status = 'aberto' and vencimento between greatest(v_desde, current_date) and v_ate
          union all
          select obra_id, obra_nome, to_char(pago_em, 'YYYY-MM'), 0, valor_pago, 1
            from public.fin_titulos where status = 'pago' and pago_em between v_desde and v_ate) u
        group by obra_id, mes) x), '[]'::jsonb),
    -- vencidos e ainda em aberto (qualquer data)
    'atrasado', coalesce((select jsonb_agg(x) from (
        select obra_id, max(obra_nome) as obra_nome, sum(valor) as valor, count(*) as qtd
          from public.fin_titulos where status = 'aberto' and vencimento < current_date group by obra_id) x), '[]'::jsonb),
    -- pedidos aprovados ainda sem nota (ou com nota parcial): o que falta faturar
    'comprometido', coalesce((select jsonb_agg(x) from (
        select p.obra_id, max(p.obra_nome) as obra_nome, sum(greatest(p.valor_total - coalesce(f.faturado, 0), 0)) as valor, count(*) as qtd
          from public.compras_pedidos p
          left join (select pedido_id, sum(valor) as faturado from public.fin_titulos where status <> 'cancelado' and pedido_id is not null group by 1) f on f.pedido_id = p.id
         where p.status in ('aprovado', 'enviado', 'recebido_parcial') and p.valor_total - coalesce(f.faturado, 0) > 0.01
         group by p.obra_id) x), '[]'::jsonb));
end $$;

revoke execute on function public.fin_acesso(), public.fin_config_salvar(boolean, date, int), public.fin_gerar_da_nota(bigint),
  public.fin_titulo_baixar(bigint[], date, text, text, numeric, numeric, text), public.fin_titulo_estornar(bigint, text),
  public.fin_titulo_cancelar(bigint, text, boolean), public.fin_titulo_salvar(bigint, jsonb), public.fin_conferencia_lista(date),
  public.fin_conferencia_detalhe(bigint), public.fin_conferir(bigint, bigint, text, text), public.fin_fluxo(date, date) from public, anon;
grant execute on function public.fin_acesso() to authenticated;
grant execute on function public.fin_gestor() to authenticated;
grant execute on function public.fin_leitor() to authenticated;
grant execute on function public.fin_config_salvar(boolean, date, int) to authenticated;
grant execute on function public.fin_gerar_da_nota(bigint) to authenticated;
grant execute on function public.fin_titulo_baixar(bigint[], date, text, text, numeric, numeric, text) to authenticated;
grant execute on function public.fin_titulo_estornar(bigint, text) to authenticated;
grant execute on function public.fin_titulo_cancelar(bigint, text, boolean) to authenticated;
grant execute on function public.fin_titulo_salvar(bigint, jsonb) to authenticated;
grant execute on function public.fin_conferencia_lista(date) to authenticated;
grant execute on function public.fin_conferencia_detalhe(bigint) to authenticated;
grant execute on function public.fin_conferir(bigint, bigint, text, text) to authenticated;
grant execute on function public.fin_fluxo(date, date) to authenticated;

-- Notas que já estão no sistema e entram na regra (emitidas a partir da data inicial)
do $$ begin
  perform public.fin_gerar_titulos_nota(n.id) from public.fiscal_notas n
   where n.tem_xml and n.situacao = 'autorizada' and not exists (select 1 from public.fin_titulos t where t.nota_id = n.id);
end $$;

notify pgrst, 'reload schema';
