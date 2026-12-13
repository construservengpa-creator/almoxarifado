-- Fiscal: manifestação automática do destinatário
--
-- * Ciência da operação automática nas NF-e recebidas da SEFAZ sem manifestação (libera o XML completo, que a Edge
--   Function baixa em seguida).
-- * Confirmação da operação automática, conforme a configuração (fiscal_config.confirmacao_automatica):
--     'nao'         — nunca automática (só manual, na nota);
--     'entrada'     — quando a nota tem entrada lançada no estoque (padrão: a mercadoria chegou);
--     'recebimento' — assim que a NF-e chega da SEFAZ (no lugar da ciência; também libera o XML).
-- * Desconhecimento e operação não realizada continuam manuais (dependem de alguém afirmar que a compra não existe
--   ou não aconteceu).
-- Rodam depois de cada busca na SEFAZ (botão ou agendamento) — Edge Function fiscal-dfe. Liga/desliga em
-- Fiscal › Certificados e busca.
--
-- Rodar uma vez no SQL Editor do Supabase do Estoque. Pode rodar de novo.

alter table public.fiscal_config add column if not exists ciencia_automatica boolean not null default true;
alter table public.fiscal_config add column if not exists confirmacao_automatica text not null default 'entrada'
  check (confirmacao_automatica in ('nao', 'entrada', 'recebimento'));

create or replace function public.fiscal_config_salvar(p_data_inicio date, p_busca_automatica boolean,
                                                       p_ciencia_automatica boolean, p_confirmacao_automatica text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fiscal_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor fiscal altera a configuração.' using errcode = '42501'; end if;
  if p_confirmacao_automatica is not null and p_confirmacao_automatica not in ('nao', 'entrada', 'recebimento') then
    raise exception 'Opção de confirmação inválida.' using errcode = 'P0001'; end if;
  update public.fiscal_config set data_inicio = coalesce(p_data_inicio, data_inicio),
         busca_automatica = coalesce(p_busca_automatica, busca_automatica),
         ciencia_automatica = coalesce(p_ciencia_automatica, ciencia_automatica),
         confirmacao_automatica = coalesce(p_confirmacao_automatica, confirmacao_automatica),
         atualizado_por = v_nome, atualizado_em = now()
   where id;
end;
$$;
revoke all on function public.fiscal_config_salvar(date, boolean, boolean, text) from public, anon;
grant execute on function public.fiscal_config_salvar(date, boolean, boolean, text) to authenticated;

notify pgrst, 'reload schema';
