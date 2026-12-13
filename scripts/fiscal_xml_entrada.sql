-- Fiscal / Financeiro: nota lançada no Estoque pelo XML entra no Fiscal na hora (e gera o título a pagar)
--
-- Antes: o título só nascia quando a busca na SEFAZ (módulo Fiscal) trazia o XML completo da nota. Sem a busca
-- rodando, a entrada no estoque não gerava nada no Financeiro.
-- Agora: ao dar entrada por XML, o Estoque envia o XML para fiscal_registrar_xml_entrada. A função lê o XML aqui no
-- banco (não confia nos valores da tela), grava/completa a nota em fiscal_notas como "lançada" na obra da entrada, e o
-- gatilho do Financeiro (fin_nota_mudou) gera os títulos pelas duplicatas (ou pelo prazo padrão).
-- Quando a busca na SEFAZ trouxer a mesma nota, ela é juntada pela chave (unique tipo+chave): não duplica nota nem título,
-- e um cancelamento vindo da SEFAZ cancela o título em aberto, como já acontece.
-- Também: quando a entrada é vinculada a um pedido de compra, os títulos da nota recebem o pedido (e a obra).
--
-- Rodar uma vez no SQL Editor do Supabase do Estoque (depois de fiscal_fase1/2 e financeiro_fase3). Pode rodar de novo.

-- texto do primeiro nó do XPath, com as entidades XML desfeitas
create or replace function public._fiscal_xtxt(p_x xml, p_path text)
returns text language sql immutable set search_path = public as $$
  select nullif(btrim(replace(replace(replace(replace(replace(
           (xpath(p_path, p_x))[1]::text, '&lt;', '<'), '&gt;', '>'), '&quot;', '"'), '&apos;', ''''), '&amp;', '&')), '')
$$;

create or replace function public.fiscal_registrar_xml_entrada(p_xml text, p_ref text, p_obra text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text; x xml; v_chave text; v_emit text; v_dest text; v_cstat text; v_sit text; v_dados jsonb; v_dups jsonb;
  v_id bigint; v_tem boolean; d xml; v_num numeric;
  L constant text := '//*[local-name()="';
begin
  select coalesce(nullif(p.nome, ''), p.email) into v_nome from public.profiles p
   where p.id = auth.uid() and p.ativo
     and (p.papel in ('admin', 'encarregado') or p.setor in ('almoxarifado', 'compras', 'fiscal', 'financeiro'));
  if v_nome is null then raise exception 'Sem permissão para registrar notas.' using errcode = '42501'; end if;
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
            'lancada', p_ref, p_obra, now(), v_nome)
    returning id into v_id;
  else
    -- já existe (veio da SEFAZ): marca a entrada; se só tinha o resumo, completa com o XML da entrada
    update public.fiscal_notas n set
      entrada = 'lancada', entrada_ref = coalesce(p_ref, n.entrada_ref), entrada_obra = coalesce(p_obra, n.entrada_obra),
      entrada_em = now(), entrada_por = v_nome, entrada_obs = null,
      tem_xml = true,
      xml = case when n.tem_xml then n.xml else p_xml end,
      dados = case when n.tem_xml then n.dados else n.dados || v_dados end,
      atualizado_em = now()
     where n.id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'chave', v_chave, 'titulos', (select count(*) from public.fin_titulos where nota_id = v_id));
end $$;

revoke all on function public._fiscal_xtxt(xml, text) from public, anon, authenticated;
revoke all on function public.fiscal_registrar_xml_entrada(text, text, text) from public, anon;
grant execute on function public.fiscal_registrar_xml_entrada(text, text, text) to authenticated;

-- Entrada vinculada a pedido de compra: os títulos da nota ganham o pedido (e a obra, se faltar)
create or replace function public.fin_receb_pedido_titulos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.nota_id is null then return null; end if;
  update public.fin_titulos t set pedido_id = new.pedido_id,
         obra_id = coalesce(t.obra_id, p.obra_id), obra_nome = coalesce(t.obra_nome, p.obra_nome), atualizado_em = now()
    from public.compras_pedidos p
   where p.id = new.pedido_id and t.pedido_id is null
     and t.nota_id in (select n.id from public.fiscal_notas n where n.entrada_ref = new.nota_id);
  return null;
end $$;
revoke all on function public.fin_receb_pedido_titulos() from public, anon, authenticated;
drop trigger if exists fin_receb_pedido_titulos on public.compras_pc_recebimentos;
create trigger fin_receb_pedido_titulos after insert on public.compras_pc_recebimentos
  for each row execute function public.fin_receb_pedido_titulos();

notify pgrst, 'reload schema';
