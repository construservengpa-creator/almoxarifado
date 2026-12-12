-- Compras · reprogramar a data de entrega
-- 1. Solicitação (SC) ainda sem pedido: o comprador registra uma nova data prevista para a obra receber o
--    material, com motivo. O alerta "Obra já precisava do material" usa a data reprogramada (quando houver)
--    e conta só os itens que ainda não viraram pedido.
--    Item com pedido de compra emitido passa a ser acompanhado pelo pedido (previsão de entrega e alerta
--    "Entrega atrasada"); a reprogramação desses itens é feita no pedido.
-- 2. Pedido de compra (PC): o comprador reprograma a previsão de entrega (ex.: nova data informada pelo
--    fornecedor), com motivo. O alerta "Entrega atrasada" segue a nova previsão.
-- Cada reprogramação fica no histórico. Seguro rodar mais de uma vez.

alter table public.compras_solicitacoes add column if not exists data_reprogramada      date;
alter table public.compras_solicitacoes add column if not exists reprogramada_motivo    text;
alter table public.compras_solicitacoes add column if not exists reprogramada_em        timestamptz;
alter table public.compras_solicitacoes add column if not exists reprogramada_por_nome  text;

create or replace function public.compras_sc_reprogramar(p_id bigint, p_data date, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); s public.compras_solicitacoes%rowtype; v_mot text := left(nullif(btrim(p_motivo),''), 500);
  hoje date := (now() at time zone 'America/Belem')::date;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into s from public.compras_solicitacoes where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada.' using errcode = 'P0001'; end if;
  if s.status not in ('aguardando_aprovacao','aprovada','aprovada_parcial') then
    raise exception 'Só dá para reprogramar uma solicitação em andamento.' using errcode = 'P0001'; end if;
  if p_data is null then raise exception 'Informe a nova data.' using errcode = 'P0001'; end if;
  if p_data < hoje then raise exception 'A nova data não pode ser anterior a hoje.' using errcode = 'P0001'; end if;
  if v_mot is null then raise exception 'Informe o motivo da reprogramação.' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.compras_solicitacao_itens where solicitacao_id = p_id and status in ('aguardando','aprovado','em_cotacao')) then
    raise exception 'Os itens pendentes desta solicitação já estão em pedido de compra: reprograme a entrega no pedido.' using errcode = 'P0001'; end if;
  update public.compras_solicitacoes set data_reprogramada = p_data, reprogramada_motivo = v_mot, reprogramada_em = now(),
         reprogramada_por_nome = v_nome where id = p_id;
  perform public._compras_evento2(p_id, null, null, 'reprogramada', 'Entrega reprogramada para ' || to_char(p_data, 'DD/MM/YYYY') ||
    ' (era ' || to_char(coalesce(s.data_reprogramada, s.data_necessidade), 'DD/MM/YYYY') || '). Motivo: ' || v_mot, v_nome);
  return jsonb_build_object('ok', true, 'data', p_data);
end $$;

create or replace function public.compras_pc_reprogramar(p_id bigint, p_data date, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); pc public.compras_pedidos%rowtype; v_mot text := left(nullif(btrim(p_motivo),''), 500);
  hoje date := (now() at time zone 'America/Belem')::date;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into pc from public.compras_pedidos where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if pc.status not in ('aprovado','enviado','recebido_parcial') then
    raise exception 'Só dá para reprogramar a entrega de um pedido aprovado e ainda não recebido.' using errcode = 'P0001'; end if;
  if p_data is null then raise exception 'Informe a nova data.' using errcode = 'P0001'; end if;
  if p_data < hoje then raise exception 'A nova data não pode ser anterior a hoje.' using errcode = 'P0001'; end if;
  if v_mot is null then raise exception 'Informe o motivo da reprogramação.' using errcode = 'P0001'; end if;
  update public.compras_pedidos set previsao_entrega = p_data, atualizado_em = now() where id = p_id;
  perform public._compras_evento2(null, null, p_id, 'reprogramado', 'Previsão de entrega reprogramada para ' || to_char(p_data, 'DD/MM/YYYY') ||
    coalesce(' (era ' || to_char(pc.previsao_entrega, 'DD/MM/YYYY') || ')', '') || '. Motivo: ' || v_mot, v_nome);
  return jsonb_build_object('ok', true, 'data', p_data);
end $$;

revoke all on function public.compras_sc_reprogramar(bigint, date, text) from public, anon;
revoke all on function public.compras_pc_reprogramar(bigint, date, text) from public, anon;
grant execute on function public.compras_sc_reprogramar(bigint, date, text) to authenticated;
grant execute on function public.compras_pc_reprogramar(bigint, date, text) to authenticated;

-- Alertas: "Obra já precisava do material" usa a data reprogramada e conta só itens sem pedido emitido
-- (item em pedido é acompanhado pelo próprio pedido: "Entrega atrasada", "sem confirmação" etc.).
create or replace function public.compras_alertas()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare cfg public.compras_config%rowtype; v jsonb := '[]'::jsonb; hoje date := (now() at time zone 'America/Belem')::date;
begin
  if public.compras_acesso() is null then return '[]'::jsonb; end if;  -- alertas: compradores e administrador
  select * into cfg from public.compras_config where id = 1;

  -- pedido com previsão de entrega vencida
  v := v || coalesce((select jsonb_agg(jsonb_build_object('tipo','pc_atrasado','nivel','alto','ref','pc','id',p.id,'obra',p.obra_nome,
          'titulo','Entrega atrasada','detalhe',p.fornecedor_nome || ' · previsão ' || public._compras_dt(p.previsao_entrega) ||
            case when p.status = 'recebido_parcial' then ' · recebido em parte' else '' end,
          'dias', hoje - p.previsao_entrega, 'valor', p.valor_total, 'telefone', p.fornecedor_telefone, 'token', p.token, 'comprador', p.criado_por_nome)
          order by p.previsao_entrega)
     from public.compras_pedidos p
    where p.status in ('aprovado','enviado','recebido_parcial') and p.previsao_entrega < hoje), '[]'::jsonb);

  -- aprovado e ainda não foi para o fornecedor
  v := v || coalesce((select jsonb_agg(jsonb_build_object('tipo','pc_nao_enviado','nivel','medio','ref','pc','id',p.id,'obra',p.obra_nome,
          'titulo','Aprovado e não enviado ao fornecedor','detalhe',p.fornecedor_nome || ' · aprovado em ' || public._compras_dt(p.aprovado_em),
          'dias', hoje - (p.aprovado_em at time zone 'America/Belem')::date, 'valor', p.valor_total, 'comprador', p.criado_por_nome)
          order by p.aprovado_em)
     from public.compras_pedidos p
    where p.status = 'aprovado' and p.enviado_fornecedor_em is null and p.aprovado_em < now() - interval '1 day'), '[]'::jsonb);

  -- enviado e o fornecedor não confirmou
  v := v || coalesce((select jsonb_agg(jsonb_build_object('tipo','pc_sem_confirmacao','nivel','medio','ref','pc','id',p.id,'obra',p.obra_nome,
          'titulo','Fornecedor não confirmou','detalhe',p.fornecedor_nome || ' · enviado em ' || public._compras_dt(p.enviado_fornecedor_em),
          'dias', hoje - (p.enviado_fornecedor_em at time zone 'America/Belem')::date, 'valor', p.valor_total,
          'telefone', p.fornecedor_telefone, 'token', p.token, 'comprador', p.criado_por_nome)
          order by p.enviado_fornecedor_em)
     from public.compras_pedidos p
    where p.status in ('enviado','recebido_parcial') and p.confirmado_em is null and p.previsao_entrega is null
      and p.enviado_fornecedor_em < now() - make_interval(days => cfg.alerta_dias_confirmacao)), '[]'::jsonb);

  -- pedido parado numa alçada
  v := v || coalesce((select jsonb_agg(jsonb_build_object('tipo','pc_aprovacao_parada','nivel','medio','ref','pc','id',p.id,'obra',p.obra_nome,
          'titulo','Pedido parado na aprovação','detalhe',p.fornecedor_nome || ' · ' || coalesce(a.nome, 'alçada ' || p.nivel_atual) ||
            coalesce(' (' || (select string_agg(x.usuario_nome, ', ') from public.compras_alcada_aprovadores x where x.nivel = p.nivel_atual) || ')', ''),
          'dias', hoje - (p.atualizado_em at time zone 'America/Belem')::date, 'valor', p.valor_total, 'comprador', p.criado_por_nome)
          order by p.atualizado_em)
     from public.compras_pedidos p left join public.compras_alcadas a on a.nivel = p.nivel_atual
    where p.status = 'em_aprovacao' and p.atualizado_em < now() - make_interval(days => cfg.alerta_dias_aprovacao)), '[]'::jsonb);

  -- solicitação parada na aprovação
  v := v || coalesce((select jsonb_agg(jsonb_build_object('tipo','sc_aprovacao_parada','nivel','medio','ref','sc','id',s.id,'obra',s.obra_nome,
          'titulo','Solicitação parada na aprovação','detalhe',coalesce(s.solicitado_por_nome,'') || ' · aprovador: ' ||
            coalesce((select string_agg(x.usuario_nome, ', ') from public.compras_aprovadores x where x.obra_id = s.obra_id), 'só o administrador'),
          'dias', hoje - (s.enviado_em at time zone 'America/Belem')::date, 'valor', s.valor_estimado)
          order by s.enviado_em)
     from public.compras_solicitacoes s
    where s.status = 'aguardando_aprovacao' and s.enviado_em < now() - make_interval(days => cfg.alerta_dias_aprovacao)), '[]'::jsonb);

  -- itens aprovados parados na mesa (por comprador)
  v := v || coalesce((select jsonb_agg(jsonb_build_object('tipo','mesa_parada','nivel','medio','ref','mesa','id',null,'obra',null,
          'titulo','Itens parados na mesa de compras','detalhe', g.n || ' item(ns) · ' || coalesce(g.comprador, 'sem comprador'),
          'dias', g.dias, 'comprador', g.comprador) order by g.dias desc)
     from (select i.comprador_nome comprador, count(*) n, max(hoje - (coalesce(i.distribuido_em, i.aprovado_em, i.atualizado_em) at time zone 'America/Belem')::date) dias
             from public.compras_solicitacao_itens i
            where i.status = 'aprovado' and coalesce(i.distribuido_em, i.aprovado_em, i.atualizado_em) < now() - make_interval(days => cfg.alerta_dias_mesa)
            group by i.comprador_nome) g), '[]'::jsonb);

  -- data de necessidade da obra vencida com item ainda não recebido (por solicitação)
  v := v || coalesce((select jsonb_agg(jsonb_build_object('tipo','necessidade_vencida','nivel','alto','ref','sc','id',g.id,'obra',g.obra_nome,
          'titulo','Obra já precisava do material','detalhe', g.n || ' item(ns) ainda sem pedido de compra · necessário em ' || public._compras_dt(g.data_necessidade) ||
            case when g.reprog then ' (reprogramada)' else '' end,
          'dias', hoje - g.data_necessidade) order by g.data_necessidade)
     from (select s.id, s.obra_nome, coalesce(s.data_reprogramada, s.data_necessidade) data_necessidade, s.data_reprogramada is not null reprog, count(*) n
             from public.compras_solicitacoes s join public.compras_solicitacao_itens i on i.solicitacao_id = s.id
            where coalesce(s.data_reprogramada, s.data_necessidade) < hoje and s.status in ('aguardando_aprovacao','aprovada','aprovada_parcial')
              and i.status in ('aguardando','aprovado','em_cotacao')
            group by s.id, s.obra_nome, s.data_necessidade, s.data_reprogramada) g), '[]'::jsonb);

  -- cotação com prazo de resposta vencido e ainda recebendo propostas
  v := v || coalesce((select jsonb_agg(jsonb_build_object('tipo','cot_prazo_vencido','nivel','medio','ref','cot','id',c.id,'obra',null,
          'titulo','Prazo de resposta da cotação venceu','detalhe', c.titulo || ' · ' ||
            (select count(*) from public.compras_cotacao_convites x where x.cotacao_id = c.id and x.status = 'respondido') || ' de ' ||
            (select count(*) from public.compras_cotacao_convites x where x.cotacao_id = c.id) || ' responderam',
          'dias', hoje - (c.prazo_resposta at time zone 'America/Belem')::date, 'comprador', c.criado_por_nome) order by c.prazo_resposta)
     from public.compras_cotacoes c
    where c.status = 'em_cotacao' and c.prazo_resposta < now()), '[]'::jsonb);

  return v;
end $$;

notify pgrst, 'reload schema';
