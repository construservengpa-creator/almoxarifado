-- =====================================================================================================
-- BAIXA DE PRODUTO POR AVARIA
-- Rodar uma vez no SQL Editor do Supabase (projeto Estoque). Pode rodar de novo.
--
--  • Quem registra: almoxarifado, encarregados e administrador (avaria_opera). Foto do insumo avariado e tipo
--    de avaria obrigatórios: a função só aceita o pedido com a foto já enviada para comprovantes/avarias/.
--  • Quem aprova: o encarregado do almoxarifado (papel encarregado + setor almoxarifado) e o administrador
--    (avaria_aprovador). O encarregado não aprova a avaria que ele mesmo registrou; o administrador aprova qualquer.
--  • Aprovada, o app lança a baixa no estoque (movimento "ajuste" negativo com id avaria-<n>, que não duplica)
--    e marca a avaria como lançada (avaria_marcar_lancada). Reprovar e cancelar pedem motivo.
-- =====================================================================================================

create table if not exists public.estoque_avarias (
  id                  bigint generated always as identity primary key,
  obra_id             text        not null,
  obra_nome           text,
  code                text        not null,
  descricao           text,
  unidade             text,
  quantidade          numeric     not null check (quantidade > 0),
  valor_unit          numeric     not null default 0,
  tipo_avaria         text        not null,
  observacao          text,
  foto_path           text        not null,
  status              text        not null default 'pendente' check (status in ('pendente','aprovada','reprovada','cancelada')),
  solicitado_por      uuid        not null default auth.uid(),
  solicitado_por_nome text,
  criado_em           timestamptz not null default now(),
  decidido_por        uuid,
  decidido_por_nome   text,
  decidido_em         timestamptz,
  motivo_decisao      text,
  mov_id              text,
  lancada_em          timestamptz
);
create index if not exists estoque_avarias_status_idx on public.estoque_avarias (status);

-- quem opera (registra e vê): administrador, encarregados e almoxarifado
create or replace function public.avaria_opera()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário') from public.profiles p
   where p.id = auth.uid() and p.ativo and (p.papel in ('admin','encarregado') or p.setor = 'almoxarifado');
$$;
-- quem aprova: administrador e encarregado do almoxarifado
create or replace function public.avaria_aprovador()
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(p.nome),''), p.email, 'Usuário') from public.profiles p
   where p.id = auth.uid() and p.ativo and (p.papel = 'admin' or (p.papel = 'encarregado' and p.setor = 'almoxarifado'));
$$;

alter table public.estoque_avarias enable row level security;
drop policy if exists "avarias: leitura" on public.estoque_avarias;
create policy "avarias: leitura" on public.estoque_avarias for select to authenticated using (public.avaria_opera() is not null);
grant select on public.estoque_avarias to authenticated;

-- foto: pasta privada comprovantes/avarias/ (o bucket já existe; aqui só garante)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('comprovantes', 'comprovantes', false, 10485760, array['image/jpeg','application/pdf'])
on conflict (id) do nothing;
drop policy if exists "comprovantes: avarias leitura" on storage.objects;
create policy "comprovantes: avarias leitura" on storage.objects for select to authenticated
  using (bucket_id = 'comprovantes' and name like 'avarias/%' and public.avaria_opera() is not null);
drop policy if exists "comprovantes: avarias envio" on storage.objects;
create policy "comprovantes: avarias envio" on storage.objects for insert to authenticated
  with check (bucket_id = 'comprovantes' and name like 'avarias/%' and public.avaria_opera() is not null);

-- Registrar. p: { obra_id, obra_nome, code, descricao, unidade, quantidade, valor_unit, tipo_avaria, observacao, foto_path }
create or replace function public.avaria_registrar(p jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_nome text := public.avaria_opera(); v_q numeric; v_tipo text := nullif(btrim(p->>'tipo_avaria'),''); v_foto text := nullif(btrim(p->>'foto_path'),''); v_id bigint;
begin
  if v_nome is null then raise exception 'Sem permissão para registrar avaria.' using errcode = 'P0001'; end if;
  if nullif(btrim(p->>'obra_id'),'') is null or nullif(btrim(p->>'code'),'') is null then raise exception 'Informe a obra e o produto.' using errcode = 'P0001'; end if;
  v_q := nullif(p->>'quantidade','')::numeric;
  if v_q is null or v_q <= 0 then raise exception 'Informe a quantidade avariada.' using errcode = 'P0001'; end if;
  if v_tipo is null then raise exception 'Informe o tipo de avaria.' using errcode = 'P0001'; end if;
  if v_tipo = 'Outro' and nullif(btrim(p->>'observacao'),'') is null then raise exception 'Tipo "Outro": descreva a avaria na observação.' using errcode = 'P0001'; end if;
  if v_foto is null or v_foto not like 'avarias/%'
     or not exists (select 1 from storage.objects where bucket_id = 'comprovantes' and name = v_foto) then
    raise exception 'A foto do insumo avariado é obrigatória.' using errcode = 'P0001'; end if;
  insert into public.estoque_avarias (obra_id, obra_nome, code, descricao, unidade, quantidade, valor_unit, tipo_avaria, observacao, foto_path, solicitado_por_nome)
  values (btrim(p->>'obra_id'), p->>'obra_nome', btrim(p->>'code'), p->>'descricao', p->>'unidade', v_q, coalesce(nullif(p->>'valor_unit','')::numeric, 0),
          v_tipo, nullif(btrim(p->>'observacao'),''), v_foto, v_nome)
  returning id into v_id;
  return v_id;
end $$;

-- Aprovar (p_aprovar = true) ou reprovar (motivo obrigatório). Só pendente; o encarregado não decide a própria.
create or replace function public.avaria_decidir(p_id bigint, p_aprovar boolean, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.avaria_aprovador(); a public.estoque_avarias%rowtype;
begin
  if v_nome is null then raise exception 'Só o encarregado do almoxarifado ou o administrador aprova a baixa por avaria.' using errcode = 'P0001'; end if;
  select * into a from public.estoque_avarias where id = p_id for update;
  if not found then raise exception 'Avaria não encontrada.' using errcode = 'P0001'; end if;
  if a.status <> 'pendente' then raise exception 'Esta avaria já foi decidida.' using errcode = 'P0001'; end if;
  if a.solicitado_por = auth.uid() and not exists (select 1 from public.profiles where id = auth.uid() and papel = 'admin') then
    raise exception 'Quem registrou a avaria não pode aprová-la: peça a outro encarregado do almoxarifado ou ao administrador.' using errcode = 'P0001'; end if;
  if not p_aprovar and nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo da reprovação.' using errcode = 'P0001'; end if;
  update public.estoque_avarias
     set status = case when p_aprovar then 'aprovada' else 'reprovada' end, decidido_por = auth.uid(), decidido_por_nome = v_nome,
         decidido_em = now(), motivo_decisao = nullif(btrim(p_motivo),'')
   where id = p_id;
end $$;

-- Depois que o app lançou a baixa no estoque: guarda o movimento (uma vez só).
create or replace function public.avaria_marcar_lancada(p_id bigint, p_mov text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.avaria_aprovador() is null then raise exception 'Sem permissão.' using errcode = 'P0001'; end if;
  update public.estoque_avarias set mov_id = p_mov, lancada_em = now()
   where id = p_id and status = 'aprovada' and lancada_em is null;
end $$;

-- Cancelar (pendente): quem registrou ou quem aprova, com motivo.
create or replace function public.avaria_cancelar(p_id bigint, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_nome text := public.avaria_opera(); a public.estoque_avarias%rowtype;
begin
  if v_nome is null then raise exception 'Sem permissão.' using errcode = 'P0001'; end if;
  if nullif(btrim(p_motivo),'') is null then raise exception 'Informe o motivo do cancelamento.' using errcode = 'P0001'; end if;
  select * into a from public.estoque_avarias where id = p_id for update;
  if not found then raise exception 'Avaria não encontrada.' using errcode = 'P0001'; end if;
  if a.status <> 'pendente' then raise exception 'Só avaria pendente pode ser cancelada.' using errcode = 'P0001'; end if;
  if a.solicitado_por is distinct from auth.uid() and public.avaria_aprovador() is null then
    raise exception 'Só quem registrou ou quem aprova pode cancelar.' using errcode = 'P0001'; end if;
  update public.estoque_avarias set status = 'cancelada', decidido_por = auth.uid(), decidido_por_nome = v_nome, decidido_em = now(),
         motivo_decisao = btrim(p_motivo) where id = p_id;
end $$;

revoke all on function public.avaria_opera() from public, anon;
revoke all on function public.avaria_aprovador() from public, anon;
revoke all on function public.avaria_registrar(jsonb) from public, anon;
revoke all on function public.avaria_decidir(bigint, boolean, text) from public, anon;
revoke all on function public.avaria_marcar_lancada(bigint, text) from public, anon;
revoke all on function public.avaria_cancelar(bigint, text) from public, anon;
grant execute on function public.avaria_opera() to authenticated;
grant execute on function public.avaria_aprovador() to authenticated;
grant execute on function public.avaria_registrar(jsonb) to authenticated;
grant execute on function public.avaria_decidir(bigint, boolean, text) to authenticated;
grant execute on function public.avaria_marcar_lancada(bigint, text) to authenticated;
grant execute on function public.avaria_cancelar(bigint, text) to authenticated;
