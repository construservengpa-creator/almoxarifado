-- Correção pontual: NF 1733 (PETROLEOS MIRAMAR) excluída depois da unificação do produto 239 em 789995710717
-- Obra USINA BENEVIDES - AMETA (omxj1hre0qx8).
--
-- O que aconteceu: a entrada da nota foi no código 239 (10.000 L). O 239 foi unificado no DIESEL MARÍTIMO
-- (789995710717): os 10.000 L passaram para ele. Depois a nota foi excluída, e o estorno saiu do código antigo
-- 239 (que ficou com -10.000, escondido, pois o produto não existe mais) em vez do DIESEL MARÍTIMO (que ficou
-- com +10.000 sem nota).
--
-- Esta correção zera os dois: +10.000 no 239 e -10.000 no 789995710717, com duas movimentações de ajuste
-- para a auditoria. Só aplica se os saldos ainda forem os do erro (-10.000 e +10.000); senão não faz nada.
-- Rodar uma vez no SQL Editor do Supabase do Estoque.

do $$
declare v_old numeric; v_new numeric; v_ts bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
begin
  select saldo into v_old from public.saldos_estoque where obra_id = 'omxj1hre0qx8' and code = '239';
  select saldo into v_new from public.saldos_estoque where obra_id = 'omxj1hre0qx8' and code = '789995710717';
  if coalesce(v_old,0) <> -10000 or coalesce(v_new,0) < 10000 then
    raise notice 'Nada feito: saldos atuais 239 = %, 789995710717 = % (esperado -10000 e >= 10000).', v_old, v_new;
    return;
  end if;
  perform public.ajustar_saldo('omxj1hre0qx8', '239', 10000);
  perform public.ajustar_saldo('omxj1hre0qx8', '789995710717', -10000);
  insert into public.movimentos_estoque (id, ts, tipo, obra, code, descricao, qty, valor_unit, valor_total, doc, saldo) values
    ('fixnf1733a', v_ts,     'ajuste', 'omxj1hre0qx8', '239',          'OLEO DIESEL MARITIMO', 10000, 6, 60000,
     'Estorno da NF 1733 excluída: entrada no código 239, unificado em 789995710717 (correção)', 0),
    ('fixnf1733b', v_ts + 1, 'ajuste', 'omxj1hre0qx8', '789995710717', 'DIESEL MARÍTIMO',     -10000, 6, -60000,
     'Estorno da NF 1733 excluída (entrada no código antigo 239, unificado) (correção)', v_new - 10000);
  raise notice 'Corrigido: 239 = 0, 789995710717 = %.', v_new - 10000;
end $$;
