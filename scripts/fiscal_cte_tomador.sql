-- Fiscal: CT-e só é lançado (recebido / gera título) quando o TOMADOR do serviço é uma empresa cadastrada
--
-- * Tomador = quem paga o frete (dados.tomadorCnpj, lido do CT-e: remetente, expedidor, recebedor, destinatário
--   ou o tomador informado). A SEFAZ entrega à empresa todo CT-e em que ela aparece (ex.: compras do Mercado Livre
--   com frete pago pelo vendedor); só o que ela paga vira título.
-- * Empresas cadastradas = Cadastros › Empresas do Estoque (CNPJ exato, filial incluída).
-- * CT-e com tomador de fora: entrada "ignorada" (sem título) com o motivo; não é recebido junto com a NF-e e
--   "Registrar recebimento" recusa. Se a empresa for cadastrada depois, "Voltar para pendente" e registrar.
-- * CT-e sem tomador identificado no XML: segue liberado (decisão manual).
-- * Ajuste dos já gravados: CT-e de tomador de fora pendentes ou recebidos automaticamente passam a "sem título";
--   título em aberto deles é cancelado (motivo "Tomador do frete não é empresa cadastrada").
--
-- Rodar no SQL Editor do Supabase do Estoque, depois de fiscal_recebimento.sql. Pode rodar de novo.

-- CNPJ está em Cadastros › Empresas (estado do app em app_kv)
create or replace function public.fiscal_empresa_cadastrada(p_cnpj text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.app_kv k, jsonb_array_elements(case when jsonb_typeof(k.value->'empresas') = 'array' then k.value->'empresas' else '[]'::jsonb end) e
     where regexp_replace(coalesce(e->>'cnpj', ''), '\D', '', 'g') = regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g')
       and length(regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g')) >= 11)
$$;

-- CT-e pode ser lançado? (sem tomador identificado: sim)
create or replace function public.fiscal_cte_tomador_ok(p_dados jsonb)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(nullif(regexp_replace(coalesce(p_dados->>'tomadorCnpj', ''), '\D', '', 'g'), ''), '') = ''
      or public.fiscal_empresa_cadastrada(p_dados->>'tomadorCnpj')
$$;

create or replace function public.fiscal_cte_motivo_tomador(p_dados jsonb)
returns text language sql immutable as $$
  select 'Tomador do frete não é empresa cadastrada: ' || coalesce(nullif(p_dados->>'tomadorNome', ''), 'sem nome')
         || ' (' || coalesce(p_dados->>'tomadorCnpj', '') || ')'
$$;

-- CT-e novo: tomador de fora fica sem título; tomador da casa citando NF-e lançada é recebido junto com ela
create or replace function public.fiscal_cte_auto()
returns trigger language plpgsql security definer set search_path = public as $$
declare o public.fiscal_notas;
begin
  if new.tipo <> 'cte' or new.entrada <> 'pendente' then return new; end if;
  if tg_op = 'UPDATE' and old.dados is not distinct from new.dados and old.situacao is not distinct from new.situacao then return new; end if;
  if not public.fiscal_cte_tomador_ok(new.dados) then
    new.entrada := 'ignorada'; new.entrada_obs := public.fiscal_cte_motivo_tomador(new.dados);
    new.entrada_por := 'automático'; new.entrada_em := now();
    return new;
  end if;
  if new.situacao = 'autorizada' and jsonb_typeof(new.dados->'nfeChaves') = 'array' then
    select * into o from public.fiscal_notas f
     where f.tipo = 'nfe' and f.entrada = 'lancada' and f.chave in (select jsonb_array_elements_text(new.dados->'nfeChaves'))
     order by f.entrada_em limit 1;
    if found then
      new.entrada := 'lancada'; new.entrada_obra := o.entrada_obra; new.entrada_em := now();
      new.entrada_por := 'automático (entrada da NF-e ' || coalesce(o.numero, '') || ')'; new.nota_origem_id := o.id;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists fiscal_cte_auto on public.fiscal_notas;
create trigger fiscal_cte_auto before insert or update of dados, situacao on public.fiscal_notas
  for each row execute function public.fiscal_cte_auto();

-- entrada da NF-e: recebe só os CT-e de tomador cadastrado
create or replace function public.fiscal_nfe_cte_entrada()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.tipo <> 'nfe' or new.chave is null then return null; end if;
  if new.entrada = 'lancada' and (tg_op = 'INSERT' or old.entrada is distinct from 'lancada') then
    update public.fiscal_notas c set entrada = 'lancada', entrada_obra = new.entrada_obra, entrada_em = now(),
           entrada_por = 'automático (entrada da NF-e ' || coalesce(new.numero, '') || ')', entrada_ref = null, entrada_obs = null,
           nota_origem_id = new.id, atualizado_em = now()
     where c.tipo = 'cte' and c.entrada = 'pendente' and c.situacao = 'autorizada'
       and jsonb_typeof(c.dados->'nfeChaves') = 'array' and c.dados->'nfeChaves' ? new.chave
       and public.fiscal_cte_tomador_ok(c.dados);
  elsif tg_op = 'UPDATE' and old.entrada = 'lancada' and new.entrada is distinct from 'lancada' then
    update public.fiscal_notas c set entrada = 'pendente', entrada_obra = null, entrada_em = null, entrada_por = null,
           entrada_obs = null, atualizado_em = now()
     where c.tipo = 'cte' and c.nota_origem_id = new.id and c.entrada = 'lancada' and c.entrada_por like 'automático%';
  end if;
  return null;
end $$;

-- Registrar recebimento: CT-e exige tomador cadastrado
create or replace function public.fiscal_registrar_recebimento(p_id bigint, p_obra text, p_vencimento date, p_pedido bigint,
                                                               p_origem_id bigint, p_obs text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public._fiscal_pode_xml(); n public.fiscal_notas; o public.fiscal_notas; v_obra text;
begin
  if v_nome is null then raise exception 'Sem permissão para registrar o recebimento de notas.' using errcode = '42501'; end if;
  select * into n from public.fiscal_notas where id = p_id for update;
  if not found then raise exception 'Nota não encontrada.' using errcode = 'P0001'; end if;
  if n.tipo not in ('nfse', 'cte') then raise exception 'NF-e é recebida pela entrada no estoque.' using errcode = 'P0001'; end if;
  if n.tipo = 'cte' and not public.fiscal_cte_tomador_ok(n.dados) then
    raise exception '%. Só é lançado o CT-e cujo tomador está em Cadastros › Empresas.', public.fiscal_cte_motivo_tomador(n.dados) using errcode = 'P0001'; end if;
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

revoke all on function public.fiscal_empresa_cadastrada(text) from public, anon;
revoke all on function public.fiscal_cte_tomador_ok(jsonb) from public, anon;
revoke all on function public.fiscal_cte_auto() from public, anon, authenticated;
revoke all on function public.fiscal_nfe_cte_entrada() from public, anon, authenticated;
revoke all on function public.fiscal_registrar_recebimento(bigint, text, date, bigint, bigint, text) from public, anon;
grant execute on function public.fiscal_empresa_cadastrada(text) to authenticated;
grant execute on function public.fiscal_cte_tomador_ok(jsonb) to authenticated;
grant execute on function public.fiscal_registrar_recebimento(bigint, text, date, bigint, bigint, text) to authenticated;

-- já gravados: CT-e de tomador de fora pendente, ou recebido automaticamente, fica sem título (o gatilho do
-- Financeiro cancela o título em aberto do que estava recebido; aqui o motivo fica explícito)
update public.fiscal_notas c set entrada = 'ignorada', entrada_obs = public.fiscal_cte_motivo_tomador(c.dados),
       entrada_por = 'automático', entrada_em = now(), atualizado_em = now()
 where c.tipo = 'cte' and not public.fiscal_cte_tomador_ok(c.dados)
   and (c.entrada = 'pendente' or (c.entrada = 'lancada' and c.entrada_por like 'automático%'));

update public.fin_titulos t set motivo_cancelamento = 'Tomador do frete não é empresa cadastrada'
  from public.fiscal_notas c
 where t.nota_id = c.id and c.tipo = 'cte' and c.entrada = 'ignorada' and c.entrada_obs like 'Tomador do frete não é empresa cadastrada%'
   and t.status = 'cancelado' and t.motivo_cancelamento in ('Recebimento desfeito', 'Aguardando o recebimento da nota');

notify pgrst, 'reload schema';
