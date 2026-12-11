-- Correção: "DELETE requires a WHERE clause" ao gerar pedidos de compra.
-- O Supabase bloqueia DELETE sem WHERE (extensão safeupdate); as funções abaixo
-- limpavam tabelas temporárias com "delete from tabela;". Agora usam "where true".
-- Seguro rodar mais de uma vez.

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

create or replace function public.compras_distribuir_auto()
returns integer language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_distribuidor(); v_n int; r record;
begin
  if v_nome is null then raise exception 'Só quem distribui a mesa pode aplicar as regras de grupo.' using errcode = 'P0001'; end if;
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

notify pgrst, 'reload schema';
