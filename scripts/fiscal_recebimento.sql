-- Financeiro: título só de nota RECEBIDA + recebimento de NFS-e e CT-e (CT-e vinculado ou não à NF-e de origem)
--
-- * O título a pagar só é gerado quando a nota foi recebida:
--     NF-e  -> entrada no estoque (como já era);
--     NFS-e -> "Registrar recebimento" no Fiscal (serviço prestado: obra, vencimento, pedido de compra);
--     CT-e  -> "Registrar recebimento" no Fiscal, vinculado à NF-e de origem (a obra vem da entrada dela) ou avulso.
--   "Gerar títulos" na Conferência (gestor financeiro) continua gerando a qualquer momento.
-- * Títulos automáticos EM ABERTO de notas ainda não recebidas são cancelados com o motivo
--   "Aguardando o recebimento da nota"; ao registrar o recebimento (ou a entrada no estoque) eles reabrem
--   (mesmas parcelas, com os ajustes que já tinham). Títulos pagos ou lançados à mão não mudam.
-- * Recebimento desfeito ("Voltar para pendente"): o título em aberto é cancelado; pago ganha alerta.
--
-- Rodar uma vez no SQL Editor do Supabase do Estoque, depois de fiscal_recepcao.sql. Pode rodar de novo.

alter table public.fiscal_notas add column if not exists recebimento_vencimento date;   -- vencimento informado no recebimento
alter table public.fiscal_notas add column if not exists nota_origem_id bigint references public.fiscal_notas(id) on delete set null; -- CT-e -> NF-e
create index if not exists fiscal_notas_origem_idx on public.fiscal_notas (nota_origem_id) where nota_origem_id is not null;

-- títulos: só de nota recebida (NF-e: entrada no estoque; NFS-e e CT-e: recebimento registrado no Fiscal)
create or replace function public.fin_gerar_titulos_nota(p_nota_id bigint, p_forcar boolean default false, p_usuario text default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  n public.fiscal_notas; cfg public.fin_config; v_ped bigint; v_obra text; v_obra_nome text; v_total numeric;
  v_doc text; v_cat text; d jsonb; v_qtd int := 0; v_ndup int;
begin
  select * into n from public.fiscal_notas where id = p_nota_id;
  if not found then return 0; end if;
  select * into cfg from public.fin_config where id = 1;
  if n.situacao <> 'autorizada' or coalesce(n.manifestacao, '') in ('desconhecida', 'nao_realizada') or not n.tem_xml then return 0; end if;
  if not p_forcar and (not coalesce(cfg.gerar_automatico, true) or n.data_emissao < cfg.gerar_desde) then return 0; end if;
  -- só nota recebida: NF-e com a entrada no estoque; NFS-e e CT-e com o recebimento registrado no Fiscal
  if not p_forcar and n.entrada is distinct from 'lancada' then return 0; end if;
  if exists (select 1 from public.fin_titulos where nota_id = n.id and status <> 'cancelado') then return 0; end if;

  v_ped := public.fin_pedido_da_nota(n);
  v_obra := n.entrada_obra;
  if v_ped is not null then
    select coalesce(v_obra, p.obra_id), case when v_obra is null or v_obra = p.obra_id then p.obra_nome end
      into v_obra, v_obra_nome from public.compras_pedidos p where p.id = v_ped;
  end if;
  -- entrada desfeita e lançada de novo: reabre os títulos cancelados por isso (mesmas parcelas), na obra da nova entrada
  if exists (select 1 from public.fin_titulos where nota_id = n.id) then
    update public.fin_titulos set status = 'aberto', motivo_cancelamento = null, pedido_id = v_ped, obra_id = v_obra, obra_nome = v_obra_nome,
           atualizado_em = now(), atualizado_por = coalesce(p_usuario, 'automático')
     where nota_id = n.id and status = 'cancelado'
       and motivo_cancelamento in ('Entrada no estoque desfeita', 'Recebimento desfeito', 'Aguardando o recebimento da nota');
    -- vencimento informado no recebimento (nota sem duplicata)
    if n.recebimento_vencimento is not null then
      update public.fin_titulos set vencimento = n.recebimento_vencimento, vencimento_estimado = false
       where nota_id = n.id and status = 'aberto' and parcela = '1/1';
    end if;
    get diagnostics v_qtd = row_count;
    return v_qtd;
  end if;
  v_doc := case n.tipo when 'nfe' then 'NF-e ' when 'cte' then 'CT-e ' else 'NFS-e ' end || coalesce(n.numero, '');
  v_cat := case n.tipo when 'cte' then 'frete' when 'nfse' then 'servico' else 'material' end;
  -- NFS-e: paga-se o líquido (descontadas as retenções)
  v_total := case when n.tipo = 'nfse' then coalesce(public.fin_num(n.dados->>'valorLiquido'), n.valor) else n.valor end;

  select count(*) into v_ndup from jsonb_array_elements(case when jsonb_typeof(n.dados->'duplicatas') = 'array' then n.dados->'duplicatas' else '[]'::jsonb end) x
   where coalesce(public.fin_num(x->>'vDup'), 0) > 0;
  if v_ndup > 0 then
    for d in select x from jsonb_array_elements(n.dados->'duplicatas') x where coalesce(public.fin_num(x->>'vDup'), 0) > 0 loop
      v_qtd := v_qtd + 1;
      insert into public.fin_titulos (origem, nota_id, parcela, pedido_id, fornecedor_nome, fornecedor_cnpj, empresa_cnpj, obra_id, obra_nome,
                                      documento, categoria, emissao, vencimento, vencimento_original, vencimento_estimado, valor, criado_por)
      values ('nota', n.id, coalesce(nullif(d->>'nDup', ''), v_qtd::text), v_ped, n.emitente, n.cnpj_emitente, n.cnpj_interessado, v_obra, v_obra_nome,
              v_doc, v_cat, n.data_emissao,
              coalesce((case when d->>'dVenc' ~ '^\d{4}-\d{2}-\d{2}' then left(d->>'dVenc', 10)::date end), n.data_emissao + cfg.prazo_padrao),
              coalesce((case when d->>'dVenc' ~ '^\d{4}-\d{2}-\d{2}' then left(d->>'dVenc', 10)::date end), n.data_emissao + cfg.prazo_padrao),
              d->>'dVenc' is null or d->>'dVenc' !~ '^\d{4}-\d{2}-\d{2}', public.fin_num(d->>'vDup'), coalesce(p_usuario, 'automático'))
      on conflict do nothing;
    end loop;
  elsif coalesce(v_total, 0) > 0 then
    v_qtd := 1;
    insert into public.fin_titulos (origem, nota_id, parcela, pedido_id, fornecedor_nome, fornecedor_cnpj, empresa_cnpj, obra_id, obra_nome,
                                    documento, categoria, emissao, vencimento, vencimento_original, vencimento_estimado, valor, criado_por)
    values ('nota', n.id, '1/1', v_ped, n.emitente, n.cnpj_emitente, n.cnpj_interessado, v_obra, v_obra_nome, v_doc, v_cat, n.data_emissao,
            coalesce(n.recebimento_vencimento, coalesce(n.data_emissao, current_date) + cfg.prazo_padrao),
            coalesce(n.recebimento_vencimento, coalesce(n.data_emissao, current_date) + cfg.prazo_padrao),
            n.recebimento_vencimento is null, v_total,
            coalesce(p_usuario, 'automático'))
    on conflict do nothing;
  end if;
  return v_qtd;
end $$;

-- gatilho na nota
create or replace function public.fin_nota_mudou()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_ped bigint; v_obra text; v_obra_nome text;
begin
  if new.situacao <> 'autorizada' or coalesce(new.manifestacao, '') in ('desconhecida', 'nao_realizada') then
    update public.fin_titulos set status = 'cancelado', atualizado_em = now(), atualizado_por = 'automático',
           motivo_cancelamento = case when new.situacao <> 'autorizada' then 'Nota ' || new.situacao
                                      when new.manifestacao = 'desconhecida' then 'Operação desconhecida (manifestação)'
                                      else 'Operação não realizada (manifestação)' end
     where nota_id = new.id and status = 'aberto';
    -- já pago: avisa (estorno/devolução com o fornecedor)
    update public.fin_titulos set alerta = case when new.situacao <> 'autorizada' then 'Nota ' || new.situacao || ' depois do pagamento: cobrar devolução do fornecedor'
                                           else 'Manifestação de ' || case when new.manifestacao = 'desconhecida' then 'desconhecimento' else 'operação não realizada' end || ' com título pago' end,
           atualizado_em = now()
     where nota_id = new.id and status = 'pago' and alerta is null;
    return new;
  end if;
  -- nota não recebida (recepção, ignorada ou entrada/recebimento desfeito): sem título; se foi desfeito, cancela o aberto
  if new.entrada is distinct from 'lancada' then
    if tg_op = 'UPDATE' and old.entrada = 'lancada' then
      update public.fin_titulos set status = 'cancelado', atualizado_em = now(), atualizado_por = 'automático',
             motivo_cancelamento = case when new.tipo = 'nfe' then 'Entrada no estoque desfeita' else 'Recebimento desfeito' end
       where nota_id = new.id and status = 'aberto' and origem = 'nota';
      update public.fin_titulos set alerta = case when new.tipo = 'nfe' then 'Entrada no estoque desfeita' else 'Recebimento desfeito' end
                                             || ' com título pago: confira com o fornecedor', atualizado_em = now()
       where nota_id = new.id and status = 'pago' and alerta is null;
    end if;
    return new;
  end if;
  if not exists (select 1 from public.fin_titulos where nota_id = new.id and status <> 'cancelado') then
    perform public.fin_gerar_titulos_nota(new.id);
    return new;
  end if;
  -- completa obra e pedido nos títulos que ainda não têm
  v_ped := public.fin_pedido_da_nota(new);
  v_obra := new.entrada_obra;
  if v_ped is not null then
    select coalesce(v_obra, p.obra_id), case when v_obra is null or v_obra = p.obra_id then p.obra_nome end
      into v_obra, v_obra_nome from public.compras_pedidos p where p.id = v_ped;
  end if;
  update public.fin_titulos t set pedido_id = coalesce(t.pedido_id, v_ped),
         obra_id = coalesce(t.obra_id, v_obra), obra_nome = case when t.obra_id is null then v_obra_nome else t.obra_nome end
   where t.nota_id = new.id and t.status <> 'cancelado'
     and ((t.pedido_id is null and v_ped is not null) or (t.obra_id is null and v_obra is not null));
  return new;
end $$;
drop trigger if exists fin_nota_mudou on public.fiscal_notas;
create trigger fin_nota_mudou after insert or update of tem_xml, situacao, manifestacao, entrada, entrada_obra, entrada_ref, pedido_id, recebimento_vencimento
  on public.fiscal_notas for each row execute function public.fin_nota_mudou();



-- Recebimento de NFS-e / CT-e (o título nasce aqui). p_origem_id: NF-e de origem do CT-e (opcional).
create or replace function public.fiscal_registrar_recebimento(p_id bigint, p_obra text, p_vencimento date, p_pedido bigint,
                                                               p_origem_id bigint, p_obs text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public._fiscal_pode_xml(); n public.fiscal_notas; o public.fiscal_notas; v_obra text;
begin
  if v_nome is null then raise exception 'Sem permissão para registrar o recebimento de notas.' using errcode = '42501'; end if;
  select * into n from public.fiscal_notas where id = p_id for update;
  if not found then raise exception 'Nota não encontrada.' using errcode = 'P0001'; end if;
  if n.tipo not in ('nfse', 'cte') then raise exception 'NF-e é recebida pela entrada no estoque.' using errcode = 'P0001'; end if;
  if n.situacao <> 'autorizada' then raise exception 'A nota está %.', n.situacao using errcode = 'P0001'; end if;
  if not n.tem_xml then raise exception 'A nota ainda não tem o XML completo.' using errcode = 'P0001'; end if;
  if n.entrada = 'lancada' then raise exception 'O recebimento desta nota já foi registrado.' using errcode = 'P0001'; end if;
  v_obra := nullif(btrim(coalesce(p_obra, '')), '');
  if p_origem_id is not null then
    if n.tipo <> 'cte' then raise exception 'Só o CT-e é vinculado a uma NF-e de origem.' using errcode = 'P0001'; end if;
    select * into o from public.fiscal_notas where id = p_origem_id;
    if not found or o.tipo <> 'nfe' then raise exception 'NF-e de origem não encontrada.' using errcode = 'P0001'; end if;
    v_obra := coalesce(v_obra, o.entrada_obra);
  end if;
  update public.fiscal_notas set
    entrada = 'lancada', entrada_ref = null, entrada_obra = v_obra, entrada_em = now(), entrada_por = v_nome,
    entrada_obs = nullif(btrim(coalesce(p_obs, '')), ''),
    recebimento_vencimento = p_vencimento, nota_origem_id = p_origem_id,
    pedido_id = coalesce(p_pedido, pedido_id), atualizado_em = now()
   where id = p_id;
  return jsonb_build_object('id', p_id,
    'titulos', (select count(*) from public.fin_titulos where nota_id = p_id and status = 'aberto'),
    'valor', (select coalesce(sum(valor), 0) from public.fin_titulos where nota_id = p_id and status = 'aberto'));
end $$;
revoke all on function public.fiscal_registrar_recebimento(bigint, text, date, bigint, bigint, text) from public, anon;
grant execute on function public.fiscal_registrar_recebimento(bigint, text, date, bigint, bigint, text) to authenticated;

-- desfazer o recebimento também limpa o vencimento informado e o vínculo do CT-e
create or replace function public.fiscal_recebimento_limpar()
returns trigger language plpgsql as $$
begin
  if new.entrada = 'pendente' and old.entrada is distinct from 'pendente' then
    new.recebimento_vencimento := null; new.nota_origem_id := null;
  end if;
  return new;
end $$;
drop trigger if exists fiscal_recebimento_limpar on public.fiscal_notas;
create trigger fiscal_recebimento_limpar before update of entrada on public.fiscal_notas
  for each row execute function public.fiscal_recebimento_limpar();

-- títulos automáticos em aberto de notas ainda não recebidas: cancelados até o recebimento
update public.fin_titulos t set status = 'cancelado', motivo_cancelamento = 'Aguardando o recebimento da nota',
       atualizado_em = now(), atualizado_por = 'automático'
  from public.fiscal_notas n
 where t.nota_id = n.id and t.status = 'aberto' and t.origem = 'nota' and t.criado_por = 'automático'
   and n.entrada is distinct from 'lancada';

-- CT-e da NF-e: o CT-e traz as chaves das NF-e transportadas (dados.nfeChaves). Quando a NF-e entra no estoque,
-- o CT-e pendente que a cita é recebido junto (vinculado a ela, na obra da entrada); se o CT-e chega depois da
-- entrada, já nasce recebido. Entrada da NF-e desfeita: o CT-e recebido automaticamente volta para pendente.
create or replace function public.fiscal_cte_auto()
returns trigger language plpgsql security definer set search_path = public as $$
declare o public.fiscal_notas;
begin
  if new.tipo = 'cte' then
    -- CT-e novo (ou que ganhou os dados) citando NF-e já lançada no estoque
    if new.entrada = 'pendente' and new.situacao = 'autorizada' and jsonb_typeof(new.dados->'nfeChaves') = 'array'
       and (tg_op = 'INSERT' or old.dados->'nfeChaves' is distinct from new.dados->'nfeChaves' or old.situacao is distinct from new.situacao) then
      select * into o from public.fiscal_notas f
       where f.tipo = 'nfe' and f.entrada = 'lancada' and f.chave in (select jsonb_array_elements_text(new.dados->'nfeChaves'))
       order by f.entrada_em limit 1;
      if found then
        new.entrada := 'lancada'; new.entrada_obra := o.entrada_obra; new.entrada_em := now();
        new.entrada_por := 'automático (entrada da NF-e ' || coalesce(o.numero, '') || ')'; new.nota_origem_id := o.id;
      end if;
    end if;
    return new;
  end if;
  return new;
end $$;
drop trigger if exists fiscal_cte_auto on public.fiscal_notas;
create trigger fiscal_cte_auto before insert or update of dados, situacao on public.fiscal_notas
  for each row execute function public.fiscal_cte_auto();

create or replace function public.fiscal_nfe_cte_entrada()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.tipo <> 'nfe' or new.chave is null then return null; end if;
  if new.entrada = 'lancada' and (tg_op = 'INSERT' or old.entrada is distinct from 'lancada') then
    update public.fiscal_notas c set entrada = 'lancada', entrada_obra = new.entrada_obra, entrada_em = now(),
           entrada_por = 'automático (entrada da NF-e ' || coalesce(new.numero, '') || ')', entrada_ref = null, entrada_obs = null,
           nota_origem_id = new.id, atualizado_em = now()
     where c.tipo = 'cte' and c.entrada = 'pendente' and c.situacao = 'autorizada'
       and jsonb_typeof(c.dados->'nfeChaves') = 'array' and c.dados->'nfeChaves' ? new.chave;
  elsif tg_op = 'UPDATE' and old.entrada = 'lancada' and new.entrada is distinct from 'lancada' then
    update public.fiscal_notas c set entrada = 'pendente', entrada_obra = null, entrada_em = null, entrada_por = null,
           entrada_obs = null, atualizado_em = now()
     where c.tipo = 'cte' and c.nota_origem_id = new.id and c.entrada = 'lancada' and c.entrada_por like 'automático%';
  end if;
  return null;
end $$;
drop trigger if exists fiscal_nfe_cte_entrada on public.fiscal_notas;
create trigger fiscal_nfe_cte_entrada after insert or update of entrada on public.fiscal_notas
  for each row execute function public.fiscal_nfe_cte_entrada();
revoke all on function public.fiscal_cte_auto() from public, anon, authenticated;
revoke all on function public.fiscal_nfe_cte_entrada() from public, anon, authenticated;
revoke all on function public.fiscal_recebimento_limpar() from public, anon, authenticated;

-- CT-e já existentes que citam NF-e lançada no estoque: recebidos agora (o título nasce/reabre pelo gatilho)
update public.fiscal_notas c set entrada = 'lancada', entrada_obra = o.entrada_obra, entrada_em = now(),
       entrada_por = 'automático (entrada da NF-e ' || coalesce(o.numero, '') || ')', nota_origem_id = o.id, atualizado_em = now()
  from public.fiscal_notas o
 where c.tipo = 'cte' and c.entrada = 'pendente' and c.situacao = 'autorizada' and jsonb_typeof(c.dados->'nfeChaves') = 'array'
   and o.tipo = 'nfe' and o.entrada = 'lancada' and c.dados->'nfeChaves' ? o.chave;

notify pgrst, 'reload schema';
