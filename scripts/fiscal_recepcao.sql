-- Fiscal: base de recepção de notas (XML) antes da entrada no estoque + título só na entrada
--
-- * Recepção: no módulo Fiscal, "Importar XML" grava a nota (lida aqui no banco) com a entrada no estoque PENDENTE.
--   Depois, "Dar entrada" na nota abre a Entrada / Nota Fiscal com o XML. A entrada direta por XML no Estoque continua.
-- * Financeiro: o título de NF-e só é gerado quando a nota fica LANÇADA no estoque (CT-e e NFS-e, que não entram
--   no estoque, continuam gerando na recepção). "Gerar títulos" na Conferência continua gerando a qualquer momento.
-- * Entrada desfeita (nota excluída no Estoque): a nota volta para a recepção (entrada pendente) e o título em aberto
--   é cancelado ("Entrada no estoque desfeita"); pago ganha alerta. Dar entrada de novo reabre os mesmos títulos.
--
-- ATENÇÃO: scripts/fiscal_recebimento.sql (título só de nota recebida, NFS-e/CT-e inclusive) substitui fin_gerar_titulos_nota
-- e fin_nota_mudou daqui. Se rodar este script de novo, rode fiscal_recebimento.sql em seguida.
-- Rodar uma vez no SQL Editor do Supabase do Estoque, depois de fiscal_xml_entrada.sql. Pode rodar de novo.

-- leitura e gravação do XML (comum à recepção e à entrada)
create or replace function public._fiscal_xml_gravar(p_xml text, p_ref text, p_obra text, p_lancar boolean, p_nome text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text; x xml; v_chave text; v_emit text; v_dest text; v_cstat text; v_sit text; v_dados jsonb; v_dups jsonb;
  v_id bigint; v_tem boolean; d xml; v_num numeric; v_novo boolean := false;
  L constant text := '//*[local-name()="';
begin
  v_nome := p_nome;
  if p_xml is null or length(p_xml) < 200 then raise exception 'XML vazio.' using errcode = 'P0001'; end if;
  if length(p_xml) > 5000000 then raise exception 'XML grande demais.' using errcode = 'P0001'; end if;

  begin
    x := xmlparse(document regexp_replace(p_xml, '^[\s﻿]*<\?xml[^>]*\?>', ''));
  exception when others then raise exception 'XML inválido.' using errcode = 'P0001';
  end;

  v_chave := regexp_replace(coalesce(_fiscal_xtxt(x, L || 'infNFe"]/@Id'), _fiscal_xtxt(x, L || 'chNFe"]/text()'), ''), '\D', '', 'g');
  if length(v_chave) <> 44 then raise exception 'XML sem chave de acesso de NF-e.' using errcode = 'P0001'; end if;
  v_emit := regexp_replace(coalesce(_fiscal_xtxt(x, L || 'emit"]/*[local-name()="CNPJ"]/text()'),
                                    _fiscal_xtxt(x, L || 'emit"]/*[local-name()="CPF"]/text()'), ''), '\D', '', 'g');
  v_dest := regexp_replace(coalesce(_fiscal_xtxt(x, L || 'dest"]/*[local-name()="CNPJ"]/text()'),
                                    _fiscal_xtxt(x, L || 'dest"]/*[local-name()="CPF"]/text()'), ''), '\D', '', 'g');
  -- a chave tem o CNPJ do emitente (posições 7 a 20): confere com o XML
  if length(v_emit) = 14 and substr(v_chave, 7, 14) <> v_emit then
    raise exception 'A chave de acesso não corresponde ao emitente do XML.' using errcode = 'P0001'; end if;
  if v_dest = '' then raise exception 'XML sem destinatário.' using errcode = 'P0001'; end if;

  v_cstat := _fiscal_xtxt(x, L || 'protNFe"]//*[local-name()="cStat"]/text()');
  v_sit := case when v_cstat in ('101', '151', '135') then 'cancelada' when v_cstat in ('110', '301', '302', '303') then 'denegada' else 'autorizada' end;

  v_dups := '[]'::jsonb;
  for d in select unnest(xpath(L || 'cobr"]/*[local-name()="dup"]', x)) loop
    v_num := nullif(_fiscal_xtxt(d, '/*/*[local-name()="vDup"]/text()'), '')::numeric;
    v_dups := v_dups || jsonb_build_array(jsonb_build_object(
      'nDup', _fiscal_xtxt(d, '/*/*[local-name()="nDup"]/text()'),
      'dVenc', left(_fiscal_xtxt(d, '/*/*[local-name()="dVenc"]/text()'), 10),
      'vDup', v_num));
  end loop;

  v_dados := jsonb_strip_nulls(jsonb_build_object(
    'tpNF', _fiscal_xtxt(x, L || 'ide"]/*[local-name()="tpNF"]/text()'),
    'natOp', _fiscal_xtxt(x, L || 'ide"]/*[local-name()="natOp"]/text()'),
    'cStat', v_cstat,
    'cSit', case v_sit when 'cancelada' then '3' when 'denegada' then '2' else '1' end,
    'nProt', _fiscal_xtxt(x, L || 'protNFe"]//*[local-name()="nProt"]/text()'),
    'vBCIBSCBS', _fiscal_xtxt(x, L || 'IBSCBSTot"]/*[local-name()="vBCIBSCBS"]/text()')::numeric,
    'vIBS', _fiscal_xtxt(x, L || 'IBSCBSTot"]/*[local-name()="gIBS"]/*[local-name()="vIBS"]/text()')::numeric,
    'vCBS', _fiscal_xtxt(x, L || 'IBSCBSTot"]/*[local-name()="gCBS"]/*[local-name()="vCBS"]/text()')::numeric,
    'duplicatas', v_dups,
    'origemXml', 'entrada_estoque',
    'semProtocolo', case when v_cstat is null then true end));

  select id, tem_xml into v_id, v_tem from public.fiscal_notas where tipo = 'nfe' and chave = v_chave;
  if v_id is null then
    insert into public.fiscal_notas (tipo, chave, cnpj_interessado, numero, serie, emitente, cnpj_emitente, destinatario, cnpj_destinatario,
                                     valor, data_emissao, situacao, tem_xml, xml, dados,
                                     entrada, entrada_ref, entrada_obra, entrada_em, entrada_por)
    values ('nfe', v_chave, v_dest,
            ltrim(_fiscal_xtxt(x, L || 'ide"]/*[local-name()="nNF"]/text()'), '0'),
            _fiscal_xtxt(x, L || 'ide"]/*[local-name()="serie"]/text()'),
            _fiscal_xtxt(x, L || 'emit"]/*[local-name()="xNome"]/text()'), nullif(v_emit, ''),
            _fiscal_xtxt(x, L || 'dest"]/*[local-name()="xNome"]/text()'), v_dest,
            _fiscal_xtxt(x, L || 'ICMSTot"]/*[local-name()="vNF"]/text()')::numeric,
            left(coalesce(_fiscal_xtxt(x, L || 'ide"]/*[local-name()="dhEmi"]/text()'), _fiscal_xtxt(x, L || 'ide"]/*[local-name()="dEmi"]/text()')), 10)::date,
            v_sit, true, p_xml, v_dados,
            case when p_lancar then 'lancada' else 'pendente' end, case when p_lancar then p_ref end, case when p_lancar then p_obra end,
            case when p_lancar then now() end, case when p_lancar then v_nome end)
    returning id into v_id;
    v_novo := true;
  elsif not p_lancar then
    -- recepção de nota que já existe: só completa o XML se ainda era o resumo (não mexe na entrada)
    update public.fiscal_notas n set tem_xml = true, xml = p_xml, dados = n.dados || v_dados, atualizado_em = now()
     where n.id = v_id and not n.tem_xml;
  else
    -- já existe (veio da SEFAZ ou da recepção): marca a entrada; se só tinha o resumo, completa com o XML da entrada
    update public.fiscal_notas n set
      entrada = 'lancada', entrada_ref = coalesce(p_ref, n.entrada_ref), entrada_obra = coalesce(p_obra, n.entrada_obra),
      entrada_em = now(), entrada_por = v_nome, entrada_obs = null,
      tem_xml = true,
      xml = case when n.tem_xml then n.xml else p_xml end,
      dados = case when n.tem_xml then n.dados else n.dados || v_dados end,
      atualizado_em = now()
     where n.id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'chave', v_chave, 'novo', v_novo,
    'numero', (select numero from public.fiscal_notas where id = v_id), 'emitente', (select emitente from public.fiscal_notas where id = v_id),
    'entrada', (select entrada from public.fiscal_notas where id = v_id),
    'titulos', (select count(*) from public.fin_titulos where nota_id = v_id and status <> 'cancelado'));
end $$;


-- quem pode receber/lançar notas por XML
create or replace function public._fiscal_pode_xml()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(p.nome, ''), p.email) from public.profiles p
   where p.id = auth.uid() and p.ativo
     and (p.papel in ('admin', 'encarregado') or p.setor in ('almoxarifado', 'compras', 'fiscal', 'financeiro') or coalesce(p.acesso_fiscal, false))
$$;

-- entrada no estoque por XML (lançada na obra da entrada; gera o título)
create or replace function public.fiscal_registrar_xml_entrada(p_xml text, p_ref text, p_obra text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public._fiscal_pode_xml();
begin
  if v_nome is null then raise exception 'Sem permissão para registrar notas.' using errcode = '42501'; end if;
  return public._fiscal_xml_gravar(p_xml, p_ref, p_obra, true, v_nome);
end $$;

-- recepção no Fiscal (entrada no estoque pendente; sem título até a entrada)
create or replace function public.fiscal_importar_xml(p_xml text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public._fiscal_pode_xml();
begin
  if v_nome is null then raise exception 'Sem permissão para importar notas no Fiscal.' using errcode = '42501'; end if;
  return public._fiscal_xml_gravar(p_xml, null, null, false, v_nome);
end $$;

revoke all on function public._fiscal_xml_gravar(text, text, text, boolean, text) from public, anon, authenticated;
revoke all on function public._fiscal_pode_xml() from public, anon, authenticated;
revoke all on function public.fiscal_registrar_xml_entrada(text, text, text) from public, anon;
revoke all on function public.fiscal_importar_xml(text) from public, anon;
grant execute on function public.fiscal_registrar_xml_entrada(text, text, text) to authenticated;
grant execute on function public.fiscal_importar_xml(text) to authenticated;

-- títulos: NF-e só com entrada no estoque; entrada desfeita reabre os mesmos títulos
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
  -- NF-e: o título só nasce com a entrada no estoque (CT-e e NFS-e não entram no estoque: geram na recepção)
  if not p_forcar and n.tipo = 'nfe' and n.entrada is distinct from 'lancada' then return 0; end if;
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
     where nota_id = n.id and status = 'cancelado' and motivo_cancelamento = 'Entrada no estoque desfeita';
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
            coalesce(n.data_emissao, current_date) + cfg.prazo_padrao, coalesce(n.data_emissao, current_date) + cfg.prazo_padrao, true, v_total,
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
  -- NF-e fora do estoque (recepção, ignorada ou entrada desfeita): sem título; se a entrada foi desfeita, cancela o aberto
  if new.tipo = 'nfe' and new.entrada is distinct from 'lancada' then
    if tg_op = 'UPDATE' and old.entrada = 'lancada' then
      update public.fin_titulos set status = 'cancelado', motivo_cancelamento = 'Entrada no estoque desfeita', atualizado_em = now(), atualizado_por = 'automático'
       where nota_id = new.id and status = 'aberto' and origem = 'nota';
      update public.fin_titulos set alerta = 'Entrada no estoque desfeita com título pago: confira com o fornecedor', atualizado_em = now()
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
create trigger fin_nota_mudou after insert or update of tem_xml, situacao, manifestacao, entrada, entrada_obra, entrada_ref, pedido_id
  on public.fiscal_notas for each row execute function public.fin_nota_mudou();


-- Nota excluída no Estoque (movimentações da entrada apagadas): a nota volta para a recepção no Fiscal
create or replace function public.fiscal_mov_excluido()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.tipo = 'entrada' and old.nota_id is not null
     and not exists (select 1 from public.movimentos_estoque where nota_id = old.nota_id) then
    update public.fiscal_notas set entrada = 'pendente', entrada_ref = null, entrada_obra = null, entrada_em = null,
           entrada_por = null, entrada_obs = null, atualizado_em = now()
     where entrada_ref = old.nota_id and entrada = 'lancada';
  end if;
  return null;
end $$;
revoke all on function public.fiscal_mov_excluido() from public, anon, authenticated;
drop trigger if exists fiscal_mov_excluido on public.movimentos_estoque;
create trigger fiscal_mov_excluido after delete on public.movimentos_estoque
  for each row execute function public.fiscal_mov_excluido();

notify pgrst, 'reload schema';
