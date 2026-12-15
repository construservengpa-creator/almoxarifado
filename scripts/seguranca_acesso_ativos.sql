-- Segurança: fecha o acesso de contas NÃO aprovadas e de visitantes sem login (varredura de 15/12/2026)
--
-- O cadastro do app é aberto (qualquer pessoa cria uma conta; o admin aprova depois, profiles.ativo).
-- Estas regras deixavam qualquer conta logada — mesmo não aprovada — mexer no estoque e ler dados internos:
--   1. movimentos_estoque e saldos_estoque: "auth_all_*" = incluir/alterar/apagar liberado (using true)
--   2. 10 tabelas com "leitura autenticada" (auth.role() = 'authenticated'): leitura por qualquer conta
--   3. vw_requisicoes_expedicao_resumo: visão SECURITY DEFINER legível SEM login (anon)
-- Passam a exigir usuário aprovado (is_ativo()). Quem já usa o sistema (contas ativas) não percebe diferença;
-- a integração RAF usa funções próprias com token (raf_os_*), que não passam por estas regras.
-- NÃO inclui raf_consulta_estoque_publico (catálogo + saldos sem login): fechar só combinando com o RAF.
--
-- APLICADO no banco em 15/12/2026. Pode rodar de novo sem problema. Para desfazer, veja o fim do arquivo.

begin;

-- 1. Estoque: só usuário aprovado inclui/altera/apaga/lê ---------------------------------------------
drop policy if exists auth_all_movimentos on public.movimentos_estoque;
drop policy if exists "movimentos: usuarios ativos" on public.movimentos_estoque;
create policy "movimentos: usuarios ativos" on public.movimentos_estoque
  for all to authenticated using (public.is_ativo()) with check (public.is_ativo());

drop policy if exists auth_all_saldos on public.saldos_estoque;
drop policy if exists "saldos: usuarios ativos" on public.saldos_estoque;
create policy "saldos: usuarios ativos" on public.saldos_estoque
  for all to authenticated using (public.is_ativo()) with check (public.is_ativo());

-- 2. Leitura: de "qualquer conta logada" para "usuário aprovado" ------------------------------------
--    (as regras de gravação dessas tabelas já exigiam papel/setor e não mudam)
do $$ declare t text; begin
  foreach t in array array['caixas','compras_pendentes','devolucoes','embarques','itens_caixa','mutuo_fechamentos',
                           'mutuos_intercompany','notas_fiscais_saida','requisicao_itens_status','retiradas_internas'] loop
    execute format('drop policy if exists "leitura autenticada" on public.%I', t);
    execute format('drop policy if exists "leitura usuarios ativos" on public.%I', t);
    execute format('create policy "leitura usuarios ativos" on public.%I for select to authenticated using (public.is_ativo())', t);
  end loop; end $$;

-- 3. Visão de resumo da expedição: sem acesso anônimo e respeitando as regras de quem consulta -------
revoke all on public.vw_requisicoes_expedicao_resumo from anon;
alter view public.vw_requisicoes_expedicao_resumo set (security_invoker = true);

commit;

-- 4. Tabelas internas (aplicado em 15/12/2026): já tinham RLS sem regra (= ninguém do app acessa), mas ainda tinham
--    permissão de tabela; sem ela continuam fechadas mesmo se o RLS for desligado por engano. As funções que usam
--    operacoes_aplicadas (ajustar_saldo_idem, mover_lote_idem) rodam como dono e não são afetadas.
--    As outras 5 (certificado, credenciais fiscais, documentos fiscais, raf_integracao) já estavam assim.
revoke all on public.app_kv_backup_20261031 from anon, authenticated;
revoke all on public.operacoes_aplicadas from anon, authenticated;
-- desfazer: grant all on public.app_kv_backup_20261031, public.operacoes_aplicadas to anon, authenticated;

-- Conferência (deve mostrar as regras novas e nenhuma "auth_all_*" / "leitura autenticada"):
-- select c.relname, p.polname, pg_get_expr(p.polqual,p.polrelid) from pg_policy p join pg_class c on c.oid=p.polrelid
--  where c.relname in ('movimentos_estoque','saldos_estoque','caixas','compras_pendentes','devolucoes','embarques','itens_caixa',
--   'mutuo_fechamentos','mutuos_intercompany','notas_fiscais_saida','requisicao_itens_status','retiradas_internas') order by 1,2;
-- select has_table_privilege('anon','public.vw_requisicoes_expedicao_resumo','SELECT');  -- deve dar false

-- ===== Desfazer (volta exatamente como estava em 15/12/2026) =====
-- begin;
-- drop policy if exists "movimentos: usuarios ativos" on public.movimentos_estoque;
-- create policy auth_all_movimentos on public.movimentos_estoque for all to authenticated using (true) with check (true);
-- drop policy if exists "saldos: usuarios ativos" on public.saldos_estoque;
-- create policy auth_all_saldos on public.saldos_estoque for all to authenticated using (true) with check (true);
-- do $$ declare t text; begin
--   foreach t in array array['caixas','compras_pendentes','devolucoes','embarques','itens_caixa','mutuo_fechamentos',
--                            'mutuos_intercompany','notas_fiscais_saida','requisicao_itens_status','retiradas_internas'] loop
--     execute format('drop policy if exists "leitura usuarios ativos" on public.%I', t);
--     execute format('create policy "leitura autenticada" on public.%I for select using (auth.role() = ''authenticated'')', t);
--   end loop; end $$;
-- alter view public.vw_requisicoes_expedicao_resumo reset (security_invoker);
-- grant all on public.vw_requisicoes_expedicao_resumo to anon;
-- commit;
