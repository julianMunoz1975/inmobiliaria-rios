-- Liquidación mensual por edificio, cobranza y fondo de reserva.
-- Reglas: total = órdenes cerradas del mes + sueldos + servicios + fondo de
-- reserva 10 %; mes cerrado bloqueado (gasto tardío va al mes siguiente
-- abierto); coeficientes congelados al cerrar; reparto con suma exacta;
-- vencimiento día 10; recargo 2 % mensual prorrateado por días; deuda con
-- más de 2 meses de atraso = Morosa; pago imputa primero la deuda más vieja.

-- Vencimiento: día 10 del mes siguiente al período liquidado.
create or replace function public.fecha_vencimiento(p_periodo date)
returns date
language sql
immutable
set search_path = public, pg_temp
as $$
  select (public.periodo_de_fecha(p_periodo) + interval '1 month' + interval '9 days')::date
$$;

-- Recargo simple prorrateado: 2 % mensual = 2 % * días de atraso / 30.
create or replace function public.calcular_recargo(
  p_saldo numeric, p_vencimiento date, p_fecha date
)
returns numeric
language sql
immutable
set search_path = public, pg_temp
as $$
  select case
    when p_saldo <= 0 or p_fecha <= p_vencimiento then 0::numeric
    else round(p_saldo * 0.02 * (p_fecha - p_vencimiento) / 30.0, 2)
  end
$$;

-- Reparto exacto por coeficientes.
-- Se trunca a centésimos y los centésimos que faltan se reparten de a uno
-- ordenando por mayor coeficiente, luego mayor resto y luego id ascendente
-- (desempate determinístico). Fixture: 100 entre 3 coeficientes iguales da
-- 33.34 / 33.33 / 33.33, con el centésimo extra para el id menor.
create or replace function public.repartir_por_coeficientes(
  p_total numeric,
  p_unidades uuid[],
  p_coeficientes numeric[]
)
returns table (unidad_id uuid, coeficiente numeric, monto numeric)
language plpgsql
immutable
set search_path = public, pg_temp
as $$
declare
  v_suma_coeficientes numeric;
begin
  if p_total is null or p_total < 0 then
    raise exception 'el total a repartir no puede ser negativo' using errcode = '23514';
  end if;
  if p_unidades is null or p_coeficientes is null
     or cardinality(p_unidades) <> cardinality(p_coeficientes)
     or cardinality(p_unidades) = 0 then
    raise exception 'unidades y coeficientes deben venir en pares y no vacíos'
      using errcode = '23514';
  end if;
  select sum(c) into v_suma_coeficientes from unnest(p_coeficientes) as c;
  if abs(v_suma_coeficientes - 100) > 0.000001 then
    raise exception 'los coeficientes suman % y deben sumar 100', v_suma_coeficientes
      using errcode = '23514';
  end if;
  if (select count(distinct u) from unnest(p_unidades) as u) <> cardinality(p_unidades) then
    raise exception 'hay unidades repetidas en el reparto' using errcode = '23514';
  end if;

  return query
  with base as (
    select u.unidad_id,
           u.coeficiente,
           floor(p_total * u.coeficiente / 100 * 100) / 100 as monto_base,
           (p_total * u.coeficiente / 100)
             - floor(p_total * u.coeficiente / 100 * 100) / 100 as resto
      from unnest(p_unidades, p_coeficientes) as u(unidad_id, coeficiente)
  ),
  faltan as (
    select round((p_total - coalesce(sum(monto_base), 0)) * 100)::integer as centesimos
      from base
  ),
  ordenado as (
    select b.*,
           row_number() over (
             order by b.coeficiente desc, b.resto desc, b.unidad_id asc
           ) as posicion
      from base b
  )
  select o.unidad_id,
         o.coeficiente,
         (o.monto_base + case when o.posicion <= (select centesimos from faltan)
                              then 0.01 else 0 end)::numeric(14,2)
    from ordenado o
   order by o.unidad_id;
end;
$$;
comment on function public.repartir_por_coeficientes(numeric, uuid[], numeric[]) is
  'Reparto con suma exacta al centésimo. Centésimos sobrantes: mayor coeficiente, mayor resto, id ascendente.';

create table public.gastos_edificio (
  id uuid primary key default gen_random_uuid(),
  edificio_id uuid not null references public.edificios(id) on delete restrict,
  tipo public.tipo_gasto_edificio not null,
  descripcion text not null,
  monto numeric(14,2) not null check (monto >= 0),
  fecha date not null default current_date,
  periodo_original date not null,
  periodo_imputacion date not null,
  proveedor_id uuid references public.proveedores(id) on delete set null,
  liquidacion_id uuid, -- FK más abajo
  creado_por uuid references public.perfiles(id) on delete set null,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (periodo_original = public.periodo_de_fecha(periodo_original)),
  check (periodo_imputacion = public.periodo_de_fecha(periodo_imputacion)),
  check (periodo_imputacion >= periodo_original)
);
create index gastos_edificio_periodo_idx
  on public.gastos_edificio (edificio_id, periodo_imputacion);
comment on table public.gastos_edificio is
  'Sueldos, servicios y ajustes. Si el mes ya cerró, periodo_imputacion avanza al mes siguiente abierto (gasto tardío).';

create table public.liquidaciones (
  id uuid primary key default gen_random_uuid(),
  edificio_id uuid not null references public.edificios(id) on delete restrict,
  periodo date not null,
  estado public.estado_liquidacion not null default 'Abierta',
  total_ordenes numeric(14,2) not null default 0 check (total_ordenes >= 0),
  total_sueldos numeric(14,2) not null default 0 check (total_sueldos >= 0),
  total_servicios numeric(14,2) not null default 0 check (total_servicios >= 0),
  total_ajustes numeric(14,2) not null default 0,
  subtotal numeric(14,2) not null default 0,
  fondo_reserva_porcentaje numeric(6,3) not null default 10
    check (fondo_reserva_porcentaje >= 0),
  monto_fondo_reserva numeric(14,2) not null default 0 check (monto_fondo_reserva >= 0),
  total numeric(14,2) not null default 0 check (total >= 0),
  cerrada_por uuid references public.perfiles(id) on delete set null,
  cerrada_en timestamptz,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (edificio_id, periodo),
  check (periodo = public.periodo_de_fecha(periodo)),
  check (subtotal = total_ordenes + total_sueldos + total_servicios + total_ajustes),
  check (total = subtotal + monto_fondo_reserva),
  check (estado <> 'Cerrada' or cerrada_en is not null)
);
create index liquidaciones_periodo_idx on public.liquidaciones (periodo, estado);

alter table public.gastos_edificio
  add constraint gastos_edificio_liquidacion_fk
  foreign key (liquidacion_id) references public.liquidaciones(id) on delete set null;
alter table public.ordenes_trabajo
  add constraint ordenes_liquidacion_fk
  foreign key (liquidacion_id) references public.liquidaciones(id) on delete set null;

create table public.liquidacion_items (
  id uuid primary key default gen_random_uuid(),
  liquidacion_id uuid not null references public.liquidaciones(id) on delete cascade,
  tipo public.tipo_item_liquidacion not null,
  descripcion text not null,
  monto numeric(14,2) not null,
  orden_id uuid references public.ordenes_trabajo(id) on delete set null,
  gasto_id uuid references public.gastos_edificio(id) on delete set null,
  fecha_gasto date,
  periodo_original date,
  es_gasto_tardio boolean not null default false,
  creado_en timestamptz not null default now()
);
create index liquidacion_items_liquidacion_idx on public.liquidacion_items (liquidacion_id);

create table public.liquidacion_coeficientes (
  liquidacion_id uuid not null references public.liquidaciones(id) on delete cascade,
  unidad_id uuid not null references public.unidades(id) on delete restrict,
  coeficiente_congelado numeric(10,6) not null check (coeficiente_congelado > 0),
  monto_asignado numeric(14,2) not null check (monto_asignado >= 0),
  primary key (liquidacion_id, unidad_id)
);
comment on table public.liquidacion_coeficientes is
  'Foto de coeficientes al cerrar: cambios posteriores en unidades no alteran meses cerrados. La suma de monto_asignado es exactamente el total.';

create table public.cargos_unidad (
  id uuid primary key default gen_random_uuid(),
  liquidacion_id uuid not null references public.liquidaciones(id) on delete restrict,
  unidad_id uuid not null references public.unidades(id) on delete restrict,
  responsable_ocupante_id uuid references public.unidad_ocupantes(id) on delete set null,
  periodo date not null,
  monto_original numeric(14,2) not null,
  saldo numeric(14,2) not null,
  recargo_pendiente numeric(14,2) not null default 0 check (recargo_pendiente >= 0),
  ultimo_calculo_recargo date,
  fecha_vencimiento date not null,
  estado public.estado_cargo not null default 'Pendiente',
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (liquidacion_id, unidad_id),
  check (monto_original >= 0 and saldo >= 0 and saldo <= monto_original),
  check (fecha_vencimiento = public.fecha_vencimiento(periodo))
);
create index cargos_unidad_unidad_idx on public.cargos_unidad (unidad_id, periodo);
create index cargos_unidad_estado_idx on public.cargos_unidad (estado, fecha_vencimiento);

create table public.pagos (
  id uuid primary key default gen_random_uuid(),
  numero_recibo bigint generated by default as identity unique,
  unidad_id uuid not null references public.unidades(id) on delete restrict,
  pagador_ocupante_id uuid references public.unidad_ocupantes(id) on delete set null,
  pagador_perfil_id uuid references public.perfiles(id) on delete set null,
  fecha date not null default current_date,
  monto numeric(14,2) not null check (monto > 0),
  medio text not null default 'transferencia',
  referencia text,
  creado_por uuid references public.perfiles(id) on delete set null,
  comando_id uuid, -- FK en la migración de trazabilidad
  creado_en timestamptz not null default now()
);
create index pagos_unidad_idx on public.pagos (unidad_id, fecha desc);
comment on column public.pagos.numero_recibo is
  'Recibo correlativo; se muestra con ceros a la izquierda (0001) en la vista pagos_con_recibo.';

create table public.pago_aplicaciones (
  id uuid primary key default gen_random_uuid(),
  pago_id uuid not null references public.pagos(id) on delete cascade,
  cargo_id uuid not null references public.cargos_unidad(id) on delete restrict,
  monto_recargo numeric(14,2) not null default 0 check (monto_recargo >= 0),
  monto_capital numeric(14,2) not null default 0 check (monto_capital >= 0),
  monto_total numeric(14,2) generated always as (monto_recargo + monto_capital) stored,
  orden_imputacion integer not null default 1 check (orden_imputacion > 0),
  creado_en timestamptz not null default now(),
  unique (pago_id, cargo_id),
  check (monto_recargo + monto_capital > 0)
);
create index pago_aplicaciones_cargo_idx on public.pago_aplicaciones (cargo_id);

create table public.fondo_reserva_movimientos (
  id uuid primary key default gen_random_uuid(),
  edificio_id uuid not null references public.edificios(id) on delete restrict,
  liquidacion_id uuid references public.liquidaciones(id) on delete set null,
  tipo public.tipo_movimiento_fondo not null,
  monto numeric(14,2) not null check (monto <> 0),
  saldo_resultante numeric(14,2) check (saldo_resultante >= 0),
  fecha date not null default current_date,
  descripcion text not null default '',
  creado_por uuid references public.perfiles(id) on delete set null,
  creado_en timestamptz not null default now()
);
create index fondo_movimientos_edificio_idx
  on public.fondo_reserva_movimientos (edificio_id, creado_en desc);
create unique index fondo_movimientos_inicial_uidx
  on public.fondo_reserva_movimientos (edificio_id) where tipo = 'inicial';

create table public.cierres_liquidacion (
  id uuid primary key default gen_random_uuid(),
  liquidacion_id uuid not null unique references public.liquidaciones(id) on delete restrict,
  cerrado_por uuid references public.perfiles(id) on delete set null,
  total numeric(14,2) not null check (total >= 0),
  cantidad_unidades integer not null check (cantidad_unidades > 0),
  resumen jsonb not null default '{}'::jsonb,
  creado_en timestamptz not null default now()
);

do $$
declare t text;
begin
  foreach t in array array['gastos_edificio','liquidaciones','cargos_unidad']
  loop
    execute format(
      'create trigger %I_tocar_revision before update on public.%I
         for each row execute function privado.tocar_revision()', t, t);
  end loop;
end;
$$;

-- Siguiente período abierto para un edificio (salta meses ya cerrados).
create or replace function public.siguiente_periodo_abierto(
  p_edificio_id uuid, p_periodo date
)
returns date
language plpgsql
stable
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_periodo date := public.periodo_de_fecha(p_periodo);
begin
  while exists (
    select 1 from public.liquidaciones l
    where l.edificio_id = p_edificio_id and l.periodo = v_periodo
      and l.estado = 'Cerrada'
  ) loop
    v_periodo := (v_periodo + interval '1 month')::date;
  end loop;
  return v_periodo;
end;
$$;

create or replace function public.validar_coeficientes(p_edificio_id uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_suma numeric;
begin
  select coalesce(sum(coeficiente), 0) into v_suma
    from public.unidades
   where edificio_id = p_edificio_id and activa;
  if abs(v_suma - 100) > 0.000001 then
    raise exception 'los coeficientes del edificio suman % y deben sumar 100', v_suma
      using errcode = '23514';
  end if;
  return v_suma;
end;
$$;

-- Gasto tardío: si el mes de imputación ya cerró, pasa al siguiente abierto.
create or replace function privado.imputar_gasto_tardio()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
begin
  new.periodo_imputacion := public.siguiente_periodo_abierto(
    new.edificio_id, new.periodo_imputacion);
  return new;
end;
$$;

create trigger gastos_edificio_imputar_tardio
  before insert on public.gastos_edificio
  for each row execute function privado.imputar_gasto_tardio();

-- Orden que se cierra tarde: se imputa al mes siguiente abierto.
create or replace function privado.imputar_orden_cerrada()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
begin
  if new.estado = 'Cerrada'
     and (tg_op = 'INSERT' or old.estado is distinct from 'Cerrada') then
    new.mes_liquidacion := public.siguiente_periodo_abierto(
      new.edificio_id,
      coalesce(new.mes_liquidacion,
               public.periodo_de_fecha(coalesce(new.fecha_fin, current_date))));
  end if;
  return new;
end;
$$;

create trigger ordenes_imputar_cierre
  before insert or update of estado, mes_liquidacion on public.ordenes_trabajo
  for each row execute function privado.imputar_orden_cerrada();

-- Mes cerrado bloqueado: la liquidación y su detalle no se tocan. Los
-- ajustes se proponen y entran como gasto del mes abierto siguiente.
create or replace function privado.bloquear_liquidacion_cerrada()
returns trigger
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  if old.estado = 'Cerrada' then
    raise exception 'la liquidación del período % ya está cerrada y no se modifica',
      old.periodo using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger liquidaciones_bloquear_cerrada
  before update or delete on public.liquidaciones
  for each row execute function privado.bloquear_liquidacion_cerrada();

create or replace function privado.bloquear_detalle_liquidacion_cerrada()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_liquidacion_id uuid := coalesce(
    case when tg_op = 'DELETE' then old.liquidacion_id else new.liquidacion_id end);
begin
  if exists (
    select 1 from public.liquidaciones l
    where l.id = v_liquidacion_id and l.estado = 'Cerrada'
  ) then
    raise exception 'el detalle de una liquidación cerrada no se modifica'
      using errcode = '42501';
  end if;
  return coalesce(new, old);
end;
$$;

create trigger liquidacion_items_bloquear
  before insert or update or delete on public.liquidacion_items
  for each row execute function privado.bloquear_detalle_liquidacion_cerrada();
create trigger liquidacion_coeficientes_bloquear
  before insert or update or delete on public.liquidacion_coeficientes
  for each row execute function privado.bloquear_detalle_liquidacion_cerrada();

-- En cargos de meses cerrados solo se mueve saldo/recargo/estado por pagos.
create or replace function privado.proteger_cargo()
returns trigger
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  if new.monto_original is distinct from old.monto_original
     or new.unidad_id is distinct from old.unidad_id
     or new.periodo is distinct from old.periodo
     or new.fecha_vencimiento is distinct from old.fecha_vencimiento then
    raise exception 'el cargo emitido no se modifica; solo se cobra'
      using errcode = '42501';
  end if;
  if (new.saldo is distinct from old.saldo
      or new.recargo_pendiente is distinct from old.recargo_pendiente)
     and coalesce(current_setting('app.en_aplicacion_pago', true), '') <> '1'
     and coalesce(current_setting('app.en_calculo_recargo', true), '') <> '1' then
    raise exception 'el saldo del cargo solo cambia por pagos y recargos'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger cargos_proteger
  before update on public.cargos_unidad
  for each row execute function privado.proteger_cargo();

-- Aplicación de pago: baja recargo y capital, y recalcula el estado.
-- Morosa: saldo mayor a cero con vencimiento de más de 2 meses.
create or replace function privado.aplicar_pago_a_cargo()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_cargo public.cargos_unidad%rowtype;
  v_fecha_pago date;
  v_saldo numeric(14,2);
  v_recargo numeric(14,2);
begin
  select * into v_cargo from public.cargos_unidad where id = new.cargo_id for update;
  select fecha into v_fecha_pago from public.pagos where id = new.pago_id;
  if new.monto_capital > v_cargo.saldo or new.monto_recargo > v_cargo.recargo_pendiente then
    raise exception 'la aplicación supera la deuda del cargo' using errcode = '23514';
  end if;
  v_saldo := v_cargo.saldo - new.monto_capital;
  v_recargo := v_cargo.recargo_pendiente - new.monto_recargo;
  perform set_config('app.en_aplicacion_pago', '1', true);
  update public.cargos_unidad
     set saldo = v_saldo,
         recargo_pendiente = v_recargo,
         estado = case
           when v_saldo + v_recargo <= 0 then 'Pagada'::public.estado_cargo
           when v_cargo.fecha_vencimiento < (v_fecha_pago - interval '2 months')::date
             then 'Morosa'::public.estado_cargo
           when v_saldo < v_cargo.monto_original then 'Parcial'::public.estado_cargo
           else 'Pendiente'::public.estado_cargo
         end
   where id = new.cargo_id;
  perform set_config('app.en_aplicacion_pago', '', true);
  return new;
end;
$$;

create trigger pago_aplicaciones_aplicar
  before insert on public.pago_aplicaciones
  for each row execute function privado.aplicar_pago_a_cargo();

-- Fondo de reserva: el movimiento mueve el saldo del edificio.
create or replace function privado.aplicar_movimiento_fondo()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_saldo numeric(14,2);
begin
  select fondo_reserva_saldo into v_saldo
    from public.edificios where id = new.edificio_id for update;
  if not found then
    raise exception 'edificio inexistente' using errcode = '23503';
  end if;
  v_saldo := v_saldo + new.monto;
  if v_saldo < 0 then
    raise exception 'el fondo de reserva no puede quedar negativo' using errcode = '23514';
  end if;
  new.saldo_resultante := v_saldo;
  perform set_config('app.en_fondo_reserva', '1', true);
  update public.edificios set fondo_reserva_saldo = v_saldo where id = new.edificio_id;
  perform set_config('app.en_fondo_reserva', '', true);
  return new;
end;
$$;

create trigger fondo_movimientos_aplicar
  before insert on public.fondo_reserva_movimientos
  for each row execute function privado.aplicar_movimiento_fondo();
