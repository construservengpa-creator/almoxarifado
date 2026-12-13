-- Compras · Pedido de compra: vincular nota já lançada com OUTRO produto do cadastro
--
-- Caso real: a NF entrou com o item cadastrado como produto novo (ex.: "OLEO DIESEL MARITIMO", código 239)
-- em vez de ligado ao insumo do pedido ("DIESEL MARÍTIMO", 789995710717). Como o vínculo nota × pedido exigia
-- o mesmo código, o pedido ficava "Pendente" para sempre.
--
-- Agora, no "Vincular nota já lançada", quem recebe pode marcar uma entrada de outro produto como sendo do
-- item do pedido, confirmando a divergência e a quantidade (na unidade do pedido). Fica registrado em
-- compras_pc_recebimentos.produto_divergente e no histórico do pedido. As demais regras continuam:
-- entrada por NF, mesma obra, depois da aprovação, pedido aguardando entrega.
--
-- Rodar uma vez no SQL Editor do Supabase do Estoque. Pode rodar de novo sem problema.

alter table public.compras_pc_recebimentos add column if not exists produto_divergente boolean not null default false;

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
  -- mesmo produto: marca como não divergente; outro produto só com confirmação explícita
  if m.code::text is not distinct from it.code then
    new.produto_divergente := false;
  elsif not coalesce(new.produto_divergente, false) then
    raise exception 'A linha da nota é de outro produto (o item do pedido é %).', coalesce(it.descricao, it.code) using errcode = 'P0001';
  end if;
  if m.ts < (extract(epoch from coalesce(pc.aprovado_em, pc.criado_em)) * 1000)::bigint - 86400000 then
    raise exception 'A nota foi lançada antes da aprovação do pedido.' using errcode = 'P0001'; end if;
  if coalesce(m.qty,0) <= 0 then raise exception 'Linha da nota sem quantidade.' using errcode = 'P0001'; end if;
  new.nota_id := m.nota_id::text;
  new.doc := coalesce(m.doc, new.doc);
  -- mesmo produto: a quantidade é a da nota. Produto divergente: a informada (unidade do pedido), senão a da nota.
  new.quantidade := case when new.produto_divergente and coalesce(new.quantidade,0) > 0 then new.quantidade else m.qty end;
  new.criado_por_nome := coalesce((select nome from public.profiles where id = auth.uid()), new.criado_por_nome);
  return new;
end $$;

-- p_links: [{ pedido_item_id, movimento_id, divergente?: bool, quantidade?: numeric }]
create or replace function public.compras_pc_vincular_nota(p_pc bigint, p_links jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_pode_receber(); x jsonb; v_n int := 0; v_div int := 0; v_docs text;
        pc public.compras_pedidos%rowtype; v_dv boolean;
begin
  if v_nome is null then raise exception 'Sem permissão para receber pedidos de compra.' using errcode = 'P0001'; end if;
  select * into pc from public.compras_pedidos where id = p_pc;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_links,'[]'::jsonb)) loop
    if not exists (select 1 from public.compras_pedido_itens where id = (x->>'pedido_item_id')::bigint and pedido_id = p_pc) then
      raise exception 'Item não pertence ao pedido.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.compras_pc_recebimentos where movimento_id = x->>'movimento_id') then continue; end if;
    v_dv := coalesce((x->>'divergente')::boolean, false);
    insert into public.compras_pc_recebimentos (pedido_id, pedido_item_id, movimento_id, criado_por_nome, produto_divergente, quantidade)
    values (p_pc, (x->>'pedido_item_id')::bigint, x->>'movimento_id', v_nome, v_dv,
            case when v_dv then nullif((x->>'quantidade')::numeric, 0) else null end)
    returning produto_divergente into v_dv;
    v_n := v_n + 1;
    if v_dv then v_div := v_div + 1; end if;
  end loop;
  if v_n > 0 then
    select string_agg(distinct doc, ', ') into v_docs from public.compras_pc_recebimentos where pedido_id = p_pc;
    perform public._compras_evento2(null, null, p_pc, 'recebimento',
      v_n || ' linha(s) de nota vinculada(s)'
      || case when v_div > 0 then ' (' || v_div || ' com produto diferente do pedido, confirmado por quem recebeu)' else '' end
      || ' · ' || coalesce(v_docs,''), v_nome);
  end if;
  select * into pc from public.compras_pedidos where id = p_pc;
  return jsonb_build_object('vinculados', v_n, 'divergentes', v_div, 'status', pc.status);
end $$;

notify pgrst, 'reload schema';
