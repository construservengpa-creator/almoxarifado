-- Compras · mínimo de alçadas opcional
-- Antes: todo pedido precisava de pelo menos 3 alçadas ativas que valham para qualquer valor.
-- Agora: o mínimo vira opção em Configuração (compras_config.alcadas_minimo_ativo, desligado por padrão).
--   Desligado: basta 1 alçada ativa que valha para qualquer valor.
--   Ligado:    exige compras_config.alcadas_minimo alçadas (padrão 3).
-- Seguro rodar mais de uma vez.

alter table public.compras_config add column if not exists alcadas_minimo_ativo boolean not null default false;
alter table public.compras_config add column if not exists alcadas_minimo integer not null default 3;
alter table public.compras_config drop constraint if exists compras_config_alcadas_minimo_check;
alter table public.compras_config add constraint compras_config_alcadas_minimo_check check (alcadas_minimo between 1 and 20);

-- Quantas alçadas "para qualquer valor" o envio exige agora.
create or replace function public.compras_alcadas_exigidas()
returns integer language sql stable security definer set search_path = public as $$
  select coalesce((select case when alcadas_minimo_ativo then alcadas_minimo else 1 end from public.compras_config where id = 1), 1);
$$;
grant execute on function public.compras_alcadas_exigidas() to authenticated;

create or replace function public.compras_pc_enviar(p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); pc public.compras_pedidos%rowtype; v_niv integer[]; v_sem text; v_min integer := public.compras_alcadas_exigidas();
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  select * into pc from public.compras_pedidos where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if pc.status not in ('rascunho','reprovado') then raise exception 'O pedido já foi enviado para aprovação.' using errcode = 'P0001'; end if;
  if nullif(btrim(pc.condicao_pagamento),'') is null or nullif(btrim(pc.prazo_entrega),'') is null then
    raise exception 'Informe a condição de pagamento e o prazo de entrega antes de enviar.' using errcode = 'P0001'; end if;
  if (select count(*) from public.compras_alcadas where ativo and valor_minimo = 0) < v_min then
    raise exception 'A aprovação de pedidos precisa de pelo menos % alçada(s) ativa(s) que valham para qualquer valor. Ajuste em Configuração.', v_min using errcode = 'P0001'; end if;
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

notify pgrst, 'reload schema';
