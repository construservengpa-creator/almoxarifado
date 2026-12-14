-- Financeiro: boletos (código de barras / linha digitável), contas bancárias e lotes de pagamento (remessa CNAB 240
-- para o banco — Multipag Bradesco) com leitura do retorno.
--
-- * Boleto no título: a tela lê a linha digitável / código de barras (confere os dígitos) e grava aqui o código
--   de barras de 44 dígitos, o tipo (bancário ou arrecadação/concessionária), o banco, o valor e o vencimento.
--   O mesmo boleto não pode estar em dois títulos em aberto.
-- * Contas bancárias pagadoras: empresa (CNPJ), banco, agência, conta, convênio do Multipag e o último número
--   sequencial de arquivo (NSA) — cada remessa usa o próximo.
-- * Lote de pagamento: títulos em aberto com boleto, uma conta e a data do pagamento. "Gerar arquivo" reserva o NSA;
--   a tela monta o arquivo CNAB 240 e guarda aqui (o arquivo fica disponível para baixar de novo). Título em lote
--   ativo não entra em outro lote.
-- * Retorno: a tela lê o arquivo de retorno do banco e manda, por título, as ocorrências. 00 = pago (baixa o título
--   com a data e o valor do banco); BD = agendado; outras = rejeitado (o título sai do lote e volta a ficar livre).
--
-- Rodar no SQL Editor do Supabase do Estoque, depois de financeiro_fase3.sql. Pode rodar de novo.

-- ---------------------------------------------------------------------------------------------
-- Boleto no título
alter table public.fin_titulos add column if not exists boleto_codigo text;       -- código de barras (44 dígitos)
alter table public.fin_titulos add column if not exists boleto_linha text;        -- linha digitável como lida
alter table public.fin_titulos add column if not exists boleto_tipo text check (boleto_tipo in ('bancario', 'arrecadacao'));
alter table public.fin_titulos add column if not exists boleto_banco text;        -- banco emissor (3 dígitos) ou segmento da arrecadação
alter table public.fin_titulos add column if not exists boleto_valor numeric;
alter table public.fin_titulos add column if not exists boleto_vencimento date;
alter table public.fin_titulos add column if not exists boleto_em timestamptz;
alter table public.fin_titulos add column if not exists boleto_por text;
alter table public.fin_titulos add column if not exists lote_id bigint;           -- lote de pagamento ativo
alter table public.fin_titulos add column if not exists remessa_status text check (remessa_status in ('em_lote', 'enviado', 'agendado', 'rejeitado', 'pago'));
alter table public.fin_titulos add column if not exists remessa_ocorrencia text;
create unique index if not exists fin_titulos_boleto_un on public.fin_titulos (boleto_codigo) where boleto_codigo is not null and status <> 'cancelado';
create index if not exists fin_titulos_lote_idx on public.fin_titulos (lote_id) where lote_id is not null;

-- ---------------------------------------------------------------------------------------------
-- Contas bancárias pagadoras
create table if not exists public.fin_contas_bancarias (
  id bigint generated always as identity primary key,
  apelido text not null,
  empresa_cnpj text not null,
  empresa_nome text not null,
  banco text not null default '237',
  agencia text not null, agencia_dv text,
  conta text not null, conta_dv text,
  convenio text,                                      -- código do convênio Multipag (posições 33-52)
  endereco text, numero text, complemento text, cidade text, cep text, uf text,
  layout_arquivo text not null default '089',         -- versão do layout do arquivo (header, posições 164-166)
  layout_lote_titulos text not null default '040',    -- header de lote dos títulos (segmento J)
  layout_lote_tributos text not null default '012',   -- header de lote de contas/tributos com código de barras (segmento O)
  ultimo_nsa int not null default 0,
  ativo boolean not null default true,
  atualizado_por text,
  atualizado_em timestamptz not null default now()
);

-- ---------------------------------------------------------------------------------------------
-- Lotes de pagamento
create table if not exists public.fin_lotes (
  id bigint generated always as identity primary key,
  conta_id bigint not null references public.fin_contas_bancarias(id),
  data_pagamento date not null,
  status text not null default 'aberto' check (status in ('aberto', 'gerado', 'retornado', 'cancelado')),
  descricao text,
  nsa int,
  arquivo_nome text,
  arquivo text,                                       -- remessa gerada (CNAB 240)
  retorno_nome text,
  retorno_em timestamptz,
  criado_por text, criado_em timestamptz not null default now(),
  gerado_por text, gerado_em timestamptz,
  atualizado_em timestamptz not null default now()
);
create table if not exists public.fin_lote_itens (
  id bigint generated always as identity primary key,
  lote_id bigint not null references public.fin_lotes(id) on delete cascade,
  titulo_id bigint not null references public.fin_titulos(id),
  valor numeric not null,
  status text not null default 'incluido' check (status in ('incluido', 'agendado', 'pago', 'rejeitado', 'removido')),
  ocorrencias text,
  pago_em date,
  valor_pago numeric,
  unique (lote_id, titulo_id)
);
create index if not exists fin_lote_itens_titulo_idx on public.fin_lote_itens (titulo_id);

alter table public.fin_contas_bancarias enable row level security;
alter table public.fin_lotes enable row level security;
alter table public.fin_lote_itens enable row level security;
revoke all on public.fin_contas_bancarias, public.fin_lotes, public.fin_lote_itens from anon;
grant select on public.fin_contas_bancarias, public.fin_lotes, public.fin_lote_itens to authenticated;
drop policy if exists fin_contas_ler on public.fin_contas_bancarias;
create policy fin_contas_ler on public.fin_contas_bancarias for select to authenticated using (public.fin_leitor() is not null);
drop policy if exists fin_lotes_ler on public.fin_lotes;
create policy fin_lotes_ler on public.fin_lotes for select to authenticated using (public.fin_leitor() is not null);
drop policy if exists fin_lote_itens_ler on public.fin_lote_itens;
create policy fin_lote_itens_ler on public.fin_lote_itens for select to authenticated using (public.fin_leitor() is not null);

-- ---------------------------------------------------------------------------------------------
-- Boleto: grava no título (a tela já conferiu os dígitos); p_codigo vazio remove
create or replace function public.fin_boleto_salvar(p_titulo_id bigint, p jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor(); t public.fin_titulos; v_cod text; v_outro bigint;
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro lança boletos.' using errcode = '42501'; end if;
  select * into t from public.fin_titulos where id = p_titulo_id for update;
  if not found then raise exception 'Título não encontrado.' using errcode = 'P0001'; end if;
  if t.status <> 'aberto' then raise exception 'O título não está em aberto.' using errcode = 'P0001'; end if;
  if t.lote_id is not null then raise exception 'O título está no lote de pagamento %: tire-o do lote antes.', t.lote_id using errcode = 'P0001'; end if;
  v_cod := regexp_replace(coalesce(p->>'codigo', ''), '\D', '', 'g');
  if v_cod = '' then
    update public.fin_titulos set boleto_codigo = null, boleto_linha = null, boleto_tipo = null, boleto_banco = null, boleto_valor = null,
           boleto_vencimento = null, boleto_em = null, boleto_por = null, remessa_status = null, remessa_ocorrencia = null,
           atualizado_por = v_nome, atualizado_em = now()
     where id = p_titulo_id;
    return;
  end if;
  if length(v_cod) <> 44 then raise exception 'Código de barras inválido (precisa de 44 dígitos).' using errcode = 'P0001'; end if;
  if coalesce(p->>'tipo', '') not in ('bancario', 'arrecadacao') then raise exception 'Tipo de boleto inválido.' using errcode = 'P0001'; end if;
  select id into v_outro from public.fin_titulos where boleto_codigo = v_cod and status <> 'cancelado' and id <> p_titulo_id limit 1;
  if v_outro is not null then raise exception 'Este boleto já está no título %.', v_outro using errcode = 'P0001'; end if;
  update public.fin_titulos set boleto_codigo = v_cod, boleto_linha = nullif(regexp_replace(coalesce(p->>'linha', ''), '\D', '', 'g'), ''),
         boleto_tipo = p->>'tipo', boleto_banco = nullif(p->>'banco', ''), boleto_valor = public.fin_num(p->>'valor'),
         boleto_vencimento = nullif(p->>'vencimento', '')::date, boleto_em = now(), boleto_por = v_nome,
         -- vencimento do boleto substitui o estimado
         vencimento = case when vencimento_estimado and nullif(p->>'vencimento', '') is not null then (p->>'vencimento')::date else vencimento end,
         vencimento_estimado = case when nullif(p->>'vencimento', '') is not null then false else vencimento_estimado end,
         remessa_status = null, remessa_ocorrencia = null, atualizado_por = v_nome, atualizado_em = now()
   where id = p_titulo_id;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Conta bancária: cria (p_id null) ou edita
create or replace function public.fin_conta_salvar(p_id bigint, p jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor(); v_id bigint; d text := '\D';
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro cadastra contas.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p->>'apelido', ''))) = 0 then raise exception 'Informe um nome para a conta.' using errcode = 'P0001'; end if;
  if length(regexp_replace(coalesce(p->>'empresa_cnpj', ''), d, '', 'g')) not in (11, 14) then raise exception 'CNPJ da empresa inválido.' using errcode = 'P0001'; end if;
  if length(regexp_replace(coalesce(p->>'agencia', ''), d, '', 'g')) = 0 or length(regexp_replace(coalesce(p->>'conta', ''), d, '', 'g')) = 0 then
    raise exception 'Informe agência e conta.' using errcode = 'P0001'; end if;
  if p_id is null then
    insert into public.fin_contas_bancarias (apelido, empresa_cnpj, empresa_nome, banco, agencia, agencia_dv, conta, conta_dv, convenio,
                                             endereco, numero, complemento, cidade, cep, uf, layout_arquivo, layout_lote_titulos, layout_lote_tributos,
                                             ultimo_nsa, atualizado_por)
    values (btrim(p->>'apelido'), regexp_replace(p->>'empresa_cnpj', d, '', 'g'), btrim(coalesce(p->>'empresa_nome', '')),
            coalesce(nullif(regexp_replace(coalesce(p->>'banco', ''), d, '', 'g'), ''), '237'),
            regexp_replace(p->>'agencia', d, '', 'g'), nullif(btrim(coalesce(p->>'agencia_dv', '')), ''),
            regexp_replace(p->>'conta', d, '', 'g'), nullif(btrim(coalesce(p->>'conta_dv', '')), ''), nullif(btrim(coalesce(p->>'convenio', '')), ''),
            nullif(btrim(coalesce(p->>'endereco', '')), ''), nullif(btrim(coalesce(p->>'numero', '')), ''), nullif(btrim(coalesce(p->>'complemento', '')), ''),
            nullif(btrim(coalesce(p->>'cidade', '')), ''), nullif(regexp_replace(coalesce(p->>'cep', ''), d, '', 'g'), ''), nullif(upper(btrim(coalesce(p->>'uf', ''))), ''),
            coalesce(nullif(btrim(coalesce(p->>'layout_arquivo', '')), ''), '089'), coalesce(nullif(btrim(coalesce(p->>'layout_lote_titulos', '')), ''), '040'),
            coalesce(nullif(btrim(coalesce(p->>'layout_lote_tributos', '')), ''), '012'),
            coalesce(nullif(p->>'ultimo_nsa', '')::int, 0), v_nome)
    returning id into v_id;
    return v_id;
  end if;
  update public.fin_contas_bancarias set apelido = btrim(p->>'apelido'), empresa_cnpj = regexp_replace(p->>'empresa_cnpj', d, '', 'g'),
         empresa_nome = btrim(coalesce(p->>'empresa_nome', '')), banco = coalesce(nullif(regexp_replace(coalesce(p->>'banco', ''), d, '', 'g'), ''), '237'),
         agencia = regexp_replace(p->>'agencia', d, '', 'g'), agencia_dv = nullif(btrim(coalesce(p->>'agencia_dv', '')), ''),
         conta = regexp_replace(p->>'conta', d, '', 'g'), conta_dv = nullif(btrim(coalesce(p->>'conta_dv', '')), ''),
         convenio = nullif(btrim(coalesce(p->>'convenio', '')), ''), endereco = nullif(btrim(coalesce(p->>'endereco', '')), ''),
         numero = nullif(btrim(coalesce(p->>'numero', '')), ''), complemento = nullif(btrim(coalesce(p->>'complemento', '')), ''),
         cidade = nullif(btrim(coalesce(p->>'cidade', '')), ''), cep = nullif(regexp_replace(coalesce(p->>'cep', ''), d, '', 'g'), ''),
         uf = nullif(upper(btrim(coalesce(p->>'uf', ''))), ''),
         layout_arquivo = coalesce(nullif(btrim(coalesce(p->>'layout_arquivo', '')), ''), layout_arquivo),
         layout_lote_titulos = coalesce(nullif(btrim(coalesce(p->>'layout_lote_titulos', '')), ''), layout_lote_titulos),
         layout_lote_tributos = coalesce(nullif(btrim(coalesce(p->>'layout_lote_tributos', '')), ''), layout_lote_tributos),
         ultimo_nsa = coalesce(nullif(p->>'ultimo_nsa', '')::int, ultimo_nsa),
         ativo = coalesce((p->>'ativo')::boolean, ativo), atualizado_por = v_nome, atualizado_em = now()
   where id = p_id;
  if not found then raise exception 'Conta não encontrada.' using errcode = 'P0001'; end if;
  return p_id;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Lote: cria com os títulos (em aberto, com boleto, fora de outro lote)
create or replace function public.fin_lote_criar(p_conta_id bigint, p_data date, p_titulos bigint[], p_descricao text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor(); v_id bigint; v_ruim text;
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro monta lotes de pagamento.' using errcode = '42501'; end if;
  if not exists (select 1 from public.fin_contas_bancarias where id = p_conta_id and ativo) then raise exception 'Escolha uma conta bancária ativa.' using errcode = 'P0001'; end if;
  if p_data is null or p_data < current_date then raise exception 'A data do pagamento não pode ser no passado.' using errcode = 'P0001'; end if;
  if coalesce(array_length(p_titulos, 1), 0) = 0 then raise exception 'Escolha ao menos um título.' using errcode = 'P0001'; end if;
  select string_agg(coalesce(t.documento, 'título ' || t.id) || ' (' || case when t.status <> 'aberto' then 'não está em aberto'
                      when t.boleto_codigo is null then 'sem boleto' else 'já está no lote ' || t.lote_id end || ')', '; ')
    into v_ruim from public.fin_titulos t
   where t.id = any(p_titulos) and (t.status <> 'aberto' or t.boleto_codigo is null or t.lote_id is not null);
  if v_ruim is not null then raise exception 'Não entram no lote: %', v_ruim using errcode = 'P0001'; end if;
  insert into public.fin_lotes (conta_id, data_pagamento, descricao, criado_por) values (p_conta_id, p_data, nullif(btrim(coalesce(p_descricao, '')), ''), v_nome)
  returning id into v_id;
  insert into public.fin_lote_itens (lote_id, titulo_id, valor) select v_id, t.id, t.valor from public.fin_titulos t where t.id = any(p_titulos);
  update public.fin_titulos set lote_id = v_id, remessa_status = 'em_lote', remessa_ocorrencia = null, atualizado_em = now() where id = any(p_titulos);
  return v_id;
end $$;

-- tira títulos de um lote ainda aberto (não gerado)
create or replace function public.fin_lote_remover(p_lote_id bigint, p_titulos bigint[])
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro altera lotes.' using errcode = '42501'; end if;
  if not exists (select 1 from public.fin_lotes where id = p_lote_id and status = 'aberto') then
    raise exception 'Só é possível tirar títulos de lote ainda não gerado (cancele o lote gerado).' using errcode = 'P0001'; end if;
  delete from public.fin_lote_itens where lote_id = p_lote_id and titulo_id = any(p_titulos);
  update public.fin_titulos set lote_id = null, remessa_status = null, atualizado_em = now() where id = any(p_titulos) and lote_id = p_lote_id;
end $$;

-- Gerar arquivo, passo 1: reserva o próximo NSA da conta e devolve o que a tela precisa para montar a remessa
create or replace function public.fin_lote_preparar(p_lote_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor(); l public.fin_lotes; c public.fin_contas_bancarias; v_nsa int;
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro gera remessas.' using errcode = '42501'; end if;
  select * into l from public.fin_lotes where id = p_lote_id for update;
  if not found then raise exception 'Lote não encontrado.' using errcode = 'P0001'; end if;
  if l.status not in ('aberto', 'gerado') then raise exception 'O lote está %.', l.status using errcode = 'P0001'; end if;
  if l.data_pagamento < current_date then raise exception 'A data do pagamento do lote já passou: cancele e monte outro lote.' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.fin_lote_itens where lote_id = p_lote_id and status = 'incluido') then raise exception 'O lote está vazio.' using errcode = 'P0001'; end if;
  select * into c from public.fin_contas_bancarias where id = l.conta_id for update;
  if l.nsa is null then
    v_nsa := c.ultimo_nsa + 1;
    update public.fin_contas_bancarias set ultimo_nsa = v_nsa where id = c.id;
    update public.fin_lotes set nsa = v_nsa where id = p_lote_id;
  else v_nsa := l.nsa;   -- gerar de novo o mesmo lote reaproveita o NSA (o banco recusa NSA repetido: só reenvie se o 1º não foi enviado)
  end if;
  return jsonb_build_object('lote', to_jsonb(l) || jsonb_build_object('nsa', v_nsa), 'conta', to_jsonb(c),
    'itens', (select coalesce(jsonb_agg(jsonb_build_object('titulo_id', t.id, 'valor', i.valor, 'fornecedor_nome', t.fornecedor_nome,
                        'fornecedor_cnpj', t.fornecedor_cnpj, 'documento', t.documento, 'boleto_codigo', t.boleto_codigo, 'boleto_tipo', t.boleto_tipo,
                        'boleto_banco', t.boleto_banco, 'boleto_valor', t.boleto_valor, 'boleto_vencimento', t.boleto_vencimento, 'vencimento', t.vencimento)
                      order by t.id), '[]'::jsonb)
                from public.fin_lote_itens i join public.fin_titulos t on t.id = i.titulo_id where i.lote_id = p_lote_id and i.status = 'incluido'));
end $$;

-- Gerar arquivo, passo 2: guarda a remessa montada
create or replace function public.fin_lote_arquivo(p_lote_id bigint, p_nome text, p_arquivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro gera remessas.' using errcode = '42501'; end if;
  if coalesce(length(p_arquivo), 0) < 240 * 4 then raise exception 'Arquivo de remessa inválido.' using errcode = 'P0001'; end if;
  update public.fin_lotes set status = 'gerado', arquivo_nome = p_nome, arquivo = p_arquivo, gerado_por = v_nome, gerado_em = now(), atualizado_em = now()
   where id = p_lote_id and status in ('aberto', 'gerado');
  if not found then raise exception 'Lote não encontrado ou já processado.' using errcode = 'P0001'; end if;
  update public.fin_titulos t set remessa_status = 'enviado', atualizado_em = now()
    from public.fin_lote_itens i where i.lote_id = p_lote_id and i.titulo_id = t.id and i.status = 'incluido' and t.status = 'aberto';
end $$;

-- Cancela o lote (os títulos voltam a ficar livres). Lote com retorno não é cancelado.
create or replace function public.fin_lote_cancelar(p_lote_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor();
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro cancela lotes.' using errcode = '42501'; end if;
  update public.fin_lotes set status = 'cancelado', atualizado_em = now() where id = p_lote_id and status in ('aberto', 'gerado');
  if not found then raise exception 'Só lote aberto ou gerado (sem retorno) pode ser cancelado.' using errcode = 'P0001'; end if;
  update public.fin_lote_itens set status = 'removido' where lote_id = p_lote_id and status = 'incluido';
  update public.fin_titulos set lote_id = null, remessa_status = null, atualizado_em = now() where lote_id = p_lote_id and status = 'aberto';
end $$;

-- Retorno do banco: p_itens = [{titulo_id, ocorrencias, pago_em, valor_pago}] (a tela lê o arquivo e acha o título pelo
-- "seu número"). 00 = pago; BD = agendado; outro código = rejeitado (o título sai do lote).
create or replace function public.fin_lote_retorno(p_lote_id bigint, p_nome text, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nome text := public.fin_gestor(); r jsonb; v_tid bigint; v_oc text; v_pago int := 0; v_agend int := 0; v_rej int := 0; v_ign int := 0;
        l public.fin_lotes; c public.fin_contas_bancarias;
begin
  if v_nome is null then raise exception 'Apenas o gestor financeiro processa retornos.' using errcode = '42501'; end if;
  select * into l from public.fin_lotes where id = p_lote_id for update;
  if not found or l.status not in ('gerado', 'retornado') then raise exception 'O retorno é lido em lote já gerado.' using errcode = 'P0001'; end if;
  select * into c from public.fin_contas_bancarias where id = l.conta_id;
  for r in select * from jsonb_array_elements(coalesce(p_itens, '[]'::jsonb)) loop
    v_tid := nullif(r->>'titulo_id', '')::bigint; v_oc := upper(btrim(coalesce(r->>'ocorrencias', '')));
    if v_tid is null or not exists (select 1 from public.fin_lote_itens where lote_id = p_lote_id and titulo_id = v_tid) then v_ign := v_ign + 1; continue; end if;
    if left(v_oc, 2) = '00' then
      update public.fin_lote_itens set status = 'pago', ocorrencias = v_oc, pago_em = nullif(r->>'pago_em', '')::date,
             valor_pago = public.fin_num(r->>'valor_pago') where lote_id = p_lote_id and titulo_id = v_tid;
      update public.fin_titulos set status = 'pago', pago_em = coalesce(nullif(r->>'pago_em', '')::date, l.data_pagamento),
             valor_pago = coalesce(public.fin_num(r->>'valor_pago'), valor), juros = greatest(coalesce(public.fin_num(r->>'valor_pago'), valor) - valor, 0),
             desconto = greatest(valor - coalesce(public.fin_num(r->>'valor_pago'), valor), 0),
             forma_pagamento = 'Boleto (remessa)', conta = c.apelido, baixado_por = v_nome || ' (retorno do banco)', baixado_em = now(),
             remessa_status = 'pago', remessa_ocorrencia = v_oc, atualizado_por = v_nome, atualizado_em = now()
       where id = v_tid and status = 'aberto';
      v_pago := v_pago + 1;
    elsif v_oc like '%BD%' then
      update public.fin_lote_itens set status = 'agendado', ocorrencias = v_oc where lote_id = p_lote_id and titulo_id = v_tid and status <> 'pago';
      update public.fin_titulos set remessa_status = 'agendado', remessa_ocorrencia = v_oc, atualizado_em = now() where id = v_tid and status = 'aberto';
      v_agend := v_agend + 1;
    else
      update public.fin_lote_itens set status = 'rejeitado', ocorrencias = v_oc where lote_id = p_lote_id and titulo_id = v_tid and status <> 'pago';
      update public.fin_titulos set lote_id = null, remessa_status = 'rejeitado', remessa_ocorrencia = v_oc, atualizado_em = now()
       where id = v_tid and status = 'aberto' and lote_id = p_lote_id;
      v_rej := v_rej + 1;
    end if;
  end loop;
  update public.fin_lotes set status = 'retornado', retorno_nome = p_nome, retorno_em = now(), atualizado_em = now() where id = p_lote_id;
  return jsonb_build_object('pagos', v_pago, 'agendados', v_agend, 'rejeitados', v_rej, 'ignorados', v_ign);
end $$;

-- título pago, cancelado ou estornado fora do lote: solta do lote
create or replace function public.fin_titulo_lote_sync()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'cancelado' and new.lote_id is not null then
    update public.fin_lote_itens set status = 'removido' where lote_id = new.lote_id and titulo_id = new.id and status in ('incluido', 'agendado');
    new.lote_id := null; new.remessa_status := null;
  elsif new.status = 'pago' and old.status <> 'pago' and new.lote_id is not null and new.remessa_status is distinct from 'pago' then
    -- baixa manual de título que estava em lote: o item fica registrado como pago fora da remessa
    update public.fin_lote_itens set status = 'removido', ocorrencias = 'baixa manual' where lote_id = new.lote_id and titulo_id = new.id and status in ('incluido', 'agendado');
    new.lote_id := null; new.remessa_status := null;
  elsif new.status = 'aberto' and old.status = 'pago' then
    new.lote_id := null; new.remessa_status := null;
  end if;
  return new;
end $$;
drop trigger if exists fin_titulo_lote_sync on public.fin_titulos;
create trigger fin_titulo_lote_sync before update of status on public.fin_titulos
  for each row execute function public.fin_titulo_lote_sync();

revoke all on function public.fin_boleto_salvar(bigint, jsonb) from public, anon;
revoke all on function public.fin_conta_salvar(bigint, jsonb) from public, anon;
revoke all on function public.fin_lote_criar(bigint, date, bigint[], text) from public, anon;
revoke all on function public.fin_lote_remover(bigint, bigint[]) from public, anon;
revoke all on function public.fin_lote_preparar(bigint) from public, anon;
revoke all on function public.fin_lote_arquivo(bigint, text, text) from public, anon;
revoke all on function public.fin_lote_cancelar(bigint) from public, anon;
revoke all on function public.fin_lote_retorno(bigint, text, jsonb) from public, anon;
revoke all on function public.fin_titulo_lote_sync() from public, anon, authenticated;
grant execute on function public.fin_boleto_salvar(bigint, jsonb) to authenticated;
grant execute on function public.fin_conta_salvar(bigint, jsonb) to authenticated;
grant execute on function public.fin_lote_criar(bigint, date, bigint[], text) to authenticated;
grant execute on function public.fin_lote_remover(bigint, bigint[]) to authenticated;
grant execute on function public.fin_lote_preparar(bigint) to authenticated;
grant execute on function public.fin_lote_arquivo(bigint, text, text) to authenticated;
grant execute on function public.fin_lote_cancelar(bigint) to authenticated;
grant execute on function public.fin_lote_retorno(bigint, text, jsonb) to authenticated;

notify pgrst, 'reload schema';
