-- Contagem: adicionar quantidade a um item já contado (encontrado depois, em outro local, na mesma lista aberta).
--
-- * O contador lê/abre um item que já está em "Contados" e informa só a quantidade achada a mais.
-- * Cada adição fica registrada (contagem_adicoes: quem, quando, quanto, observação) e soma na quantidade
--   contada do item (contagem_itens.qtd_contada); o total adicionado fica em contagem_itens.qtd_adicionada.
-- * Depois da soma: se bater com o saldo do sistema, o item fica "conferido"; senão vai para "em análise"
--   (o encarregado aprova o total ou pede recontagem). Item já aprovado volta para análise.
-- * Não aceita: lista encerrada, item ainda não contado (use a contagem normal), em recontagem ou já lançado
--   no estoque (ajustado).
--
-- Rodar no SQL Editor do Supabase do Estoque. Pode rodar de novo.

alter table public.contagem_itens add column if not exists qtd_adicionada numeric not null default 0;

create table if not exists public.contagem_adicoes (
  id uuid primary key,
  ciclo_id uuid not null,
  code text not null,
  quantidade numeric not null check (quantidade > 0),
  obs text,
  contador uuid not null,
  contador_nome text,
  device_id text,
  criado_em timestamptz not null default now(),
  foreign key (ciclo_id, code) references public.contagem_itens (ciclo_id, code) on delete cascade
);
create index if not exists contagem_adicoes_item_idx on public.contagem_adicoes (ciclo_id, code);

alter table public.contagem_adicoes enable row level security;
revoke all on public.contagem_adicoes from anon;
grant select, insert on public.contagem_adicoes to authenticated;
drop policy if exists adicoes_insert on public.contagem_adicoes;
create policy adicoes_insert on public.contagem_adicoes for insert to authenticated
  with check (contador = auth.uid() and public.contagem_pode_contar()
              and exists (select 1 from public.contagem_ciclos c where c.id = ciclo_id and c.status = 'em_contagem'));
drop policy if exists adicoes_select on public.contagem_adicoes;
create policy adicoes_select on public.contagem_adicoes for select to authenticated
  using (contador = auth.uid()
         or exists (select 1 from public.contagem_ciclos c where c.id = ciclo_id and public.contagem_eh_gestor(c.obra_id)));

-- antes de gravar: confere o item e soma (erro aqui = a adição não é aceita e o app mostra o motivo)
create or replace function public.contagem_antes_adicao()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_ciclo public.contagem_ciclos%rowtype; v_item public.contagem_itens%rowtype; v_total numeric;
begin
  select * into v_ciclo from public.contagem_ciclos where id = new.ciclo_id;
  if v_ciclo.status is distinct from 'em_contagem' then
    raise exception 'A lista já foi encerrada.' using errcode = 'P0001'; end if;
  select * into v_item from public.contagem_itens where ciclo_id = new.ciclo_id and code = new.code for update;
  if not found then raise exception 'Item não existe mais na lista.' using errcode = 'P0001'; end if;
  if v_item.status in ('pendente', 'recontagem') then
    raise exception 'O item ainda está para contar: registre a contagem normal (com tudo o que encontrou).' using errcode = 'P0001'; end if;
  if v_item.status not in ('conferido', 'em_analise', 'aprovado') then
    raise exception 'O item já foi lançado no estoque: peça ao encarregado.' using errcode = 'P0001'; end if;
  v_total := coalesce(v_item.qtd_contada, 0) + new.quantidade;
  update public.contagem_itens set
         qtd_contada = v_total,
         qtd_adicionada = coalesce(qtd_adicionada, 0) + new.quantidade,
         status = case when v_total = saldo_sistema then 'conferido' else 'em_analise' end,
         qtd_final = case when v_total = saldo_sistema then v_total end,
         aprovado_por = null, aprovado_em = null, conflito = false,
         contador_ultimo = new.contador, contado_em = new.criado_em
   where id = v_item.id;
  return new;
end $$;
drop trigger if exists trg_contagem_antes_adicao on public.contagem_adicoes;
create trigger trg_contagem_antes_adicao before insert on public.contagem_adicoes
  for each row execute function public.contagem_antes_adicao();
revoke all on function public.contagem_antes_adicao() from public, anon, authenticated;

notify pgrst, 'reload schema';
