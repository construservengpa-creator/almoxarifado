-- =====================================================================================================
-- COMPRAS NO ESTOQUE · FASE 4: ACOMPANHAMENTO, INDICADORES E RELATÓRIO PARA O PAINEL
-- Rodar uma vez no SQL Editor do Supabase (projeto Estoque), depois das fases 1, 2 e 3. Pode rodar de novo.
--
--  • compras_alertas(): o que está parado ou atrasado (pedido atrasado, sem confirmação, aprovado e não
--    enviado, aprovação parada, mesa parada, necessidade da obra vencida, cotação com prazo vencido).
--    Os prazos de alerta ficam em compras_config (Configuração).
--  • compras_indicadores(desde, ate): valor comprado (por mês, obra, fornecedor, comprador), tempos de cada
--    etapa, pontualidade de entrega, confirmação do fornecedor, economia na cotação e compra direta.
--  • compras_relatorio(): uma linha por item de solicitação, nas mesmas colunas do relatório do Sienge que
--    o Painel de Suprimentos importa hoje (numSolicitacao, numPedido, situacaoPedido, previsaoEntrega...),
--    para o Painel passar a ler as compras do estoque.
-- Quem lê: alertas, os compradores e o administrador (compras_acesso); indicadores e relatório, quem já lê o
-- módulo (compras_leitor, da fase 3: compradores e aprovadores).
-- =====================================================================================================

alter table public.compras_config add column if not exists alerta_dias_aprovacao   integer not null default 2;
alter table public.compras_config add column if not exists alerta_dias_mesa        integer not null default 3;
alter table public.compras_config add column if not exists alerta_dias_confirmacao integer not null default 2;
alter table public.compras_config drop constraint if exists compras_config_alerta_dias_check;
alter table public.compras_config add constraint compras_config_alerta_dias_check
  check (alerta_dias_aprovacao between 1 and 60 and alerta_dias_mesa between 1 and 60 and alerta_dias_confirmacao between 1 and 60);

create or replace function public._compras_dt(p timestamptz) returns text language sql stable as $$
  select to_char(p at time zone 'America/Belem', 'DD/MM/YYYY');
$$;
create or replace function public._compras_dt(p date) returns text language sql immutable as $$
  select to_char(p, 'DD/MM/YYYY');
$$;

-- =====================================================================================================
-- Alertas
-- =====================================================================================================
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
          'titulo','Obra já precisava do material','detalhe', g.n || ' item(ns) ainda não recebido(s) · necessário em ' || public._compras_dt(g.data_necessidade),
          'dias', hoje - g.data_necessidade) order by g.data_necessidade)
     from (select s.id, s.obra_nome, s.data_necessidade, count(*) n
             from public.compras_solicitacoes s join public.compras_solicitacao_itens i on i.solicitacao_id = s.id
            where s.data_necessidade < hoje and s.status in ('aguardando_aprovacao','aprovada','aprovada_parcial')
              and i.status in ('aguardando','aprovado','em_cotacao','em_pedido')
            group by s.id, s.obra_nome, s.data_necessidade) g), '[]'::jsonb);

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

-- =====================================================================================================
-- Indicadores do período (datas inclusivas)
-- =====================================================================================================
create or replace function public.compras_indicadores(p_desde date, p_ate date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare d0 timestamptz; d1 timestamptz; r jsonb;
begin
  if not coalesce(public.compras_leitor(), false) then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  d0 := (coalesce(p_desde, current_date - 90)::timestamp) at time zone 'America/Belem';
  d1 := ((coalesce(p_ate, current_date) + 1)::timestamp) at time zone 'America/Belem';

  with pcs as (
    select p.* from public.compras_pedidos p
     where p.aprovado_em >= d0 and p.aprovado_em < d1 and p.status in ('aprovado','enviado','recebido_parcial','recebido','encerrado')
  ), econ as (
    -- item cotado com vencedor: custo líquido do vencedor x média e maior das propostas válidas
    select ci.id, ci.quantidade,
           max(case when cv.id = coalesce(ci.vencedor_convite_id, c.vencedor_convite_id) then liq end) venc,
           avg(liq) media, max(liq) maior, count(*) n
      from public.compras_cotacao_itens ci
      join public.compras_cotacoes c on c.id = ci.cotacao_id
      join public.compras_cotacao_respostas rs on rs.item_id = ci.id and rs.disponivel and rs.valor_unitario is not null
      join public.compras_cotacao_convites cv on cv.id = rs.convite_id and cv.status = 'respondido'
      cross join lateral (select public._compras_custo_liq(rs.valor_unitario, rs.aliq_cbs, rs.aliq_ibs, cv.regime_tributario, c.credito_ibs_cbs_pct) liq) l
     where c.concluido_em >= d0 and c.concluido_em < d1 and c.status in ('concluida','pedidos')
     group by ci.id, ci.quantidade
  )
  select jsonb_build_object(
    'periodo', jsonb_build_object('desde', coalesce(p_desde, current_date - 90), 'ate', coalesce(p_ate, current_date)),
    'pedidos', (select count(*) from pcs),
    'valor', (select coalesce(sum(valor_total),0) from pcs),
    'valor_direta', (select coalesce(sum(valor_total),0) from pcs where origem = 'direta'),
    'pedidos_direta', (select count(*) from pcs where origem = 'direta'),
    'por_mes', coalesce((select jsonb_agg(jsonb_build_object('mes', m, 'valor', v, 'n', n) order by m)
        from (select to_char(aprovado_em at time zone 'America/Belem', 'YYYY-MM') m, sum(valor_total) v, count(*) n from pcs group by 1) x), '[]'::jsonb),
    'por_obra', coalesce((select jsonb_agg(jsonb_build_object('nome', k, 'valor', v, 'n', n) order by v desc)
        from (select coalesce(obra_nome, obra_id) k, sum(valor_total) v, count(*) n from pcs group by 1) x), '[]'::jsonb),
    'por_fornecedor', coalesce((select jsonb_agg(jsonb_build_object('nome', k, 'valor', v, 'n', n) order by v desc)
        from (select coalesce(fornecedor_nome,'—') k, sum(valor_total) v, count(*) n from pcs group by 1) x), '[]'::jsonb),
    'por_comprador', coalesce((select jsonb_agg(jsonb_build_object('nome', k, 'valor', v, 'n', n) order by v desc)
        from (select coalesce(criado_por_nome,'—') k, sum(valor_total) v, count(*) n from pcs group by 1) x), '[]'::jsonb),
    -- tempos médios em dias
    'dias_aprov_sc', (select round(avg(extract(epoch from decidido_em - enviado_em) / 86400)::numeric, 1)
        from public.compras_solicitacoes where enviado_em >= d0 and enviado_em < d1 and decidido_em is not null),
    'dias_mesa_ate_pc', (select round(avg(extract(epoch from p.aprovado_em - i.aprovado_em) / 86400)::numeric, 1)
        from pcs p join public.compras_pedido_itens pi on pi.pedido_id = p.id join public.compras_solicitacao_itens i on i.id = pi.sc_item_id
       where i.aprovado_em is not null),
    'dias_aprov_pc', (select round(avg(extract(epoch from aprovado_em - enviado_em) / 86400)::numeric, 1) from pcs where enviado_em is not null),
    'dias_entrega', (select round(avg(extract(epoch from recebido_em - aprovado_em) / 86400)::numeric, 1) from pcs where recebido_em is not null),
    -- entrega no prazo: recebido por completo até a previsão confirmada
    'entregues_com_previsao', (select count(*) from pcs where recebido_em is not null and previsao_entrega is not null),
    'entregues_no_prazo', (select count(*) from pcs where recebido_em is not null and previsao_entrega is not null
                             and (recebido_em at time zone 'America/Belem')::date <= previsao_entrega),
    'abertos', (select count(*) from public.compras_pedidos where status in ('aprovado','enviado','recebido_parcial')),
    'abertos_atrasados', (select count(*) from public.compras_pedidos where status in ('aprovado','enviado','recebido_parcial')
                            and previsao_entrega < (now() at time zone 'America/Belem')::date),
    'enviados', (select count(*) from pcs where enviado_fornecedor_em is not null),
    'confirmados', (select count(*) from pcs where confirmado_em is not null),
    -- economia: (média das propostas − vencedor) × quantidade; e contra a maior proposta
    'itens_cotados', (select count(*) from econ where venc is not null),
    'economia_media', (select coalesce(round(sum((media - venc) * quantidade)::numeric, 2), 0) from econ where venc is not null and n > 1),
    'economia_maior', (select coalesce(round(sum((maior - venc) * quantidade)::numeric, 2), 0) from econ where venc is not null and n > 1),
    'valor_cotado', (select coalesce(round(sum(venc * quantidade)::numeric, 2), 0) from econ where venc is not null and n > 1),
    -- solicitações
    'scs_enviadas', (select count(*) from public.compras_solicitacoes where enviado_em >= d0 and enviado_em < d1),
    'itens_aprovados', (select count(*) from public.compras_solicitacao_itens i join public.compras_solicitacoes s on s.id = i.solicitacao_id
                         where s.decidido_em >= d0 and s.decidido_em < d1 and i.aprovado_em is not null),
    'itens_reprovados', (select count(*) from public.compras_solicitacao_itens i join public.compras_solicitacoes s on s.id = i.solicitacao_id
                         where s.decidido_em >= d0 and s.decidido_em < d1 and i.status = 'reprovado')
  ) into r;
  return r;
end $$;

-- =====================================================================================================
-- Relatório no formato do relatório do Sienge (mesmas chaves que o Painel de Suprimentos importa)
-- Uma linha por item de solicitação (enviada), com o pedido em que ele está (o último que não foi cancelado).
-- p_desde: só solicitações enviadas a partir dessa data (nulo = todas).
-- =====================================================================================================
create or replace function public.compras_relatorio(p_desde date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not coalesce(public.compras_leitor(), false) then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
      'origem', 'estoque',
      'numSolicitacao', 'SC-' || lpad(s.id::text, 5, '0'),
      'obra', coalesce(s.obra_nome, s.obra_id),
      'descricaoInsumo', i.code || ' - ' || coalesce(i.descricao, ''),
      'grupoInsumo', i.grupo,
      'compradorDistribuido', i.comprador_nome,
      'detalhe', i.descricao,
      'marca', pi.marca,
      'qtdSolicitada', coalesce(i.quantidade_aprovada, i.quantidade),
      'unidadeMovimento', i.unidade,
      'dataSolicitacao', public._compras_dt(coalesce(s.enviado_em, s.criado_em)),
      'solicitante', s.solicitado_por_nome,
      'situacaoSolicitacao', case when i.status in ('reprovado','cancelado') then 'Cancelada'
                                  when i.status in ('recebido','atendido_estoque') then 'Atendida'
                                  when coalesce(pi.quantidade_recebida, 0) > 0 then 'Parcialmente atendida'
                                  else 'Pendente' end,
      'dataChegadaObra', public._compras_dt(s.data_necessidade),
      'dataAutorizacaoSolicitacao', public._compras_dt(i.aprovado_em),
      'situacaoAutorizacaoItem', case when i.status = 'aguardando' then 'Pendente' when i.status = 'reprovado' then 'Reprovado'
                                      when i.aprovado_em is not null then 'Autorizado' else null end,
      'alcadaSolicitacao', 'Aprovador da obra',
      'numPedido', case when p.id is not null then 'PC-' || lpad(p.id::text, 5, '0') end,
      'dataPedido', public._compras_dt(p.criado_em),
      'situacaoPedido', case p.status when 'rascunho' then 'Em elaboração' when 'em_aprovacao' then 'Em aprovação' when 'reprovado' then 'Em elaboração'
                                      when 'aprovado' then 'Pendente' when 'enviado' then 'Pendente' when 'recebido_parcial' then 'Parcialmente entregue'
                                      when 'recebido' then 'Totalmente entregue' when 'encerrado' then 'Encerrado' end,
      'comprador', p.criado_por_nome,
      'fornecedor', p.fornecedor_nome,
      'previsaoEntrega', public._compras_dt(p.previsao_entrega),
      'dataAutorizacaoPedido', public._compras_dt(p.aprovado_em),
      'situacaoAutorizacaoPedido', case when p.status in ('aprovado','enviado','recebido_parcial','recebido','encerrado') then 'Autorizado'
                                        when p.status = 'reprovado' then 'Reprovado' when p.status = 'em_aprovacao' then 'Pendente' end,
      'alcadaPedido', (select a.nome from public.compras_alcadas a where a.nivel = p.nivel_atual),
      'qtdEntregue', case when p.id is not null then pi.quantidade_recebida end,
      'saldo', case when p.id is not null and p.status <> 'encerrado' then greatest(pi.quantidade - pi.quantidade_recebida, 0)
                    when p.id is not null then 0 end,
      'valorUnitario', pi.valor_unitario,
      'numNotaFiscal', rc.docs,
      'dataNotaFiscal', public._compras_dt(rc.ultima),
      'valorNota', case when rc.docs is not null then round(pi.quantidade_recebida * pi.valor_unitario, 2) end,
      'dataEntregaObra', public._compras_dt(p.recebido_em)
    )) order by s.id, i.ordem, i.id)
      from public.compras_solicitacao_itens i
      join public.compras_solicitacoes s on s.id = i.solicitacao_id
      left join lateral (select x.* from public.compras_pedido_itens x join public.compras_pedidos y on y.id = x.pedido_id
                          where x.sc_item_id = i.id and y.status <> 'cancelado' order by x.id desc limit 1) pi on true
      left join public.compras_pedidos p on p.id = pi.pedido_id
      left join lateral (select string_agg(distinct r.doc, ', ') docs, max(r.criado_em) ultima
                           from public.compras_pc_recebimentos r where r.pedido_item_id = pi.id) rc on true
     where s.status <> 'rascunho' and i.status <> 'rascunho'
       and (p_desde is null or coalesce(s.enviado_em, s.criado_em) >= (p_desde::timestamp at time zone 'America/Belem'))), '[]'::jsonb);
end $$;

revoke all on function public.compras_alertas() from public, anon;
revoke all on function public.compras_indicadores(date, date) from public, anon;
revoke all on function public.compras_relatorio(date) from public, anon;
revoke all on function public._compras_dt(timestamptz) from public, anon;
revoke all on function public._compras_dt(date) from public, anon;
grant execute on function public.compras_alertas() to authenticated;
grant execute on function public.compras_indicadores(date, date) to authenticated;
grant execute on function public.compras_relatorio(date) to authenticated;
