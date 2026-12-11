-- Compras · Fornecedores do Painel de Suprimentos dentro do Estoque (compras_fornecedores).
-- Projeto Estoque. Rodar DEPOIS de compras_fornecedor_ficha.sql. Pode rodar de novo sem problema.
--
-- A função compras-estoque-sync do Painel (projeto xuukjnpkltvgzjfgivnd), chamada pelo Estoque com o login do
-- usuário, já leva os fornecedores do Estoque para o Painel. Agora ela também devolve os do Painel, chamando
-- compras_fornecedores_do_painel COM O MESMO LOGIN (só quem pode cadastrar fornecedores no módulo de compras):
--   • acha o fornecedor pelo vínculo (painel_id, ou o estoque_id que o Painel guardou), senão pelo CNPJ/CPF,
--     senão pelo nome (quando não há CNPJ);
--   • não achou → cadastra aqui com a ficha completa;
--   • achou → se a ficha do Painel é mais nova, os dados da ficha passam a ser os dele; senão só completa o que
--     aqui está vazio. Situação (ativo) e observação interna do Estoque não mudam.
--   • CNPJ repetido no Painel (dois cadastros para a mesma empresa): só o primeiro é ligado; os outros são contados
--     como "repetidos" e não entram.

create or replace function public.compras_fornecedores_do_painel(p_fornecedores jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_acesso();
  e jsonb; r public.compras_fornecedores%rowtype; v_id bigint; v_pid bigint; v_link bigint; v_doc text; v_atual timestamptz;
  v_novos int := 0; v_atual_n int := 0; v_rep int := 0; v_erros int := 0; v_ign int := 0;
begin
  if v_nome is null then raise exception 'Sem acesso ao cadastro de fornecedores do módulo de compras.' using errcode = 'P0001'; end if;
  if jsonb_typeof(p_fornecedores) is distinct from 'array' then raise exception 'p_fornecedores precisa ser uma lista' using errcode = 'P0001'; end if;
  for e in select x from jsonb_array_elements(p_fornecedores) x where jsonb_typeof(x) = 'object' order by (x->>'id')::bigint loop
    begin
      v_pid := nullif(e->>'id', '')::bigint;
      if nullif(btrim(e->>'nome'), '') is null or v_pid is null then v_ign := v_ign + 1; continue; end if;
      -- registro tipado com as colunas daqui (as chaves da ficha são as mesmas nos dois sistemas)
      r := jsonb_populate_record(null::public.compras_fornecedores,
             e - 'id' - 'ficha_token' - 'painel_id' - 'criado_por' - 'criado_por_nome' - 'criado_em' - 'atualizado_em' - 'estoque_id');
      v_doc := nullif(regexp_replace(coalesce(r.cnpj, ''), '\D', '', 'g'), '');
      if v_doc is not null and length(v_doc) not in (11, 14) then v_doc := null; end if;
      r.cnpj := coalesce(v_doc, nullif(btrim(r.cnpj), ''));
      r.telefone := nullif(regexp_replace(coalesce(r.telefone, ''), '\D', '', 'g'), '');
      if length(r.telefone) in (10, 11) then r.telefone := '55' || r.telefone; end if;
      r.uf := nullif(upper(btrim(coalesce(r.uf, ''))), '');
      if r.uf !~ '^[A-Z]{2}$' then r.uf := null; end if;
      if r.municipio_ibge !~ '^[0-9]{7}$' then r.municipio_ibge := null; end if;
      if r.regime_ibs_cbs not in ('regular','simples','simples_por_fora','nao_contribuinte') then r.regime_ibs_cbs := null; end if;
      if r.regime_federal not in ('lucro_real','lucro_presumido','lucro_arbitrado','simples','mei','produtor_rural','pessoa_fisica','outro') then r.regime_federal := null; end if;
      if r.tratamento_ibs_cbs not in ('padrao','reducao_30','reducao_60','aliquota_zero','isencao','monofasico','especifico_outro','varios') then r.tratamento_ibs_cbs := null; end if;
      if r.documento_fiscal not in ('nfe','nfse','ambos','nfce','outro') then r.documento_fiscal := null; end if;
      if r.ficha_atualizada_via not in ('link','painel') then r.ficha_atualizada_via := null; end if;
      if r.aliq_cbs_padrao not between 0 and 100 then r.aliq_cbs_padrao := null; end if;
      if r.aliq_ibs_padrao not between 0 and 100 then r.aliq_ibs_padrao := null; end if;
      r.tipo_pessoa := case when length(v_doc) = 11 then 'pf' else coalesce(nullif(r.tipo_pessoa, ''), 'pj') end;
      r.declaracao_aceita := coalesce(r.declaracao_aceita, false);

      v_id := null;
      select id into v_id from public.compras_fornecedores where painel_id = v_pid order by id limit 1;
      if v_id is null and nullif(e->>'estoque_id', '') is not null then
        select id into v_id from public.compras_fornecedores
         where id = (e->>'estoque_id')::bigint and (painel_id is null or painel_id = v_pid);
      end if;
      if v_id is null and v_doc is not null then
        select id, painel_id into v_id, v_link from public.compras_fornecedores
         where regexp_replace(coalesce(cnpj, ''), '\D', '', 'g') = v_doc order by id limit 1;
        if v_id is not null and v_link is not null and v_link <> v_pid then v_rep := v_rep + 1; continue; end if;
      end if;
      if v_id is null and v_doc is null then
        select id into v_id from public.compras_fornecedores
         where upper(btrim(nome)) = upper(btrim(r.nome)) and nullif(regexp_replace(coalesce(cnpj, ''), '\D', '', 'g'), '') is null
           and painel_id is null order by id limit 1;
      end if;

      if v_id is null then
        insert into public.compras_fornecedores (nome, cnpj, contato, telefone, email, cidade, uf, insumos, observacao, ativo,
          regime_ibs_cbs, aliq_cbs_padrao, aliq_ibs_padrao, painel_id, criado_por_nome,
          tipo_pessoa, nome_fantasia, inscricao_estadual, inscricao_municipal, cnae_principal, cep, logradouro, numero, complemento,
          bairro, municipio_ibge, email_nfe, contador_nome, contador_contato, regime_federal, opcao_regular_periodo,
          tratamento_ibs_cbs, cst_ibs_cbs, cclasstrib, ncm_nbs, documento_fiscal, obs_tributaria,
          banco, agencia, conta, pix_chave, declarante_nome, declarante_cargo, declaracao_aceita,
          ficha_atualizada_em, ficha_atualizada_via, ficha_atualizada_por_nome)
        values (r.nome, r.cnpj, r.contato, r.telefone, r.email, r.cidade, r.uf, r.insumos, r.observacao, coalesce(r.ativo, true),
          r.regime_ibs_cbs, r.aliq_cbs_padrao, r.aliq_ibs_padrao, v_pid, 'Painel de Suprimentos',
          r.tipo_pessoa, r.nome_fantasia, r.inscricao_estadual, r.inscricao_municipal, r.cnae_principal, r.cep, r.logradouro, r.numero, r.complemento,
          r.bairro, r.municipio_ibge, r.email_nfe, r.contador_nome, r.contador_contato, r.regime_federal, r.opcao_regular_periodo,
          r.tratamento_ibs_cbs, r.cst_ibs_cbs, r.cclasstrib, r.ncm_nbs, r.documento_fiscal, r.obs_tributaria,
          r.banco, r.agencia, r.conta, r.pix_chave, r.declarante_nome, r.declarante_cargo, r.declaracao_aceita,
          r.ficha_atualizada_em, r.ficha_atualizada_via, r.ficha_atualizada_por_nome);
        v_novos := v_novos + 1;
        continue;
      end if;

      select ficha_atualizada_em into v_atual from public.compras_fornecedores where id = v_id for update;
      if r.ficha_atualizada_em is not null and (v_atual is null or r.ficha_atualizada_em > v_atual) then
        -- ficha do Painel mais nova: os dados da ficha passam a ser os dele (o que ele não tem fica como está)
        update public.compras_fornecedores set
          nome = r.nome, cnpj = coalesce(r.cnpj, cnpj), contato = coalesce(r.contato, contato),
          telefone = case when length(r.telefone) >= 12 then r.telefone else telefone end,
          email = coalesce(r.email, email), cidade = coalesce(r.cidade, cidade), uf = coalesce(r.uf, uf), insumos = coalesce(insumos, r.insumos),
          tipo_pessoa = r.tipo_pessoa, nome_fantasia = r.nome_fantasia, inscricao_estadual = r.inscricao_estadual,
          inscricao_municipal = r.inscricao_municipal, cnae_principal = r.cnae_principal, cep = r.cep, logradouro = r.logradouro,
          numero = r.numero, complemento = r.complemento, bairro = r.bairro, municipio_ibge = coalesce(r.municipio_ibge, municipio_ibge),
          email_nfe = r.email_nfe, contador_nome = r.contador_nome, contador_contato = r.contador_contato,
          regime_federal = r.regime_federal, regime_ibs_cbs = r.regime_ibs_cbs, opcao_regular_periodo = r.opcao_regular_periodo,
          tratamento_ibs_cbs = r.tratamento_ibs_cbs, aliq_cbs_padrao = r.aliq_cbs_padrao, aliq_ibs_padrao = r.aliq_ibs_padrao,
          cst_ibs_cbs = r.cst_ibs_cbs, cclasstrib = r.cclasstrib, ncm_nbs = r.ncm_nbs, documento_fiscal = r.documento_fiscal,
          obs_tributaria = r.obs_tributaria, banco = r.banco, agencia = r.agencia, conta = r.conta, pix_chave = r.pix_chave,
          declarante_nome = r.declarante_nome, declarante_cargo = r.declarante_cargo, declaracao_aceita = r.declaracao_aceita,
          ficha_atualizada_em = r.ficha_atualizada_em, ficha_atualizada_via = coalesce(r.ficha_atualizada_via, 'painel'),
          ficha_atualizada_por_nome = coalesce(r.ficha_atualizada_por_nome, 'Painel de Suprimentos'),
          painel_id = v_pid, atualizado_em = now()
        where id = v_id;
      else
        -- ficha daqui igual ou mais nova: só completa o que está vazio
        update public.compras_fornecedores set
          cnpj = coalesce(nullif(cnpj, ''), r.cnpj), contato = coalesce(contato, r.contato), email = coalesce(email, r.email),
          telefone = coalesce(telefone, r.telefone), cidade = coalesce(cidade, r.cidade), uf = coalesce(uf, r.uf), insumos = coalesce(insumos, r.insumos),
          nome_fantasia = coalesce(nome_fantasia, r.nome_fantasia), inscricao_estadual = coalesce(inscricao_estadual, r.inscricao_estadual),
          inscricao_municipal = coalesce(inscricao_municipal, r.inscricao_municipal), cnae_principal = coalesce(cnae_principal, r.cnae_principal),
          cep = coalesce(cep, r.cep), logradouro = coalesce(logradouro, r.logradouro), numero = coalesce(numero, r.numero),
          complemento = coalesce(complemento, r.complemento), bairro = coalesce(bairro, r.bairro), municipio_ibge = coalesce(municipio_ibge, r.municipio_ibge),
          email_nfe = coalesce(email_nfe, r.email_nfe), contador_nome = coalesce(contador_nome, r.contador_nome),
          contador_contato = coalesce(contador_contato, r.contador_contato), regime_federal = coalesce(regime_federal, r.regime_federal),
          regime_ibs_cbs = coalesce(regime_ibs_cbs, r.regime_ibs_cbs), tratamento_ibs_cbs = coalesce(tratamento_ibs_cbs, r.tratamento_ibs_cbs),
          aliq_cbs_padrao = coalesce(aliq_cbs_padrao, r.aliq_cbs_padrao), aliq_ibs_padrao = coalesce(aliq_ibs_padrao, r.aliq_ibs_padrao),
          cst_ibs_cbs = coalesce(cst_ibs_cbs, r.cst_ibs_cbs), cclasstrib = coalesce(cclasstrib, r.cclasstrib), ncm_nbs = coalesce(ncm_nbs, r.ncm_nbs),
          documento_fiscal = coalesce(documento_fiscal, r.documento_fiscal), banco = coalesce(banco, r.banco), agencia = coalesce(agencia, r.agencia),
          conta = coalesce(conta, r.conta), pix_chave = coalesce(pix_chave, r.pix_chave),
          painel_id = v_pid
        where id = v_id;
      end if;
      v_atual_n := v_atual_n + 1;
    exception when others then
      v_erros := v_erros + 1;
      raise warning 'compras_fornecedores_do_painel: painel id % — %', e->>'id', sqlerrm;
    end;
  end loop;
  return jsonb_build_object('novos', v_novos, 'atualizados', v_atual_n, 'repetidos', v_rep, 'ignorados', v_ign, 'erros', v_erros);
end $$;
revoke all on function public.compras_fornecedores_do_painel(jsonb) from public, anon;
grant execute on function public.compras_fornecedores_do_painel(jsonb) to authenticated;

notify pgrst, 'reload schema';
