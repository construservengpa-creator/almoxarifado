-- Financeiro › Fluxo de caixa por obra: filtro por empresa (pagadora).
--
-- * Títulos: pela empresa do título (empresa_cnpj = destinatário da nota ou empresa pagadora do título avulso).
-- * Pedidos sem nota: pela empresa "Faturar para" do pedido (razão social de Cadastros › Empresas); sem ela,
--   pela empresa da obra do pedido.
-- p_empresa vazio = todas as empresas (como antes).
--
-- Rodar no SQL Editor do Supabase do Estoque, depois de financeiro_fase3.sql. Pode rodar de novo.

-- CNPJ (só dígitos) da empresa do pedido, pelos cadastros do app (app_kv)
create or replace function public.fin_pedido_empresa_cnpj(p_empresa_faturada text, p_obra_id text)
returns text language sql stable security definer set search_path = public as $$
  with emp as (
    select e from public.app_kv k,
           jsonb_array_elements(case when jsonb_typeof(k.value->'empresas') = 'array' then k.value->'empresas' else '[]'::jsonb end) e
     where k.key = 'controle-estoque-obras-v1'),
  obr as (
    select o from public.app_kv k,
           jsonb_array_elements(case when jsonb_typeof(k.value->'obras') = 'array' then k.value->'obras' else '[]'::jsonb end) o
     where k.key = 'controle-estoque-obras-v1')
  select coalesce(
    (select nullif(regexp_replace(coalesce(e->>'cnpj', ''), '\D', '', 'g'), '') from emp
      where upper(btrim(e->>'razaoSocial')) = upper(btrim(coalesce(p_empresa_faturada, ''))) and btrim(coalesce(p_empresa_faturada, '')) <> '' limit 1),
    (select nullif(regexp_replace(coalesce(e->>'cnpj', ''), '\D', '', 'g'), '') from obr join emp on e->>'id' = o->>'empresaId'
      where o->>'id' = p_obra_id limit 1));
$$;

drop function if exists public.fin_fluxo(date, date);
create or replace function public.fin_fluxo(p_desde date, p_ate date, p_empresa text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_desde date := date_trunc('month', coalesce(p_desde, current_date))::date;
        v_ate date := (date_trunc('month', coalesce(p_ate, current_date + 90)) + interval '1 month - 1 day')::date;
        v_emp text := nullif(regexp_replace(coalesce(p_empresa, ''), '\D', '', 'g'), '');
begin
  if public.fin_leitor() is null then raise exception 'Sem acesso ao módulo Financeiro.' using errcode = '42501'; end if;
  return jsonb_build_object('desde', v_desde, 'ate', v_ate, 'empresa', v_emp,
    -- a pagar por mês de vencimento (só o que ainda não venceu) e pago por mês de pagamento
    'meses', coalesce((select jsonb_agg(x order by x.obra_id nulls last, x.mes) from (
        select obra_id, max(obra_nome) as obra_nome, mes, sum(a_pagar) as a_pagar, sum(pago) as pago, sum(qtd) as qtd from (
          select obra_id, obra_nome, to_char(vencimento, 'YYYY-MM') as mes, valor as a_pagar, 0::numeric as pago, 1 as qtd
            from public.fin_titulos where status = 'aberto' and vencimento between greatest(v_desde, current_date) and v_ate
             and (v_emp is null or empresa_cnpj = v_emp)
          union all
          select obra_id, obra_nome, to_char(pago_em, 'YYYY-MM'), 0, valor_pago, 1
            from public.fin_titulos where status = 'pago' and pago_em between v_desde and v_ate
             and (v_emp is null or empresa_cnpj = v_emp)) u
        group by obra_id, mes) x), '[]'::jsonb),
    -- vencidos e ainda em aberto (qualquer data)
    'atrasado', coalesce((select jsonb_agg(x) from (
        select obra_id, max(obra_nome) as obra_nome, sum(valor) as valor, count(*) as qtd
          from public.fin_titulos where status = 'aberto' and vencimento < current_date
           and (v_emp is null or empresa_cnpj = v_emp) group by obra_id) x), '[]'::jsonb),
    -- pedidos aprovados ainda sem nota (ou com nota parcial): o que falta faturar
    'comprometido', coalesce((select jsonb_agg(x) from (
        select p.obra_id, max(p.obra_nome) as obra_nome, sum(greatest(p.valor_total - coalesce(f.faturado, 0), 0)) as valor, count(*) as qtd
          from public.compras_pedidos p
          left join (select pedido_id, sum(valor) as faturado from public.fin_titulos where status <> 'cancelado' and pedido_id is not null group by 1) f on f.pedido_id = p.id
         where p.status in ('aprovado', 'enviado', 'recebido_parcial') and p.valor_total - coalesce(f.faturado, 0) > 0.01
           and (v_emp is null or public.fin_pedido_empresa_cnpj(p.empresa_faturada, p.obra_id::text) = v_emp)
         group by p.obra_id) x), '[]'::jsonb));
end $$;

revoke all on function public.fin_pedido_empresa_cnpj(text, text) from public, anon, authenticated;
revoke all on function public.fin_fluxo(date, date, text) from public, anon;
grant execute on function public.fin_fluxo(date, date, text) to authenticated;

notify pgrst, 'reload schema';
