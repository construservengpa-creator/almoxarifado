-- Compras · alçadas adicionais opcionais
-- As 3 primeiras alçadas ativas que valem para qualquer valor (valor mínimo zero) são sempre obrigatórias:
-- o pedido só é enviado com elas (regra da fase 2, que continua igual).
-- Acima disso — a 4ª alçada em diante e as que entram por valor — passam a depender de uma opção em
-- Configuração (compras_config.alcadas_adicionais, desligada por padrão). Ligada, valem como antes.
-- Seguro rodar mais de uma vez.

alter table public.compras_config add column if not exists alcadas_adicionais boolean not null default false;

-- Níveis exigidos para um valor: as 3 alçadas-base sempre; as demais só com a opção ligada.
create or replace function public.compras_niveis_para(p_valor numeric)
returns integer[] language sql stable security definer set search_path = public as $$
  with base as (
    select nivel from public.compras_alcadas where ativo and valor_minimo = 0 order by nivel limit 3
  )
  select coalesce(array_agg(a.nivel order by a.nivel), '{}')
    from public.compras_alcadas a
   where a.ativo and (a.valor_minimo = 0 or p_valor > a.valor_minimo)
     and (a.nivel in (select nivel from base)
          or coalesce((select alcadas_adicionais from public.compras_config where id = 1), false));
$$;

notify pgrst, 'reload schema';
