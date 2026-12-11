-- Compras · Fase 3: envio do pedido ao fornecedor, recebimento pela nota fiscal e liberação do módulo para a equipe.
--
-- Rodar DEPOIS de scripts/compras_fase1.sql e scripts/compras_fase2.sql, uma vez, no SQL Editor do Supabase
-- (projeto Estoque). Pode rodar de novo sem problema.
--
-- 1. Liberação: compras_config.liberado (desligado por padrão). Desligado, só o administrador usa o módulo, como até
--    agora. Ligado (o administrador liga em Configuração):
--      - compradores (setor Compras ou Frotas): solicitações, mesa, cotações, pedidos e fornecedores;
--      - aprovadores de centro de custo (compras_aprovadores): aprovação das SCs das suas obras;
--      - aprovadores de alçada (compras_alcada_aprovadores): aprovação dos pedidos;
--      - almoxarifado: recebimento dos pedidos na Entrada / Nota Fiscal.
--    Configuração (aprovadores, regras de grupo, alçadas e a própria liberação) continua só do administrador.
-- 2. Envio: pedido aprovado → "enviado" (pelo WhatsApp, com um link do pedido). Pelo link (pedido/?t=<token>) o
--    fornecedor vê o pedido e confirma o recebimento, informando a previsão de entrega.
-- 3. Recebimento: a nota é lançada na Entrada / Nota Fiscal a partir do pedido (ou vinculada depois). Cada linha
--    de entrada da nota abate um item do pedido (compras_pc_recebimentos); o banco confere obra, produto e data e
--    pega a quantidade da própria movimentação. Pedido vira "recebido em parte" / "recebido"; o item da SC vira
--    "recebido"; o faltante de requisição que originou o item é liberado para a separação.
--    Encerrar com saldo: o que não veio fica registrado (motivo) ou volta para a mesa de compras.

-- =====================================================================================================
-- Liberação e papéis
-- =====================================================================================================
alter table public.compras_config add column if not exists liberado boolean not null default false;

-- administrador ativo
create or replace function public.compras_admin()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Administrador')
    from public.profiles p where p.id = auth.uid() and p.ativo and p.papel = 'admin';
$$;

-- módulo liberado para a equipe?
create or replace function public.compras_liberado()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select liberado from public.compras_config where id = 1), false);
$$;

-- usuário ativo que pode usar o módulo de algum jeito (nome para o histórico)
create or replace function public.compras_usuario()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário')
    from public.profiles p where p.id = auth.uid() and p.ativo and (p.papel = 'admin' or public.compras_liberado());
$$;

-- Comprador: o administrador sempre; com o módulo liberado, setor Compras ou Frotas.
-- É a porta de todas as funções de compra das fases 1 e 2 (solicitação, mesa, cotação, pedido).
create or replace function public.compras_acesso()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário')
    from public.profiles p
   where p.id = auth.uid() and p.ativo
     and (p.papel = 'admin' or (public.compras_liberado() and p.setor in ('compras','frotas')));
$$;

-- Pode ler o módulo: comprador, aprovador de SC ou de pedido.
create or replace function public.compras_leitor()
returns boolean language sql stable security definer set search_path = public as $$
  select public.compras_acesso() is not null
      or (public.compras_usuario() is not null and (
            exists (select 1 from public.compras_aprovadores where usuario_id = auth.uid())
         or exists (select 1 from public.compras_alcada_aprovadores where usuario_id = auth.uid())));
$$;

-- Pode receber pedido (dar entrada pela nota): comprador ou almoxarifado.
create or replace function public.compras_pode_receber()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(public.compras_acesso(),
    (select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário') from public.profiles p
      where p.id = auth.uid() and p.ativo and public.compras_liberado() and p.setor = 'almoxarifado'));
$$;

-- Aprovador de SC: o administrador aprova qualquer obra; com o módulo liberado, o aprovador cadastrado na obra.
create or replace function public.compras_pode_aprovar(p_obra text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and p.ativo
                   and (p.papel = 'admin'
                        or (public.compras_liberado()
                            and exists (select 1 from public.compras_aprovadores a where a.obra_id = p_obra and a.usuario_id = p.id))));
$$;

-- O que o usuário pode fazer no módulo (para o menu e as abas do app)
create or replace function public.compras_meu_acesso()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'admin',     public.compras_admin() is not null,
    'liberado',  public.compras_liberado(),
    'comprador', public.compras_acesso() is not null,
    'aprov_sc',  public.compras_admin() is not null or (public.compras_usuario() is not null
                   and exists (select 1 from public.compras_aprovadores where usuario_id = auth.uid())),
    'aprov_pc',  public.compras_usuario() is not null
                   and exists (select 1 from public.compras_alcada_aprovadores where usuario_id = auth.uid()),
    'receber',   public.compras_pode_receber() is not null,
    'obras_sc',  coalesce((select jsonb_agg(obra_id) from public.compras_aprovadores where usuario_id = auth.uid()), '[]'::jsonb));
$$;

-- =====================================================================================================
-- Pedido: envio, link do fornecedor e recebimento
-- =====================================================================================================
alter table public.compras_pedidos drop constraint if exists compras_pedidos_status_check;
alter table public.compras_pedidos add constraint compras_pedidos_status_check
  check (status in ('rascunho','em_aprovacao','aprovado','reprovado','cancelado','enviado','recebido_parcial','recebido','encerrado'));
alter table public.compras_pedidos add column if not exists token uuid not null default gen_random_uuid();
create unique index if not exists compras_pedidos_token_un on public.compras_pedidos (token);
alter table public.compras_pedidos add column if not exists enviado_fornecedor_em  timestamptz;
alter table public.compras_pedidos add column if not exists enviado_fornecedor_por text;
alter table public.compras_pedidos add column if not exists confirmado_em          timestamptz;   -- fornecedor confirmou pelo link
alter table public.compras_pedidos add column if not exists confirmado_nome        text;
alter table public.compras_pedidos add column if not exists previsao_entrega       date;
alter table public.compras_pedidos add column if not exists confirmado_obs         text;
alter table public.compras_pedidos add column if not exists recebido_em            timestamptz;
alter table public.compras_pedidos add column if not exists encerrado_em           timestamptz;
alter table public.compras_pedidos add column if not exists motivo_encerramento    text;

create table if not exists public.compras_pc_recebimentos (
  id              bigint generated always as identity primary key,
  pedido_id       bigint      not null references public.compras_pedidos(id) on delete cascade,
  pedido_item_id  bigint      not null references public.compras_pedido_itens(id) on delete cascade,
  movimento_id    text        not null,
  nota_id         text,
  doc             text,
  quantidade      numeric     not null check (quantidade > 0),
  criado_por      uuid        default auth.uid(),
  criado_por_nome text,
  criado_em       timestamptz not null default now()
);
-- cada linha de entrada da nota abate um item de pedido só (não conta duas vezes)
create unique index if not exists compras_pc_receb_mov_un on public.compras_pc_recebimentos (movimento_id);
create index if not exists compras_pc_receb_pc_idx on public.compras_pc_recebimentos (pedido_id);

alter table public.compras_pc_recebimentos enable row level security;

-- Valida o vínculo: entrada por NF, mesma obra e produto do pedido, depois da aprovação, pedido em aberto.
-- A quantidade e o documento vêm da própria movimentação.
create or replace function public.compras_pc_receb_valida()
returns trigger language plpgsql security definer set search_path = public as $$
declare pc public.compras_pedidos%rowtype; it public.compras_pedido_itens%rowtype; m record;
begin
  select * into it from public.compras_pedido_itens where id = new.pedido_item_id;
  if not found then raise exception 'Item do pedido não encontrado.' using errcode = 'P0001'; end if;
  select * into pc from public.compras_pedidos where id = it.pedido_id;
  new.pedido_id := pc.id;
  if pc.status not in ('aprovado','enviado','recebido_parcial') then
    raise exception 'O pedido PC-% não está aguardando entrega.', lpad(pc.id::text,5,'0') using errcode = 'P0001'; end if;
  select mv.tipo, mv.nota_id, mv.obra, mv.code, mv.ts, mv.qty, mv.doc into m
    from public.movimentos_estoque mv where mv.id::text = new.movimento_id;
  if not found then raise exception 'Movimentação da nota não encontrada no banco.' using errcode = 'P0001'; end if;
  if m.tipo <> 'entrada' or m.nota_id is null then raise exception 'Só é possível vincular entrada por nota fiscal.' using errcode = 'P0001'; end if;
  if m.obra::text <> pc.obra_id then raise exception 'A nota entrou em outra obra (o pedido é de %).', coalesce(pc.obra_nome, pc.obra_id) using errcode = 'P0001'; end if;
  if m.code::text is distinct from it.code then raise exception 'A linha da nota é de outro produto (o item do pedido é %).', coalesce(it.descricao, it.code) using errcode = 'P0001'; end if;
  if m.ts < (extract(epoch from coalesce(pc.aprovado_em, pc.criado_em)) * 1000)::bigint - 86400000 then
    raise exception 'A nota foi lançada antes da aprovação do pedido.' using errcode = 'P0001'; end if;
  if coalesce(m.qty,0) <= 0 then raise exception 'Linha da nota sem quantidade.' using errcode = 'P0001'; end if;
  new.nota_id := m.nota_id::text;
  new.doc := coalesce(m.doc, new.doc);
  new.quantidade := m.qty;
  new.criado_por_nome := coalesce((select nome from public.profiles where id = auth.uid()), new.criado_por_nome);
  return new;
end $$;
drop trigger if exists trg_compras_pc_receb_valida on public.compras_pc_recebimentos;
create trigger trg_compras_pc_receb_valida before insert on public.compras_pc_recebimentos
  for each row execute function public.compras_pc_receb_valida();

-- Faltante de requisição recebido pelo pedido: libera para a separação (o mesmo que "Confirmar recebimento"
-- faz na aba Compras antiga). Não falha a entrada se as tabelas da requisição forem diferentes.
create or replace function public._compras_libera_faltante(p_sc_item bigint, p_qtd numeric)
returns void language plpgsql security definer set search_path = public as $$
declare si public.compras_solicitacao_itens%rowtype; cp record; ri record; v_falta numeric;
begin
  select * into si from public.compras_solicitacao_itens where id = p_sc_item;
  if not found or si.origem_tipo is distinct from 'requisicao' or si.origem_id is null or p_qtd <= 0 then return; end if;
  begin
    select * into cp from public.compras_pendentes where id = si.origem_id;
    if not found then return; end if;
    select * into ri from public.requisicao_itens_status where requisicao_id = cp.requisicao_id and code = cp.code limit 1;
    if found then
      v_falta := greatest(ri.quantidade_solicitada - ri.quantidade_separada - ri.quantidade_disponivel, 0);
      update public.requisicao_itens_status
         set quantidade_disponivel = quantidade_disponivel + least(p_qtd, v_falta),
             status = case when quantidade_separada + quantidade_disponivel + least(p_qtd, v_falta) >= quantidade_solicitada then 'disponivel' else status end,
             atualizado_em = now()
       where id = ri.id;
      -- faltante coberto: sai da lista "Compras" antiga (mesmo efeito de "Confirmar recebimento" lá)
      if ri.quantidade_separada + ri.quantidade_disponivel + least(p_qtd, v_falta) >= ri.quantidade_solicitada then
        update public.compras_pendentes set status = 'recebida', data_recebimento = now()
         where id = cp.id and status is distinct from 'recebida';
      end if;
    end if;
    if not exists (select 1 from public.requisicao_itens_status where requisicao_id = cp.requisicao_id and status = 'faltante') then
      update public.requisicoes set status = 'em_separacao' where id = cp.requisicao_id and status = 'aguardando_compra';
    end if;
  exception when undefined_table or undefined_column then null;
  end;
end $$;

-- Recalcula o pedido e os itens da SC a cada vínculo (ou quando a nota é excluída).
create or replace function public._compras_pc_recalcular(p_pc bigint)
returns void language plpgsql security definer set search_path = public as $$
declare pc public.compras_pedidos%rowtype; r record; v_tot int; v_ok int; v_alg int;
begin
  select * into pc from public.compras_pedidos where id = p_pc for update;
  if not found then return; end if;
  for r in select i.id, i.quantidade, i.sc_item_id, i.quantidade_recebida antes,
                  coalesce((select sum(x.quantidade) from public.compras_pc_recebimentos x where x.pedido_item_id = i.id), 0) receb
             from public.compras_pedido_itens i where i.pedido_id = p_pc loop
    update public.compras_pedido_itens set quantidade_recebida = r.receb where id = r.id;
    if r.sc_item_id is not null then
      if r.receb > r.antes then
        -- libera só o faltante que ainda não tinha chegado
        perform public._compras_libera_faltante(r.sc_item_id, least(r.receb, r.quantidade) - least(r.antes, r.quantidade));
      end if;
      update public.compras_solicitacao_itens
         set status = case when r.receb >= r.quantidade then 'recebido' else 'em_pedido' end, atualizado_em = now()
       where id = r.sc_item_id and status in ('em_pedido','recebido');
    end if;
  end loop;
  if pc.status in ('aprovado','enviado','recebido_parcial','recebido') then
    select count(*), count(*) filter (where quantidade_recebida >= quantidade), count(*) filter (where quantidade_recebida > 0)
      into v_tot, v_ok, v_alg from public.compras_pedido_itens where pedido_id = p_pc;
    update public.compras_pedidos
       set status = case when v_tot > 0 and v_ok = v_tot then 'recebido'
                         when v_alg > 0 then 'recebido_parcial'
                         when pc.enviado_fornecedor_em is not null then 'enviado' else 'aprovado' end,
           recebido_em = case when v_tot > 0 and v_ok = v_tot then coalesce(recebido_em, now()) end,
           atualizado_em = now()
     where id = p_pc;
  end if;
end $$;

create or replace function public.compras_pc_receb_atualiza()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public._compras_pc_recalcular(coalesce(new.pedido_id, old.pedido_id));
  return null;
end $$;
drop trigger if exists trg_compras_pc_receb_atualiza on public.compras_pc_recebimentos;
create trigger trg_compras_pc_receb_atualiza after insert or delete on public.compras_pc_recebimentos
  for each row execute function public.compras_pc_receb_atualiza();

-- Nota excluída (movimentação apagada) → some o vínculo e o pedido é recalculado
create or replace function public.compras_pc_mov_excluido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.compras_pc_recebimentos where movimento_id = old.id::text;
  return old;
end $$;
drop trigger if exists trg_compras_pc_mov_excluido on public.movimentos_estoque;
create trigger trg_compras_pc_mov_excluido after delete on public.movimentos_estoque
  for each row execute function public.compras_pc_mov_excluido();

-- Vincular linhas de nota já lançadas aos itens do pedido. p_links: [{ pedido_item_id, movimento_id }]
create or replace function public.compras_pc_vincular_nota(p_pc bigint, p_links jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_pode_receber(); x jsonb; v_n int := 0; v_docs text; pc public.compras_pedidos%rowtype;
begin
  if v_nome is null then raise exception 'Sem permissão para receber pedidos de compra.' using errcode = 'P0001'; end if;
  select * into pc from public.compras_pedidos where id = p_pc;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_links,'[]'::jsonb)) loop
    if not exists (select 1 from public.compras_pedido_itens where id = (x->>'pedido_item_id')::bigint and pedido_id = p_pc) then
      raise exception 'Item não pertence ao pedido.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.compras_pc_recebimentos where movimento_id = x->>'movimento_id') then continue; end if;
    insert into public.compras_pc_recebimentos (pedido_id, pedido_item_id, movimento_id, criado_por_nome)
    values (p_pc, (x->>'pedido_item_id')::bigint, x->>'movimento_id', v_nome);
    v_n := v_n + 1;
  end loop;
  if v_n > 0 then
    select string_agg(distinct doc, ', ') into v_docs from public.compras_pc_recebimentos where pedido_id = p_pc;
    perform public._compras_evento2(null, null, p_pc, 'recebimento', v_n || ' linha(s) de nota vinculada(s) · ' || coalesce(v_docs,''), v_nome);
  end if;
  select * into pc from public.compras_pedidos where id = p_pc;
  return jsonb_build_object('vinculados', v_n, 'status', pc.status);
end $$;

-- Pedidos aguardando entrega numa obra (para a Entrada / Nota Fiscal), com o pendente de cada item.
create or replace function public.compras_pc_a_receber(p_obra text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if public.compras_pode_receber() is null then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', p.id, 'fornecedor_nome', p.fornecedor_nome, 'fornecedor_cnpj', p.fornecedor_cnpj,
             'obra_id', p.obra_id, 'obra_nome', p.obra_nome, 'status', p.status, 'valor_total', p.valor_total, 'previsao_entrega', p.previsao_entrega,
             'aprovado_em', p.aprovado_em, 'empresa_faturada', p.empresa_faturada,
             'itens', (select jsonb_agg(jsonb_build_object('id', i.id, 'code', i.code, 'descricao', i.descricao, 'unidade', i.unidade,
                         'quantidade', i.quantidade, 'recebida', i.quantidade_recebida, 'valor_unitario', i.valor_unitario) order by i.id)
                         from public.compras_pedido_itens i where i.pedido_id = p.id))
             order by p.id)
      from public.compras_pedidos p
     where p.status in ('aprovado','enviado','recebido_parcial') and (p_obra is null or p.obra_id = p_obra)), '[]'::jsonb);
end $$;

-- Pedido aprovado foi enviado ao fornecedor (WhatsApp / e-mail / PDF)
create or replace function public.compras_pc_enviar_fornecedor(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_st text;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select status into v_st from public.compras_pedidos where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if v_st not in ('aprovado','enviado','recebido_parcial') then raise exception 'Só pedido aprovado pode ir para o fornecedor.' using errcode = 'P0001'; end if;
  update public.compras_pedidos set status = case when status = 'aprovado' then 'enviado' else status end,
         enviado_fornecedor_em = coalesce(enviado_fornecedor_em, now()), enviado_fornecedor_por = coalesce(enviado_fornecedor_por, v_nome), atualizado_em = now()
   where id = p_id;
  perform public._compras_evento2(null, null, p_id, 'enviado_fornecedor', 'Pedido enviado ao fornecedor', v_nome);
end $$;

-- Encerrar com saldo: o que não veio fica registrado (motivo) e, se p_volta_mesa, volta para a mesa de compras.
create or replace function public.compras_pc_encerrar(p_id bigint, p_motivo text, p_volta_mesa boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); pc public.compras_pedidos%rowtype; r record; v_volta int := 0; v_sc public.compras_solicitacao_itens%rowtype;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo do encerramento.' using errcode = 'P0001'; end if;
  select * into pc from public.compras_pedidos where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if pc.status not in ('aprovado','enviado','recebido_parcial') then raise exception 'Só pedido aguardando entrega pode ser encerrado.' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.compras_pc_recebimentos where pedido_id = p_id) then
    raise exception 'Nada foi recebido neste pedido: use Cancelar pedido.' using errcode = 'P0001'; end if;
  for r in select * from public.compras_pedido_itens where pedido_id = p_id and quantidade_recebida < quantidade loop
    if r.sc_item_id is null then continue; end if;
    select * into v_sc from public.compras_solicitacao_itens where id = r.sc_item_id for update;
    if p_volta_mesa then
      insert into public.compras_solicitacao_itens (solicitacao_id, obra_id, ordem, code, descricao, unidade, grupo, quantidade, quantidade_aprovada,
             valor_unit_estimado, observacao, origem_tipo, origem_id, origem_ref, status, motivo, comprador_id, comprador_nome, distribuido_em,
             distribuido_auto, aprovado_em)
      values (v_sc.solicitacao_id, v_sc.obra_id, v_sc.ordem, v_sc.code, v_sc.descricao, v_sc.unidade, v_sc.grupo, r.quantidade - r.quantidade_recebida,
             r.quantidade - r.quantidade_recebida, v_sc.valor_unit_estimado, v_sc.observacao, null, null,
             btrim(coalesce(v_sc.origem_ref,'') || ' (saldo PC-' || lpad(p_id::text,5,'0') || ')'), 'aprovado',
             'Saldo não entregue no PC-' || lpad(p_id::text,5,'0') || ': ' || btrim(p_motivo), v_sc.comprador_id, v_sc.comprador_nome,
             v_sc.distribuido_em, v_sc.distribuido_auto, v_sc.aprovado_em);
      v_volta := v_volta + 1;
    end if;
    update public.compras_solicitacao_itens
       set status = case when r.quantidade_recebida > 0 then 'recebido' else 'cancelado' end,
           quantidade_aprovada = case when r.quantidade_recebida > 0 then r.quantidade_recebida else quantidade_aprovada end,
           motivo = coalesce(motivo || ' · ', '') || 'Encerrado no PC-' || lpad(p_id::text,5,'0') || ': ' || btrim(p_motivo), atualizado_em = now()
     where id = r.sc_item_id;
  end loop;
  update public.compras_pedidos set status = 'encerrado', encerrado_em = now(), motivo_encerramento = btrim(p_motivo), atualizado_em = now() where id = p_id;
  perform public._compras_evento2(null, null, p_id, 'encerrado', 'Encerrado com saldo não entregue: ' || btrim(p_motivo) ||
    case when v_volta > 0 then ' (' || v_volta || ' saldo(s) voltaram para a mesa)' else '' end, v_nome);
  return jsonb_build_object('voltaram', v_volta);
end $$;

-- Cancelar: só antes de qualquer recebimento (depois, use Encerrar).
create or replace function public.compras_pc_cancelar(p_id bigint, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_st text; r record;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo do cancelamento.' using errcode = 'P0001'; end if;
  select status into v_st from public.compras_pedidos where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if v_st in ('cancelado','recebido','encerrado') then raise exception 'Este pedido não pode mais ser cancelado.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.compras_pc_recebimentos where pedido_id = p_id) then
    raise exception 'Já há nota recebida neste pedido: use Encerrar com saldo.' using errcode = 'P0001'; end if;
  update public.compras_solicitacao_itens i set status = 'aprovado', atualizado_em = now()
    from public.compras_pedido_itens pi where pi.pedido_id = p_id and pi.sc_item_id = i.id and i.status = 'em_pedido';
  for r in select distinct i.solicitacao_id s from public.compras_pedido_itens pi join public.compras_solicitacao_itens i on i.id = pi.sc_item_id where pi.pedido_id = p_id loop
    perform public._compras_evento2(r.s, null, null, 'volta_mesa', 'PC-' || lpad(p_id::text,5,'0') || ' cancelado: itens voltaram para a mesa', v_nome);
  end loop;
  update public.compras_pedidos set status = 'cancelado', nivel_atual = null, motivo = btrim(p_motivo), atualizado_em = now() where id = p_id;
  perform public._compras_evento2(null, null, p_id, 'cancelado', 'Cancelado: ' || btrim(p_motivo), v_nome);
end $$;

-- =====================================================================================================
-- Página do pedido para o fornecedor (sem login, pelo token do pedido)
-- =====================================================================================================
create or replace function public.compras_portal_pedido(p_token uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare pc public.compras_pedidos%rowtype;
begin
  select * into pc from public.compras_pedidos where token = p_token;
  if not found or pc.status not in ('enviado','recebido_parcial','recebido','encerrado','aprovado') then
    return jsonb_build_object('erro', 'Pedido não encontrado. Confira o link recebido.'); end if;
  return jsonb_build_object(
    'pedido', jsonb_build_object('numero', pc.id, 'status', pc.status, 'fornecedor', pc.fornecedor_nome, 'empresa', pc.empresa_faturada,
      'obra', pc.obra_nome, 'local_entrega', pc.local_entrega, 'condicao_pagamento', pc.condicao_pagamento, 'prazo_entrega', pc.prazo_entrega,
      'frete', pc.frete, 'valor_itens', pc.valor_itens, 'valor_total', pc.valor_total, 'observacao', pc.observacao, 'aprovado_em', pc.aprovado_em,
      'cotacao', pc.cotacao_id, 'confirmado_em', pc.confirmado_em, 'confirmado_nome', pc.confirmado_nome, 'previsao_entrega', pc.previsao_entrega,
      'confirmado_obs', pc.confirmado_obs, 'comprador', pc.criado_por_nome,
      'comprador_telefone', (select comprador_telefone from public.compras_cotacoes where id = pc.cotacao_id)),
    'itens', coalesce((select jsonb_agg(jsonb_build_object('descricao', i.descricao, 'code', i.code, 'unidade', i.unidade, 'marca', i.marca,
               'quantidade', i.quantidade, 'valor_unitario', i.valor_unitario, 'valor_total', i.valor_total, 'recebida', i.quantidade_recebida) order by i.id)
               from public.compras_pedido_itens i where i.pedido_id = pc.id), '[]'::jsonb));
end $$;

create or replace function public.compras_portal_pedido_confirmar(p_token uuid, p_dados jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pc public.compras_pedidos%rowtype; v_prev date; v_nome text;
begin
  select * into pc from public.compras_pedidos where token = p_token for update;
  if not found or pc.status not in ('enviado','recebido_parcial','aprovado') then
    return jsonb_build_object('erro', 'Este pedido não está aguardando confirmação.'); end if;
  v_nome := left(nullif(btrim(p_dados->>'nome'),''), 120);
  if v_nome is null then return jsonb_build_object('erro', 'Informe o nome de quem confirma.'); end if;
  begin v_prev := nullif(p_dados->>'previsao_entrega','')::date; exception when others then return jsonb_build_object('erro', 'Data de previsão inválida.'); end;
  if v_prev is null then return jsonb_build_object('erro', 'Informe a previsão de entrega.'); end if;
  if v_prev < current_date then return jsonb_build_object('erro', 'A previsão de entrega não pode ser anterior a hoje.'); end if;
  update public.compras_pedidos set confirmado_em = now(), confirmado_nome = v_nome, previsao_entrega = v_prev,
         confirmado_obs = left(nullif(btrim(p_dados->>'observacao'),''), 500), atualizado_em = now()
   where id = pc.id;
  perform public._compras_evento2(null, null, pc.id, 'confirmado', 'Fornecedor confirmou o pedido (' || v_nome || '), previsão ' || to_char(v_prev, 'DD/MM/YYYY'), v_nome);
  return jsonb_build_object('ok', true);
end $$;

-- =====================================================================================================
-- Aprovações abertas a quem não é comprador: SC (aprovador do centro de custo) e pedido (aprovador da alçada).
-- Mesmo código das fases 1 e 2, trocando a porta de entrada por compras_usuario().
-- =====================================================================================================
create or replace function public.compras_sc_decidir(p_id bigint, p_acao text, p_motivo text, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_usuario();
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

create or replace function public.compras_pc_decidir(p_id bigint, p_acao text, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_usuario(); pc public.compras_pedidos%rowtype; a public.compras_alcadas%rowtype; cfg public.compras_config%rowtype;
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

-- =====================================================================================================
-- RLS: leitura para quem participa; configuração só do administrador
-- =====================================================================================================
do $$
declare t text;
begin
  foreach t in array array['compras_aprovadores','compras_comprador_grupos','compras_solicitacoes','compras_solicitacao_itens','compras_eventos',
                           'compras_fornecedores','compras_cotacoes','compras_cotacao_itens','compras_cotacao_item_scs','compras_cotacao_convites',
                           'compras_cotacao_respostas','compras_config','compras_alcadas','compras_alcada_aprovadores','compras_pedidos',
                           'compras_pedido_itens','compras_pedido_aprovacoes','compras_pc_recebimentos'] loop
    execute format('drop policy if exists "compras: leitura" on public.%I', t);
    execute format('create policy "compras: leitura" on public.%I for select to authenticated using (public.compras_leitor())', t);
  end loop;
  foreach t in array array['compras_aprovadores','compras_comprador_grupos','compras_config','compras_alcadas','compras_alcada_aprovadores'] loop
    execute format('drop policy if exists "compras: configurar" on public.%I', t);
    execute format('create policy "compras: configurar" on public.%I for all to authenticated using (public.compras_admin() is not null) with check (public.compras_admin() is not null)', t);
  end loop;
  -- fornecedores: o comprador cadastra
  drop policy if exists "compras: configurar" on public.compras_fornecedores;
  create policy "compras: configurar" on public.compras_fornecedores for all to authenticated
    using (public.compras_acesso() is not null) with check (public.compras_acesso() is not null);
end $$;

-- =====================================================================================================
-- Permissões
-- =====================================================================================================
revoke all on function public._compras_libera_faltante(bigint, numeric) from public, anon, authenticated;
revoke all on function public._compras_pc_recalcular(bigint) from public, anon, authenticated;
revoke all on function public.compras_portal_pedido(uuid) from public;
revoke all on function public.compras_portal_pedido_confirmar(uuid, jsonb) from public;
grant execute on function public.compras_portal_pedido(uuid) to anon, authenticated;
grant execute on function public.compras_portal_pedido_confirmar(uuid, jsonb) to anon, authenticated;
do $$
declare f text;
begin
  foreach f in array array['compras_admin()','compras_liberado()','compras_usuario()','compras_acesso()','compras_leitor()','compras_pode_receber()',
    'compras_pode_aprovar(text)','compras_meu_acesso()','compras_pc_vincular_nota(bigint, jsonb)','compras_pc_a_receber(text)',
    'compras_pc_enviar_fornecedor(bigint)','compras_pc_encerrar(bigint, text, boolean)','compras_pc_cancelar(bigint, text)',
    'compras_sc_decidir(bigint, text, text, jsonb)','compras_pc_decidir(bigint, text, text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;
