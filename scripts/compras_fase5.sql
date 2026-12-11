-- =====================================================================================================
-- COMPRAS NO ESTOQUE · FASE 5: QUEM DISTRIBUI A MESA E CANCELAMENTO DO SALDO DA SOLICITAÇÃO
-- Rodar uma vez no SQL Editor do Supabase (projeto Estoque), depois das fases 1 a 4. Pode rodar de novo.
--
--  • compras_distribuidores: usuários que distribuem e redistribuem a mesa de compras (além do administrador),
--    escolhidos em Configuração. Os demais compradores só pegam para si um item sem comprador e devolvem os
--    seus para a mesa; "Distribuir pelas regras de grupo" fica com quem distribui.
--  • compras_sc_cancelar_saldo(sc, itens, motivo): cancela, com motivo obrigatório, o saldo ainda não atendido
--    de uma solicitação aprovada — o item inteiro ou parte da quantidade que está na mesa, ou o item que está
--    em cotação. O que já está em pedido se resolve no pedido (Encerrar com saldo ou Cancelar pedido).
-- =====================================================================================================

create table if not exists public.compras_distribuidores (
  usuario_id   uuid        primary key,
  usuario_nome text,
  criado_em    timestamptz not null default now(),
  criado_por   text
);
alter table public.compras_distribuidores enable row level security;
drop policy if exists "compras: leitura" on public.compras_distribuidores;
create policy "compras: leitura" on public.compras_distribuidores for select to authenticated using (public.compras_leitor());
drop policy if exists "compras: configurar" on public.compras_distribuidores;
create policy "compras: configurar" on public.compras_distribuidores for all to authenticated
  using (public.compras_admin() is not null) with check (public.compras_admin() is not null);
grant select, insert, update, delete on public.compras_distribuidores to authenticated;

-- Distribui a mesa: o administrador sempre; o comprador que estiver na lista.
create or replace function public.compras_distribuidor()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(public.compras_admin(),
    case when exists (select 1 from public.compras_distribuidores where usuario_id = auth.uid()) then public.compras_acesso() end);
$$;

create or replace function public.compras_meu_acesso()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'admin',     public.compras_admin() is not null,
    'liberado',  public.compras_liberado(),
    'comprador', public.compras_acesso() is not null,
    'distribuir', public.compras_distribuidor() is not null,
    'aprov_sc',  public.compras_admin() is not null or (public.compras_usuario() is not null
                   and exists (select 1 from public.compras_aprovadores where usuario_id = auth.uid())),
    'aprov_pc',  public.compras_usuario() is not null
                   and exists (select 1 from public.compras_alcada_aprovadores where usuario_id = auth.uid()),
    'receber',   public.compras_pode_receber() is not null,
    'obras_sc',  coalesce((select jsonb_agg(obra_id) from public.compras_aprovadores where usuario_id = auth.uid()), '[]'::jsonb));
$$;

-- Atribuir comprador. Quem distribui: qualquer item, para qualquer comprador.
-- Os demais compradores: só pegar para si item sem comprador, ou devolver os seus para a mesa (sem comprador).
create or replace function public.compras_distribuir(p_itens bigint[], p_comprador uuid)
returns integer language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_acesso(); v_dist boolean := public.compras_distribuidor() is not null; v_comp text; v_n int; r record;
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if not v_dist then
    if p_comprador is not null and p_comprador is distinct from auth.uid() then
      raise exception 'Só quem distribui a mesa pode atribuir itens a outro comprador. Você pode pegar itens sem comprador para você.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.compras_solicitacao_itens where id = any(p_itens) and status = 'aprovado'
                 and comprador_id is not null and comprador_id is distinct from auth.uid()) then
      raise exception 'Há item com outro comprador: só quem distribui a mesa pode redistribuir.' using errcode = 'P0001'; end if;
  end if;
  if p_comprador is not null then
    select coalesce(nullif(btrim(nome),''), email) into v_comp from public.profiles where id = p_comprador and ativo;
    if not found then raise exception 'Comprador não encontrado ou inativo.' using errcode = 'P0001'; end if;
  end if;
  update public.compras_solicitacao_itens
     set comprador_id = p_comprador, comprador_nome = v_comp,
         distribuido_em = case when p_comprador is null then null else now() end, distribuido_auto = false, atualizado_em = now()
   where id = any(p_itens) and status = 'aprovado';
  get diagnostics v_n = row_count;
  for r in select solicitacao_id, count(*) n from public.compras_solicitacao_itens where id = any(p_itens) and status = 'aprovado' group by 1 loop
    perform public._compras_evento(r.solicitacao_id, 'distribuida',
      case when p_comprador is null then r.n || ' item(ns) devolvido(s) para a mesa, sem comprador'
           when p_comprador = auth.uid() and not v_dist then r.n || ' item(ns) assumido(s) por ' || v_comp
           else r.n || ' item(ns) para ' || v_comp end, v_nome);
  end loop;
  return v_n;
end $$;

-- Regras por grupo: só quem distribui.
create or replace function public.compras_distribuir_auto()
returns integer language plpgsql security definer set search_path = public as $$
declare v_nome text := public.compras_distribuidor(); v_n int; r record;
begin
  if v_nome is null then raise exception 'Só quem distribui a mesa pode aplicar as regras de grupo.' using errcode = 'P0001'; end if;
  create temp table if not exists _compras_dist (id bigint, solicitacao_id bigint, comprador_nome text) on commit drop;
  delete from _compras_dist where true;
  with alvo as (
    update public.compras_solicitacao_itens i
       set comprador_id = g.comprador_id, comprador_nome = g.comprador_nome, distribuido_em = now(), distribuido_auto = true, atualizado_em = now()
      from public.compras_comprador_grupos g
     where i.status = 'aprovado' and i.comprador_id is null and g.grupo = upper(btrim(coalesce(i.grupo,'')))
    returning i.id, i.solicitacao_id, g.comprador_nome)
  insert into _compras_dist select * from alvo;
  select count(*) into v_n from _compras_dist;
  for r in select solicitacao_id, comprador_nome, count(*) n from _compras_dist group by 1, 2 loop
    perform public._compras_evento(r.solicitacao_id, 'distribuida', r.n || ' item(ns) para ' || r.comprador_nome || ' (regra por grupo)', v_nome);
  end loop;
  return v_n;
end $$;

-- Cancelar o saldo não atendido de uma solicitação aprovada (parcial ou total), com motivo obrigatório.
-- p_itens: [{ id, quantidade }] — quantidade a cancelar; ausente ou igual ao saldo cancela o item inteiro.
--   item na mesa (aprovado): inteiro ou parte da quantidade (o resto continua na mesa);
--   item em cotação: só inteiro (sai da cotação: não vira pedido).
create or replace function public.compras_sc_cancelar_saldo(p_sc bigint, p_itens jsonb, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nome text := public.compras_acesso(); v_mot text := nullif(btrim(p_motivo), ''); v_st text;
  d jsonb; it public.compras_solicitacao_itens%rowtype; v_saldo numeric; v_q numeric;
  v_tot int := 0; v_parc int := 0; v_desc text := '';
begin
  if v_nome is null then raise exception 'Sem acesso ao módulo de compras.' using errcode = 'P0001'; end if;
  if v_mot is null then raise exception 'Informe o motivo do cancelamento do saldo.' using errcode = 'P0001'; end if;
  if jsonb_typeof(p_itens) is distinct from 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Escolha ao menos um item.' using errcode = 'P0001'; end if;
  select status into v_st from public.compras_solicitacoes where id = p_sc for update;
  if not found then raise exception 'Solicitação não encontrada.' using errcode = 'P0001'; end if;
  if v_st not in ('aprovada','aprovada_parcial') then
    raise exception 'Só solicitação aprovada tem saldo para cancelar (antes da aprovação, use Cancelar solicitação).' using errcode = 'P0001'; end if;
  for d in select * from jsonb_array_elements(p_itens) loop
    select * into it from public.compras_solicitacao_itens where id = (d->>'id')::bigint and solicitacao_id = p_sc for update;
    if not found then raise exception 'Item % não pertence a esta solicitação.', d->>'id' using errcode = 'P0001'; end if;
    if it.status not in ('aprovado','em_cotacao') then
      raise exception '% já não tem saldo para cancelar aqui (%).', coalesce(it.descricao, it.code),
        case it.status when 'em_pedido' then 'está em pedido: encerre ou cancele o pedido'
                       when 'recebido' then 'já foi recebido' when 'atendido_estoque' then 'foi atendido pelo estoque'
                       else 'situação ' || it.status end using errcode = 'P0001'; end if;
    v_saldo := coalesce(it.quantidade_aprovada, it.quantidade);
    v_q := coalesce(nullif(d->>'quantidade','')::numeric, v_saldo);
    if v_q <= 0 or v_q > v_saldo then
      raise exception 'Quantidade a cancelar de % precisa ser entre 0 e %.', coalesce(it.descricao, it.code), v_saldo using errcode = 'P0001'; end if;
    if v_q < v_saldo then
      if it.status <> 'aprovado' then
        raise exception '% está em cotação: só dá para cancelar o item inteiro.', coalesce(it.descricao, it.code) using errcode = 'P0001'; end if;
      update public.compras_solicitacao_itens
         set quantidade_aprovada = v_saldo - v_q,
             motivo = coalesce(motivo || ' · ', '') || 'Saldo de ' || trim(to_char(v_q, 'FM999999990.####')) || ' ' || coalesce(unidade, '') || ' cancelado: ' || v_mot,
             atualizado_em = now()
       where id = it.id;
      v_parc := v_parc + 1;
      v_desc := v_desc || case when v_desc = '' then '' else '; ' end || coalesce(it.descricao, it.code) || ' (' || trim(to_char(v_q, 'FM999999990.####')) || ' de ' || trim(to_char(v_saldo, 'FM999999990.####')) || ')';
    else
      update public.compras_solicitacao_itens
         set status = 'cancelado', motivo = coalesce(motivo || ' · ', '') || 'Saldo cancelado: ' || v_mot, atualizado_em = now()
       where id = it.id;
      v_tot := v_tot + 1;
      v_desc := v_desc || case when v_desc = '' then '' else '; ' end || coalesce(it.descricao, it.code) || case when it.status = 'em_cotacao' then ' (estava em cotação)' else '' end;
    end if;
  end loop;
  perform public._compras_evento(p_sc, 'saldo_cancelado', 'Saldo cancelado — ' || v_desc || '. Motivo: ' || v_mot, v_nome);
  return jsonb_build_object('inteiros', v_tot, 'parciais', v_parc);
end $$;

revoke all on function public.compras_distribuidor() from public, anon;
revoke all on function public.compras_sc_cancelar_saldo(bigint, jsonb, text) from public, anon;
grant execute on function public.compras_distribuidor() to authenticated;
grant execute on function public.compras_meu_acesso() to authenticated;
grant execute on function public.compras_distribuir(bigint[], uuid) to authenticated;
grant execute on function public.compras_distribuir_auto() to authenticated;
grant execute on function public.compras_sc_cancelar_saldo(bigint, jsonb, text) to authenticated;
