-- Segurança: conta DESATIVADA não grava mais (varredura de 01/01/2027)
--
-- Dez regras de gravação conferiam papel/setor do usuário, mas não se a conta está ativa (profiles.ativo).
-- Uma conta desativada que mantivesse o setor "almoxarifado", por exemplo, ainda conseguia gravar.
-- Cada regra continua igual e passa a exigir também is_ativo(). Quem está ativo não percebe diferença.
--
-- Pode rodar de novo sem problema (pula as regras que já exigem is_ativo()).
-- Para desfazer: alter policy com a mesma expressão, sem o "and is_ativo()".

do $$
declare r record; n int := 0;
begin
  for r in
    select p.tablename, p.policyname, p.qual, p.with_check
      from pg_policies p
      join (values
        ('caixas',                  'admin e almoxarifado escrevem caixas'),
        ('compras_pendentes',       'admin e setores (almoxarifado, compras, frotas) escrevem compra'),
        ('devolucoes',              'almoxarifado e admin gerenciam devolucoes'),
        ('embarques',               'admin e almoxarifado escrevem embarques'),
        ('itens_caixa',             'admin e almoxarifado escrevem itens_caixa'),
        ('mutuo_fechamentos',       'admin fecha periodos'),
        ('mutuos_intercompany',     'admin e encarregado registram mutuo'),
        ('notas_fiscais_saida',     'admin e almoxarifado escrevem notas_fiscais_saida'),
        ('requisicao_itens_status', 'admin e almoxarifado escrevem verificacao'),
        ('retiradas_internas',      'admin e almoxarifado escrevem retiradas')
      ) as v(tabela, regra) on v.tabela = p.tablename and v.regra = p.policyname
     where p.schemaname = 'public'
  loop
    n := n + 1;
    if r.qual is not null and r.qual !~ 'is_ativo\(\)' then
      execute format('alter policy %I on public.%I using ((select public.is_ativo()) and %s)', r.policyname, r.tablename, r.qual);
    end if;
    if r.with_check is not null and r.with_check !~ 'is_ativo\(\)' then
      execute format('alter policy %I on public.%I with check ((select public.is_ativo()) and %s)', r.policyname, r.tablename, r.with_check);
    end if;
  end loop;
  if n <> 10 then raise exception 'Esperava 10 regras e encontrei %: nada foi alterado.', n; end if;
end $$;
