-- Fiscal: manifestação automática do destinatário
--
-- * Ciência da operação automática nas NF-e recebidas da SEFAZ sem manifestação (libera o XML completo, que a Edge
--   Function baixa em seguida).
-- * Confirmação da operação automática quando a nota tem entrada lançada no estoque.
-- * Desconhecimento e operação não realizada continuam manuais (dependem de alguém afirmar que a compra não existe
--   ou não aconteceu).
-- Rodam depois de cada busca na SEFAZ (botão ou agendamento) — Edge Function fiscal-dfe. Liga/desliga em
-- Fiscal › Certificados e busca.
--
-- Rodar uma vez no SQL Editor do Supabase do Estoque. Pode rodar de novo.

alter table public.fiscal_config add column if not exists ciencia_automatica boolean not null default true;
alter table public.fiscal_config add column if not exists confirmar_na_entrada boolean not null default true;

create or replace function public.fiscal_config_salvar(p_data_inicio date, p_busca_automatica boolean,
                                                       p_ciencia_automatica boolean, p_confirmar_na_entrada boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fiscal_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor fiscal altera a configuração.' using errcode = '42501'; end if;
  update public.fiscal_config set data_inicio = coalesce(p_data_inicio, data_inicio),
         busca_automatica = coalesce(p_busca_automatica, busca_automatica),
         ciencia_automatica = coalesce(p_ciencia_automatica, ciencia_automatica),
         confirmar_na_entrada = coalesce(p_confirmar_na_entrada, confirmar_na_entrada),
         atualizado_por = v_nome, atualizado_em = now()
   where id;
end;
$$;
revoke all on function public.fiscal_config_salvar(date, boolean, boolean, boolean) from public, anon;
grant execute on function public.fiscal_config_salvar(date, boolean, boolean, boolean) to authenticated;

notify pgrst, 'reload schema';
