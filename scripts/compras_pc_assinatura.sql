-- Compras · assinatura eletrônica no pedido de compra
-- O aceite do fornecedor pela página do pedido (link exclusivo) passa a registrar, além do nome e da data/hora:
-- cargo, a declaração de aceite e o IP/navegador de onde veio a confirmação. Comprador e aprovadores já
-- assinam como usuários autenticados (envio para aprovação e aprovação de cada alçada).
-- Seguro rodar mais de uma vez.

alter table public.compras_pedidos add column if not exists confirmado_cargo  text;
alter table public.compras_pedidos add column if not exists confirmado_aceite boolean not null default false;
alter table public.compras_pedidos add column if not exists confirmado_ip     text;
alter table public.compras_pedidos add column if not exists confirmado_ua     text;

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
      'confirmado_obs', pc.confirmado_obs, 'confirmado_cargo', pc.confirmado_cargo, 'comprador', pc.criado_por_nome,
      'comprador_telefone', (select comprador_telefone from public.compras_cotacoes where id = pc.cotacao_id)),
    'itens', coalesce((select jsonb_agg(jsonb_build_object('descricao', i.descricao, 'code', i.code, 'unidade', i.unidade, 'marca', i.marca,
               'quantidade', i.quantidade, 'valor_unitario', i.valor_unitario, 'valor_total', i.valor_total, 'recebida', i.quantidade_recebida) order by i.id)
               from public.compras_pedido_itens i where i.pedido_id = pc.id), '[]'::jsonb));
end $$;

create or replace function public.compras_portal_pedido_confirmar(p_token uuid, p_dados jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pc public.compras_pedidos%rowtype; v_prev date; v_nome text; v_cargo text; v_h json; v_ip text; v_ua text;
begin
  select * into pc from public.compras_pedidos where token = p_token for update;
  if not found or pc.status not in ('enviado','recebido_parcial','aprovado') then
    return jsonb_build_object('erro', 'Este pedido não está aguardando confirmação.'); end if;
  v_nome := left(nullif(btrim(p_dados->>'nome'),''), 120);
  if v_nome is null then return jsonb_build_object('erro', 'Informe o nome de quem confirma.'); end if;
  v_cargo := left(nullif(btrim(p_dados->>'cargo'),''), 80);
  if coalesce((p_dados->>'aceite')::boolean, false) is not true then
    return jsonb_build_object('erro', 'Marque a declaração de aceite do pedido.'); end if;
  begin v_prev := nullif(p_dados->>'previsao_entrega','')::date; exception when others then return jsonb_build_object('erro', 'Data de previsão inválida.'); end;
  if v_prev is null then return jsonb_build_object('erro', 'Informe a previsão de entrega.'); end if;
  if v_prev < current_date then return jsonb_build_object('erro', 'A previsão de entrega não pode ser anterior a hoje.'); end if;
  begin v_h := nullif(current_setting('request.headers', true), '')::json; exception when others then v_h := null; end;
  v_ip := left(btrim(split_part(coalesce(v_h->>'x-forwarded-for', v_h->>'x-real-ip', ''), ',', 1)), 64);
  v_ua := left(coalesce(v_h->>'user-agent', ''), 300);
  update public.compras_pedidos set confirmado_em = now(), confirmado_nome = v_nome, confirmado_cargo = v_cargo, confirmado_aceite = true,
         confirmado_ip = nullif(v_ip,''), confirmado_ua = nullif(v_ua,''), previsao_entrega = v_prev,
         confirmado_obs = left(nullif(btrim(p_dados->>'observacao'),''), 500), atualizado_em = now()
   where id = pc.id;
  perform public._compras_evento2(null, null, pc.id, 'confirmado', 'Fornecedor confirmou e assinou o pedido (' || v_nome ||
    coalesce(', ' || v_cargo, '') || '), previsão ' || to_char(v_prev, 'DD/MM/YYYY'), v_nome);
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.compras_portal_pedido(uuid) from public;
revoke all on function public.compras_portal_pedido_confirmar(uuid, jsonb) from public;
grant execute on function public.compras_portal_pedido(uuid) to anon, authenticated;
grant execute on function public.compras_portal_pedido_confirmar(uuid, jsonb) to anon, authenticated;

notify pgrst, 'reload schema';
