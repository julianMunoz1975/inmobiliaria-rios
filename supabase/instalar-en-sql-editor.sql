-- ============================================================
-- Inmobiliaria Ríos — instalación completa en Supabase
-- Pegar TODO este archivo en SQL Editor y pulsar Run (una vez).
-- Orden: 9 migraciones + usuarios de prueba + seed + verificación.
-- Cuentas de prueba: ver README (contraseña Prueba2026!).
-- ============================================================

-- >>> supabase/migrations/20261222000100_base_perfiles_edificios.sql

-- Inmobiliaria Ríos — base, perfiles por rol, edificios y unidades.
-- Moneda de trabajo: UYU. Idioma de dominio: español rioplatense.
-- Seguridad: el rol vive en public.perfiles y nunca se toma de user_metadata
-- (un alta pública podría falsificarlo). Un usuario nuevo queda sin rol y
-- desactivado hasta que administración lo active. No se usa service_role
-- en la aplicación: las mutaciones sensibles van por RPC SECURITY DEFINER.

-- Sin extensiones: gen_random_uuid() y sha256() son del núcleo de PostgreSQL.
create schema if not exists privado;
comment on schema privado is 'Funciones internas de autorización y trazabilidad. No exponer en la API.';

-- ---------------------------------------------------------------------------
-- Tipos / estados del briefing
-- ---------------------------------------------------------------------------
create type public.rol_usuario as enum (
  'administracion', 'compras', 'encargado', 'proveedor',
  'copropietario', 'inquilino'
);
create type public.tipo_ocupante as enum ('propietario', 'inquilino');
create type public.prioridad as enum ('Baja', 'Media', 'Alta', 'Urgente');
create type public.estado_pedido as enum (
  'Nuevo', 'En revisión', 'Convertido en orden', 'Rechazado', 'Cancelado'
);
create type public.estado_orden as enum (
  'Pendiente', 'Asignada', 'En curso', 'Esperando material',
  'Esperando conformidad', 'Cerrada', 'Cancelada'
);
create type public.estado_solicitud_compra as enum (
  'Pendiente', 'En compra', 'Cumplida', 'Cancelada'
);
create type public.estado_compra as enum (
  'Solicitud', 'Presupuestando', 'Esperando aprobación', 'Aprobada',
  'Ordenada', 'Recibida parcial', 'Recibida', 'Facturada',
  'Cerrada', 'Rechazada', 'Cancelada'
);
create type public.estado_presupuesto as enum (
  'Presentado', 'Aprobado', 'Rechazado', 'Vencido'
);
create type public.estado_factura as enum (
  'Pendiente aprobación', 'Aprobada', 'Rechazada', 'Pagada'
);
create type public.tipo_movimiento_stock as enum ('entrada', 'salida', 'ajuste_entrada', 'ajuste_salida');
create type public.estado_liquidacion as enum ('Abierta', 'Cerrada');
create type public.tipo_gasto_edificio as enum ('sueldo', 'servicio', 'ajuste');
create type public.tipo_item_liquidacion as enum (
  'orden', 'sueldo', 'servicio', 'fondo_reserva', 'ajuste'
);
create type public.estado_cargo as enum (
  'Pendiente', 'Parcial', 'Pagada', 'Morosa', 'Anulada'
);
create type public.tipo_movimiento_fondo as enum ('inicial', 'aporte', 'uso', 'ajuste');
create type public.estado_comando as enum ('recibido', 'aplicado', 'rechazado');
create type public.estado_propuesta as enum (
  'pendiente', 'aprobada', 'rechazada', 'aplicada'
);

-- ---------------------------------------------------------------------------
-- Utilidades comunes
-- ---------------------------------------------------------------------------
create or replace function privado.tocar_revision()
returns trigger
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  new.actualizado_en := now();
  -- La revisión es del servidor: cualquier intento de fijarla a mano se ignora.
  new.revision := old.revision + 1;
  return new;
end;
$$;

create or replace function public.periodo_de_fecha(p_fecha date)
returns date
language sql
immutable
set search_path = public, pg_temp
as $$ select date_trunc('month', p_fecha)::date $$;

comment on function public.periodo_de_fecha(date) is
  'Primer día del mes de una fecha; los períodos de liquidación se guardan así.';

-- ---------------------------------------------------------------------------
-- Edificios, proveedores, perfiles, unidades y ocupantes
-- ---------------------------------------------------------------------------
create table public.edificios (
  id uuid primary key default gen_random_uuid(),
  codigo text not null unique,
  nombre text not null,
  direccion text not null,
  ciudad text not null default 'Montevideo',
  departamento text not null default 'Montevideo',
  fondo_reserva_saldo numeric(14,2) not null default 0
    check (fondo_reserva_saldo >= 0),
  fondo_reserva_piso numeric(14,2) not null default 40000
    check (fondo_reserva_piso >= 0),
  activo boolean not null default true,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
comment on table public.edificios is
  'Edificios administrados. fondo_reserva_piso = 40000 UYU por defecto: por debajo se alerta (vista fondo_reserva_alertas), no se bloquea.';

create table public.proveedores (
  id uuid primary key default gen_random_uuid(),
  razon_social text not null,
  nombre_fantasia text,
  rut text unique,
  rubro text not null,
  email text,
  telefono text,
  activo boolean not null default true,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);

create table public.perfiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text not null,
  nombre text not null default '',
  apellido text not null default '',
  -- Null = alta sin activar. El rol NO es elegible en un registro público.
  rol public.rol_usuario,
  activo boolean not null default false,
  edificio_principal_id uuid references public.edificios(id) on delete set null,
  proveedor_id uuid references public.proveedores(id) on delete set null,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (rol is distinct from 'proveedor' or proveedor_id is not null),
  check (rol is distinct from 'encargado' or edificio_principal_id is not null)
);
create unique index perfiles_email_lower_uidx on public.perfiles (lower(email));
create index perfiles_rol_idx on public.perfiles (rol) where activo;
comment on table public.perfiles is
  'Un perfil por usuario de Supabase Auth. rol null + activo=false hasta que administración asigna rol (RPC asignar_rol_usuario o SQL de administración).';

create table public.unidades (
  id uuid primary key default gen_random_uuid(),
  edificio_id uuid not null references public.edificios(id) on delete restrict,
  codigo text not null,
  piso text,
  puerta text,
  tipo text not null default 'apartamento',
  -- Coeficiente de copropiedad en porcentaje. La suma por edificio debe dar
  -- 100; se valida al cerrar la liquidación (validar_coeficientes) para
  -- permitir cargar unidades de a una.
  coeficiente numeric(10,6) not null check (coeficiente > 0 and coeficiente <= 100),
  activa boolean not null default true,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (edificio_id, codigo)
);
create index unidades_edificio_idx on public.unidades (edificio_id) where activa;

create table public.unidad_ocupantes (
  id uuid primary key default gen_random_uuid(),
  unidad_id uuid not null references public.unidades(id) on delete restrict,
  perfil_id uuid references public.perfiles(id) on delete set null,
  tipo public.tipo_ocupante not null,
  nombre text not null,
  documento text,
  email text,
  telefono text,
  es_responsable_pago boolean not null default false,
  desde date not null default current_date,
  hasta date,
  activo boolean not null default true,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (hasta is null or hasta >= desde)
);
create index unidad_ocupantes_unidad_idx on public.unidad_ocupantes (unidad_id) where activo;
create index unidad_ocupantes_perfil_idx on public.unidad_ocupantes (perfil_id) where activo;
-- Un solo responsable de pago vigente por unidad (propietario o inquilino).
create unique index unidad_ocupantes_responsable_uidx
  on public.unidad_ocupantes (unidad_id)
  where activo and es_responsable_pago and hasta is null;
create unique index unidad_ocupantes_perfil_unidad_uidx
  on public.unidad_ocupantes (perfil_id, unidad_id, tipo)
  where activo and perfil_id is not null;
comment on table public.unidad_ocupantes is
  'Propietario e inquilino de cada unidad. es_responsable_pago define a quién se le imputa el cargo; el copropietario igual ve la deuda de su unidad.';

create table public.encargados_edificios (
  perfil_id uuid not null references public.perfiles(id) on delete cascade,
  edificio_id uuid not null references public.edificios(id) on delete cascade,
  activo boolean not null default true,
  creado_en timestamptz not null default now(),
  primary key (perfil_id, edificio_id)
);
create index encargados_edificios_edificio_idx
  on public.encargados_edificios (edificio_id) where activo;

-- Revisión + actualizado_en en todas las tablas con esas columnas.
do $$
declare t text;
begin
  foreach t in array array['edificios','proveedores','perfiles','unidades','unidad_ocupantes']
  loop
    execute format(
      'create trigger %I_tocar_revision before update on public.%I
         for each row execute function privado.tocar_revision()', t, t);
  end loop;
end;
$$;

-- Alta en Auth => perfil sin rol. Nunca leer el rol de raw_user_meta_data.
create or replace function privado.crear_perfil_al_registrarse()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
begin
  insert into public.perfiles (id, email, nombre, rol, activo)
  values (
    new.id,
    coalesce(new.email, ''),
    coalesce(new.raw_user_meta_data ->> 'nombre', ''),
    null,
    false
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

create trigger al_crear_usuario_auth
  after insert on auth.users
  for each row execute function privado.crear_perfil_al_registrarse();

-- Solo administración (o el SQL de administración, sin sesión) cambia roles.
create or replace function privado.proteger_rol_perfil()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
begin
  if (new.rol is distinct from old.rol or new.activo is distinct from old.activo)
     and auth.uid() is not null
     and not exists (
       select 1 from public.perfiles p
       where p.id = auth.uid() and p.rol = 'administracion' and p.activo
     ) then
    raise exception 'solo administración puede asignar roles o activar perfiles'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger perfiles_proteger_rol
  before update on public.perfiles
  for each row execute function privado.proteger_rol_perfil();

-- El saldo del fondo solo se mueve por fondo_reserva_movimientos.
create or replace function privado.proteger_saldo_fondo()
returns trigger
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  if new.fondo_reserva_saldo is distinct from old.fondo_reserva_saldo
     and coalesce(current_setting('app.en_fondo_reserva', true), '') <> '1' then
    raise exception 'el saldo del fondo de reserva solo cambia por movimientos del fondo'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger edificios_proteger_saldo_fondo
  before update on public.edificios
  for each row execute function privado.proteger_saldo_fondo();

-- >>> supabase/migrations/20261222000200_pedidos_ordenes_deposito.sql

-- Pedidos, órdenes de trabajo, preventivas y depósito (stock).

create table public.preventivas (
  id uuid primary key default gen_random_uuid(),
  edificio_id uuid not null references public.edificios(id) on delete restrict,
  nombre text not null,
  descripcion text not null default '',
  frecuencia_dias integer not null check (frecuencia_dias > 0),
  ultima_ejecucion date,
  proxima_ejecucion date not null,
  proveedor_id uuid references public.proveedores(id) on delete set null,
  activa boolean not null default true,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (ultima_ejecucion is null or proxima_ejecucion >= ultima_ejecucion)
);
create index preventivas_proxima_idx on public.preventivas (proxima_ejecucion) where activa;

create table public.pedidos (
  id uuid primary key default gen_random_uuid(),
  numero bigint generated by default as identity unique,
  edificio_id uuid not null references public.edificios(id) on delete restrict,
  unidad_id uuid references public.unidades(id) on delete set null,
  solicitante_perfil_id uuid references public.perfiles(id) on delete set null,
  preventiva_id uuid references public.preventivas(id) on delete set null,
  titulo text not null,
  descripcion text not null default '',
  categoria text not null default 'general',
  prioridad public.prioridad not null default 'Media',
  estado public.estado_pedido not null default 'Nuevo',
  motivo_rechazo text,
  orden_id uuid, -- FK al final de esta migración (ordenes todavía no existe)
  fecha_solicitada date not null default current_date,
  fecha_limite date,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (estado <> 'Rechazado' or motivo_rechazo is not null)
);
create index pedidos_edificio_estado_idx on public.pedidos (edificio_id, estado);
create index pedidos_unidad_idx on public.pedidos (unidad_id);
create index pedidos_solicitante_idx on public.pedidos (solicitante_perfil_id);

create table public.ordenes_trabajo (
  id uuid primary key default gen_random_uuid(),
  numero bigint generated by default as identity unique,
  pedido_id uuid unique references public.pedidos(id) on delete set null,
  edificio_id uuid not null references public.edificios(id) on delete restrict,
  unidad_id uuid references public.unidades(id) on delete set null,
  proveedor_id uuid references public.proveedores(id) on delete set null,
  encargado_perfil_id uuid references public.perfiles(id) on delete set null,
  titulo text not null,
  descripcion text not null default '',
  categoria text not null default 'general',
  prioridad public.prioridad not null default 'Media',
  estado public.estado_orden not null default 'Pendiente',
  fecha_programada date,
  fecha_inicio date,
  fecha_fin date,
  costo_mano_obra numeric(14,2) not null default 0 check (costo_mano_obra >= 0),
  costo_materiales numeric(14,2) not null default 0 check (costo_materiales >= 0),
  costo_total numeric(14,2) generated always as (costo_mano_obra + costo_materiales) stored,
  monto_presupuesto_aprobado numeric(14,2) check (monto_presupuesto_aprobado >= 0),
  -- Cierre solo con conformidad del encargado (ver trigger y RPC cerrar_orden).
  conformidad_encargado boolean not null default false,
  conformidad_por uuid references public.perfiles(id) on delete set null,
  conformidad_en timestamptz,
  -- Mes al que se imputa en la liquidación; si ese mes ya cerró, el gasto
  -- tardío pasa al mes siguiente abierto (trigger en migración de liquidación).
  mes_liquidacion date,
  liquidacion_id uuid, -- FK en la migración de liquidación
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (fecha_fin is null or fecha_inicio is null or fecha_fin >= fecha_inicio),
  check (mes_liquidacion is null or mes_liquidacion = public.periodo_de_fecha(mes_liquidacion)),
  check (estado <> 'Cerrada' or conformidad_encargado)
);
create index ordenes_edificio_estado_idx on public.ordenes_trabajo (edificio_id, estado);
create index ordenes_proveedor_idx on public.ordenes_trabajo (proveedor_id);
create index ordenes_mes_liquidacion_idx on public.ordenes_trabajo (edificio_id, mes_liquidacion)
  where estado = 'Cerrada';

alter table public.pedidos
  add constraint pedidos_orden_fk
  foreign key (orden_id) references public.ordenes_trabajo(id) on delete set null;

-- ---------------------------------------------------------------------------
-- Depósito
-- ---------------------------------------------------------------------------
create table public.insumos (
  id uuid primary key default gen_random_uuid(),
  codigo text not null unique,
  nombre text not null,
  unidad_medida text not null default 'unidad',
  stock_actual numeric(14,3) not null default 0 check (stock_actual >= 0),
  stock_minimo numeric(14,3) not null default 0 check (stock_minimo >= 0),
  costo_promedio numeric(14,4) not null default 0 check (costo_promedio >= 0),
  costo_referencia numeric(14,2) not null default 0 check (costo_referencia >= 0),
  activo boolean not null default true,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
comment on table public.insumos is
  'Depósito central. stock_actual nunca negativo (check + bloqueo en RPC). costo_promedio ponderado: se recalcula en cada entrada; la salida se valoriza al promedio vigente.';

create table public.orden_materiales (
  orden_id uuid not null references public.ordenes_trabajo(id) on delete cascade,
  insumo_id uuid not null references public.insumos(id) on delete restrict,
  cantidad_requerida numeric(14,3) not null default 0,
  cantidad_entregada numeric(14,3) not null default 0,
  costo_unitario_snapshot numeric(14,4) not null default 0 check (costo_unitario_snapshot >= 0),
  primary key (orden_id, insumo_id),
  check (cantidad_requerida >= 0 and cantidad_entregada >= 0
         and cantidad_entregada <= cantidad_requerida)
);

create table public.solicitudes_compra (
  id uuid primary key default gen_random_uuid(),
  orden_id uuid references public.ordenes_trabajo(id) on delete set null,
  insumo_id uuid references public.insumos(id) on delete set null,
  edificio_id uuid references public.edificios(id) on delete set null,
  cantidad_faltante numeric(14,3) not null check (cantidad_faltante > 0),
  motivo text not null default 'Faltante de depósito',
  estado public.estado_solicitud_compra not null default 'Pendiente',
  compra_id uuid, -- FK en la migración de compras
  solicitada_por uuid references public.perfiles(id) on delete set null,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
create index solicitudes_compra_estado_idx on public.solicitudes_compra (estado);
create unique index solicitudes_compra_abierta_uidx
  on public.solicitudes_compra (orden_id, insumo_id)
  where estado in ('Pendiente', 'En compra') and orden_id is not null and insumo_id is not null;
comment on table public.solicitudes_compra is
  'Faltante al entregar material: genera esta solicitud y deja la orden en Esperando material (RPC registrar_salida_stock).';

create table public.movimientos_stock (
  id uuid primary key default gen_random_uuid(),
  insumo_id uuid not null references public.insumos(id) on delete restrict,
  tipo public.tipo_movimiento_stock not null,
  cantidad numeric(14,3) not null check (cantidad > 0),
  costo_unitario numeric(14,4) not null default 0 check (costo_unitario >= 0),
  costo_total numeric(14,2) generated always as (round(cantidad * costo_unitario, 2)) stored,
  stock_resultante numeric(14,3) check (stock_resultante >= 0),
  orden_id uuid references public.ordenes_trabajo(id) on delete set null,
  compra_id uuid,     -- FK en la migración de compras
  recepcion_id uuid,  -- FK en la migración de compras
  motivo text not null default '',
  creado_por uuid references public.perfiles(id) on delete set null,
  comando_id uuid,    -- FK en la migración de trazabilidad
  creado_en timestamptz not null default now(),
  -- Toda salida va atada a una orden de trabajo.
  check (tipo not in ('salida', 'ajuste_salida') or orden_id is not null)
);
create index movimientos_stock_insumo_idx on public.movimientos_stock (insumo_id, creado_en desc);
create index movimientos_stock_orden_idx on public.movimientos_stock (orden_id);
-- Semilla idempotente: un solo stock inicial por insumo.
create unique index movimientos_stock_inicial_uidx
  on public.movimientos_stock (insumo_id)
  where motivo = 'Stock inicial de semilla';

do $$
declare t text;
begin
  foreach t in array array['preventivas','pedidos','ordenes_trabajo','insumos','solicitudes_compra']
  loop
    execute format(
      'create trigger %I_tocar_revision before update on public.%I
         for each row execute function privado.tocar_revision()', t, t);
  end loop;
end;
$$;

-- La unidad tiene que pertenecer al edificio declarado.
create or replace function privado.validar_unidad_edificio()
returns trigger
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  if new.unidad_id is not null and not exists (
    select 1 from public.unidades u
    where u.id = new.unidad_id and u.edificio_id = new.edificio_id
  ) then
    raise exception 'la unidad no pertenece al edificio indicado' using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger pedidos_validar_unidad
  before insert or update of unidad_id, edificio_id on public.pedidos
  for each row execute function privado.validar_unidad_edificio();
create trigger ordenes_validar_unidad
  before insert or update of unidad_id, edificio_id on public.ordenes_trabajo
  for each row execute function privado.validar_unidad_edificio();

-- Stock y costo promedio se mantienen desde el libro de movimientos.
create or replace function privado.aplicar_movimiento_stock()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_insumo public.insumos%rowtype;
  v_nuevo_stock numeric(14,3);
  v_nuevo_promedio numeric(14,4);
begin
  select * into v_insumo from public.insumos where id = new.insumo_id for update;
  if not found then
    raise exception 'insumo inexistente' using errcode = '23503';
  end if;

  if new.tipo in ('entrada', 'ajuste_entrada') then
    if new.costo_unitario <= 0 then
      new.costo_unitario := v_insumo.costo_referencia;
    end if;
    v_nuevo_stock := v_insumo.stock_actual + new.cantidad;
    v_nuevo_promedio := case
      when v_nuevo_stock > 0 then
        round((v_insumo.stock_actual * v_insumo.costo_promedio
               + new.cantidad * new.costo_unitario) / v_nuevo_stock, 4)
      else new.costo_unitario
    end;
  else
    -- Salida: nunca por debajo de cero.
    if new.cantidad > v_insumo.stock_actual then
      raise exception 'stock insuficiente: hay % y se piden %',
        v_insumo.stock_actual, new.cantidad using errcode = '23514';
    end if;
    new.costo_unitario := v_insumo.costo_promedio;
    v_nuevo_stock := v_insumo.stock_actual - new.cantidad;
    v_nuevo_promedio := v_insumo.costo_promedio;
  end if;

  new.stock_resultante := v_nuevo_stock;
  perform set_config('app.en_movimiento_stock', '1', true);
  update public.insumos
     set stock_actual = v_nuevo_stock, costo_promedio = v_nuevo_promedio
   where id = new.insumo_id;
  perform set_config('app.en_movimiento_stock', '', true);
  return new;
end;
$$;

create trigger movimientos_stock_aplicar
  before insert on public.movimientos_stock
  for each row execute function privado.aplicar_movimiento_stock();

-- Nadie toca stock/promedio a mano por fuera de un movimiento.
create or replace function privado.proteger_stock_insumo()
returns trigger
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  if (new.stock_actual is distinct from old.stock_actual
      or new.costo_promedio is distinct from old.costo_promedio)
     and coalesce(current_setting('app.en_movimiento_stock', true), '') <> '1' then
    raise exception 'el stock y el costo promedio solo cambian por movimientos de depósito'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger insumos_proteger_stock
  before update on public.insumos
  for each row execute function privado.proteger_stock_insumo();

-- >>> supabase/migrations/20261222000300_compras_proveedores.sql

-- Compras y proveedores.
-- Reglas: presupuesto obligatorio para aprobar; más de 25000 UYU exige dos
-- presupuestos (de proveedores distintos) y aprobación de administración;
-- recepción parcial permitida; factura hasta +10 % del presupuesto aprobado
-- sin nueva aprobación, por encima queda Pendiente aprobación.

create table public.compras (
  id uuid primary key default gen_random_uuid(),
  numero bigint generated by default as identity unique,
  edificio_id uuid references public.edificios(id) on delete set null,
  proveedor_id uuid references public.proveedores(id) on delete set null,
  solicitud_id uuid references public.solicitudes_compra(id) on delete set null,
  orden_id uuid references public.ordenes_trabajo(id) on delete set null,
  descripcion text not null,
  estado public.estado_compra not null default 'Solicitud',
  moneda text not null default 'UYU' check (moneda = 'UYU'),
  monto_estimado numeric(14,2) not null default 0 check (monto_estimado >= 0),
  monto_aprobado numeric(14,2) check (monto_aprobado >= 0),
  requiere_aprobacion_admin boolean generated always as
    (coalesce(monto_aprobado, monto_estimado) > 25000) stored,
  aprobada_por uuid references public.perfiles(id) on delete set null,
  aprobada_en timestamptz,
  fecha_orden date,
  fecha_entrega_estimada date,
  creada_por uuid references public.perfiles(id) on delete set null,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
create index compras_estado_idx on public.compras (estado);
create index compras_proveedor_idx on public.compras (proveedor_id);

alter table public.solicitudes_compra
  add constraint solicitudes_compra_compra_fk
  foreign key (compra_id) references public.compras(id) on delete set null;

create table public.compra_items (
  id uuid primary key default gen_random_uuid(),
  compra_id uuid not null references public.compras(id) on delete cascade,
  insumo_id uuid references public.insumos(id) on delete set null,
  descripcion text not null,
  cantidad_solicitada numeric(14,3) not null,
  cantidad_recibida numeric(14,3) not null default 0,
  precio_unitario_aprobado numeric(14,2) not null default 0 check (precio_unitario_aprobado >= 0),
  subtotal numeric(14,2) generated always as
    (round(cantidad_solicitada * precio_unitario_aprobado, 2)) stored,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (cantidad_solicitada > 0 and cantidad_recibida >= 0
         and cantidad_recibida <= cantidad_solicitada)
);
create index compra_items_compra_idx on public.compra_items (compra_id);

create table public.presupuestos (
  id uuid primary key default gen_random_uuid(),
  compra_id uuid not null references public.compras(id) on delete cascade,
  proveedor_id uuid not null references public.proveedores(id) on delete restrict,
  numero text not null,
  monto_total numeric(14,2) not null check (monto_total >= 0),
  moneda text not null default 'UYU' check (moneda = 'UYU'),
  fecha date not null default current_date,
  validez_hasta date,
  estado public.estado_presupuesto not null default 'Presentado',
  archivo_url text,
  creado_por uuid references public.perfiles(id) on delete set null,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (compra_id, proveedor_id, numero),
  check (validez_hasta is null or validez_hasta >= fecha)
);
create index presupuestos_compra_idx on public.presupuestos (compra_id, estado);
create index presupuestos_proveedor_idx on public.presupuestos (proveedor_id);

create table public.recepciones_compra (
  id uuid primary key default gen_random_uuid(),
  compra_id uuid not null references public.compras(id) on delete restrict,
  fecha date not null default current_date,
  remito text,
  observaciones text not null default '',
  recibida_por uuid references public.perfiles(id) on delete set null,
  creado_en timestamptz not null default now()
);
create index recepciones_compra_idx on public.recepciones_compra (compra_id);

create table public.recepcion_items (
  id uuid primary key default gen_random_uuid(),
  recepcion_id uuid not null references public.recepciones_compra(id) on delete cascade,
  compra_item_id uuid not null references public.compra_items(id) on delete restrict,
  cantidad numeric(14,3) not null check (cantidad > 0),
  costo_unitario numeric(14,2) not null check (costo_unitario >= 0),
  unique (recepcion_id, compra_item_id)
);

alter table public.movimientos_stock
  add constraint movimientos_stock_compra_fk
  foreign key (compra_id) references public.compras(id) on delete set null,
  add constraint movimientos_stock_recepcion_fk
  foreign key (recepcion_id) references public.recepciones_compra(id) on delete set null;

create table public.facturas_proveedor (
  id uuid primary key default gen_random_uuid(),
  proveedor_id uuid not null references public.proveedores(id) on delete restrict,
  compra_id uuid references public.compras(id) on delete set null,
  orden_id uuid references public.ordenes_trabajo(id) on delete set null,
  numero text not null,
  fecha date not null default current_date,
  monto numeric(14,2) not null,
  monto_presupuesto_aprobado numeric(14,2) not null,
  diferencia_porcentaje numeric(9,4) generated always as (
    case when monto_presupuesto_aprobado > 0
      then round((monto - monto_presupuesto_aprobado) / monto_presupuesto_aprobado * 100, 4)
      else 0 end
  ) stored,
  estado public.estado_factura not null default 'Pendiente aprobación',
  nueva_aprobacion_por uuid references public.perfiles(id) on delete set null,
  nueva_aprobacion_en timestamptz,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (compra_id is not null or orden_id is not null),
  unique (proveedor_id, numero),
  -- Aprobada por encima del +10 % solo con nueva aprobación registrada.
  check (
    estado not in ('Aprobada', 'Pagada')
    or monto <= round(monto_presupuesto_aprobado * 1.10, 2)
    or nueva_aprobacion_por is not null
  )
);
create index facturas_proveedor_idx on public.facturas_proveedor (proveedor_id, estado);
create index facturas_compra_idx on public.facturas_proveedor (compra_id);
create index facturas_orden_idx on public.facturas_proveedor (orden_id);

do $$
declare t text;
begin
  foreach t in array array['compras','compra_items','presupuestos','facturas_proveedor']
  loop
    execute format(
      'create trigger %I_tocar_revision before update on public.%I
         for each row execute function privado.tocar_revision()', t, t);
  end loop;
end;
$$;

-- Presupuesto obligatorio y regla de los 25000 UYU, también si alguien
-- actualiza la tabla por fuera de la RPC.
create or replace function privado.validar_aprobacion_compra()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_presupuestos integer;
  v_proveedores integer;
begin
  if new.estado in ('Aprobada', 'Ordenada', 'Recibida parcial', 'Recibida', 'Facturada', 'Cerrada') then
    select count(*), count(distinct proveedor_id)
      into v_presupuestos, v_proveedores
      from public.presupuestos
     where compra_id = new.id and estado in ('Presentado', 'Aprobado');
    if v_presupuestos = 0 then
      raise exception 'presupuesto obligatorio: la compra no tiene presupuestos'
        using errcode = '23514';
    end if;
    if coalesce(new.monto_aprobado, new.monto_estimado) > 25000 then
      if v_proveedores < 2 then
        raise exception 'compras de más de 25000 UYU exigen dos presupuestos de proveedores distintos'
          using errcode = '23514';
      end if;
      if new.aprobada_por is not null and not exists (
        select 1 from public.perfiles p
        where p.id = new.aprobada_por and p.rol = 'administracion' and p.activo
      ) then
        raise exception 'compras de más de 25000 UYU requieren aprobación de administración'
          using errcode = '42501';
      end if;
    end if;
  end if;
  return new;
end;
$$;

create trigger compras_validar_aprobacion
  before insert or update of estado, monto_aprobado, monto_estimado, aprobada_por
  on public.compras
  for each row execute function privado.validar_aprobacion_compra();

-- La factura tiene que ser del proveedor de la compra u orden.
create or replace function privado.validar_factura_proveedor()
returns trigger
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  if new.compra_id is not null and exists (
    select 1 from public.compras c
    where c.id = new.compra_id and c.proveedor_id is not null
      and c.proveedor_id <> new.proveedor_id
  ) then
    raise exception 'la factura no es del proveedor de la compra' using errcode = '23514';
  end if;
  if new.orden_id is not null and exists (
    select 1 from public.ordenes_trabajo o
    where o.id = new.orden_id and o.proveedor_id is not null
      and o.proveedor_id <> new.proveedor_id
  ) then
    raise exception 'la factura no es del proveedor de la orden' using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger facturas_validar_proveedor
  before insert or update of proveedor_id, compra_id, orden_id
  on public.facturas_proveedor
  for each row execute function privado.validar_factura_proveedor();

-- Recepción (parcial o total): suma a lo recibido y entra a depósito con
-- costo promedio ponderado vía movimientos_stock.
create or replace function privado.aplicar_recepcion_item()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_item public.compra_items%rowtype;
  v_compra_id uuid;
begin
  select ci.* into v_item
    from public.compra_items ci where ci.id = new.compra_item_id for update;
  if not found then
    raise exception 'ítem de compra inexistente' using errcode = '23503';
  end if;
  if v_item.cantidad_recibida + new.cantidad > v_item.cantidad_solicitada then
    raise exception 'la recepción supera lo solicitado en el ítem %', v_item.descripcion
      using errcode = '23514';
  end if;

  perform set_config('app.en_recepcion', '1', true);
  update public.compra_items
     set cantidad_recibida = cantidad_recibida + new.cantidad
   where id = new.compra_item_id;
  perform set_config('app.en_recepcion', '', true);

  if v_item.insumo_id is not null then
    select compra_id into v_compra_id
      from public.recepciones_compra where id = new.recepcion_id;
    insert into public.movimientos_stock
      (insumo_id, tipo, cantidad, costo_unitario, compra_id, recepcion_id, motivo)
    values
      (v_item.insumo_id, 'entrada', new.cantidad, new.costo_unitario,
       v_compra_id, new.recepcion_id, 'Recepción de compra');
  end if;
  return new;
end;
$$;

create trigger recepcion_items_aplicar
  before insert on public.recepcion_items
  for each row execute function privado.aplicar_recepcion_item();

create or replace function privado.proteger_cantidad_recibida()
returns trigger
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  if new.cantidad_recibida is distinct from old.cantidad_recibida
     and coalesce(current_setting('app.en_recepcion', true), '') <> '1' then
    raise exception 'la cantidad recibida solo cambia por recepciones de compra'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger compra_items_proteger_recibida
  before update on public.compra_items
  for each row execute function privado.proteger_cantidad_recibida();

-- >>> supabase/migrations/20261222000400_liquidacion_cobranza_fondo.sql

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

-- >>> supabase/migrations/20261222000500_trazabilidad_comandos_propuestas.sql

-- Trazabilidad: comandos idempotentes, eventos append-only y propuestas.
-- Idempotencia: id de comando (UUID generado por el cliente) + hash SHA-256
-- del payload. Repetir el mismo comando con el mismo payload devuelve el
-- resultado guardado sin reaplicar; el mismo id con otro payload se rechaza.
-- Concurrencia optimista: revision_esperada contra la revisión de la entidad.

create table public.comandos (
  id uuid primary key,
  actor_perfil_id uuid references public.perfiles(id) on delete set null,
  tipo text not null,
  entidad_tipo text,
  entidad_id uuid,
  payload jsonb not null default '{}'::jsonb,
  payload_hash text not null check (payload_hash ~ '^[0-9a-f]{64}$'),
  revision_esperada integer check (revision_esperada is null or revision_esperada > 0),
  revision_resultante integer check (revision_resultante is null or revision_resultante > 0),
  estado public.estado_comando not null default 'recibido',
  resultado jsonb,
  error_codigo text,
  error_detalle text,
  creado_en timestamptz not null default now(),
  resuelto_en timestamptz
);
create index comandos_actor_idx on public.comandos (actor_perfil_id, creado_en desc);
create index comandos_entidad_idx on public.comandos (entidad_tipo, entidad_id);

create table public.eventos (
  id uuid primary key default gen_random_uuid(),
  entidad_tipo text not null,
  entidad_id uuid not null,
  tipo_evento text not null,
  actor_perfil_id uuid references public.perfiles(id) on delete set null,
  comando_id uuid references public.comandos(id) on delete set null,
  datos jsonb not null default '{}'::jsonb,
  creado_en timestamptz not null default now()
);
create index eventos_entidad_idx on public.eventos (entidad_tipo, entidad_id, creado_en desc);
comment on table public.eventos is
  'Bitácora append-only: sin políticas ni permisos de update/delete para la aplicación.';

create table public.propuestas (
  id uuid primary key default gen_random_uuid(),
  tipo text not null,
  titulo text not null,
  descripcion text not null default '',
  entidad_tipo text,
  entidad_id uuid,
  edificio_id uuid references public.edificios(id) on delete set null,
  payload jsonb not null default '{}'::jsonb,
  estado public.estado_propuesta not null default 'pendiente',
  propuesta_por uuid references public.perfiles(id) on delete set null,
  resuelta_por uuid references public.perfiles(id) on delete set null,
  resuelta_en timestamptz,
  motivo_resolucion text,
  comando_id uuid references public.comandos(id) on delete set null,
  revision integer not null default 1 check (revision > 0),
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  check (estado = 'pendiente' or resuelta_en is not null)
);
create index propuestas_estado_idx on public.propuestas (estado, creado_en desc);

create trigger propuestas_tocar_revision
  before update on public.propuestas
  for each row execute function privado.tocar_revision();

alter table public.movimientos_stock
  add constraint movimientos_stock_comando_fk
  foreign key (comando_id) references public.comandos(id) on delete set null;
alter table public.pagos
  add constraint pagos_comando_fk
  foreign key (comando_id) references public.comandos(id) on delete set null;

-- ---------------------------------------------------------------------------
-- Idempotencia
-- ---------------------------------------------------------------------------
create or replace function privado.hash_payload(p_tipo text, p_payload jsonb)
returns text
language sql
immutable
set search_path = public, privado, pg_temp
as $$
  select encode(sha256(convert_to(p_tipo || ':' || p_payload::text, 'UTF8')), 'hex')
$$;

-- Devuelve {accion: ejecutar|repetir|conflicto, respuesta: {...}}.
create or replace function privado.iniciar_comando(
  p_comando_id uuid,
  p_tipo text,
  p_payload jsonb,
  p_revision_esperada integer default null,
  p_entidad_tipo text default null,
  p_entidad_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_hash text := privado.hash_payload(p_tipo, p_payload);
  v_existente public.comandos%rowtype;
  v_actor uuid;
begin
  if p_comando_id is null then
    raise exception 'falta el id de comando (idempotencia)' using errcode = '23502';
  end if;
  select id into v_actor from public.perfiles where id = auth.uid();

  insert into public.comandos
    (id, actor_perfil_id, tipo, entidad_tipo, entidad_id, payload,
     payload_hash, revision_esperada, estado)
  values
    (p_comando_id, v_actor, p_tipo, p_entidad_tipo, p_entidad_id, p_payload,
     v_hash, p_revision_esperada, 'recibido')
  on conflict (id) do nothing;

  select * into v_existente from public.comandos where id = p_comando_id for update;

  if v_existente.payload_hash <> v_hash or v_existente.tipo <> p_tipo then
    return jsonb_build_object(
      'accion', 'conflicto',
      'respuesta', jsonb_build_object(
        'ok', false, 'comando_id', p_comando_id,
        'error', 'el id de comando ya se usó con otro payload',
        'codigo', 'comando_conflicto'));
  end if;

  if v_existente.estado in ('aplicado', 'rechazado') then
    return jsonb_build_object(
      'accion', 'repetir',
      'respuesta', coalesce(v_existente.resultado,
        jsonb_build_object('ok', v_existente.estado = 'aplicado',
                           'comando_id', p_comando_id,
                           'estado', v_existente.estado)));
  end if;

  return jsonb_build_object('accion', 'ejecutar');
end;
$$;

create or replace function privado.finalizar_comando(
  p_comando_id uuid, p_resultado jsonb, p_revision_resultante integer default null
)
returns void
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
begin
  update public.comandos
     set estado = 'aplicado', resultado = p_resultado,
         revision_resultante = p_revision_resultante, resuelto_en = now()
   where id = p_comando_id;
end;
$$;

create or replace function privado.rechazar_comando(
  p_comando_id uuid, p_resultado jsonb, p_codigo text, p_detalle text
)
returns void
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
begin
  update public.comandos
     set estado = 'rechazado', resultado = p_resultado,
         error_codigo = p_codigo, error_detalle = p_detalle, resuelto_en = now()
   where id = p_comando_id and estado = 'recibido';
end;
$$;

create or replace function privado.verificar_revision(
  p_revision_actual integer, p_revision_esperada integer
)
returns void
language plpgsql
set search_path = public, privado, pg_temp
as $$
begin
  if p_revision_esperada is not null and p_revision_esperada <> p_revision_actual then
    raise exception 'revisión esperada % pero la entidad está en revisión %',
      p_revision_esperada, p_revision_actual using errcode = '40001';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Eventos automáticos de las entidades principales
-- ---------------------------------------------------------------------------
create or replace function privado.registrar_evento()
returns trigger
language plpgsql
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_id uuid := coalesce(
    case when tg_op = 'DELETE' then old.id else new.id end);
  v_actor uuid;
begin
  select id into v_actor from public.perfiles where id = auth.uid();
  insert into public.eventos (entidad_tipo, entidad_id, tipo_evento, actor_perfil_id, datos)
  values (
    tg_table_name,
    v_id,
    lower(tg_op),
    v_actor,
    case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end
  );
  return coalesce(new, old);
end;
$$;

do $$
declare t text;
begin
  foreach t in array array[
    'pedidos', 'ordenes_trabajo', 'compras', 'presupuestos',
    'facturas_proveedor', 'liquidaciones', 'cargos_unidad', 'pagos',
    'propuestas', 'solicitudes_compra', 'gastos_edificio'
  ]
  loop
    execute format(
      'create trigger %I_evento after insert or update or delete on public.%I
         for each row execute function privado.registrar_evento()', t, t);
  end loop;
end;
$$;

-- >>> supabase/migrations/20261222000600_rls_por_rol.sql

-- Row Level Security por rol en todas las tablas expuestas.
-- administración: todo. compras: depósito, compras y proveedores.
-- encargado: pedidos y órdenes (y datos asociados) de su edificio.
-- proveedor: solo sus órdenes, compras, presupuestos y facturas.
-- copropietario/inquilino: solo sus unidades, sus pedidos y sus cargos.
-- Sin rol asignado (perfil inactivo): sin acceso.
-- Las mutaciones transaccionales no tienen permiso directo: van por RPC.

-- ---------------------------------------------------------------------------
-- Ayudantes de autorización (SECURITY DEFINER, search_path explícito)
-- ---------------------------------------------------------------------------
create or replace function privado.rol_actual()
returns public.rol_usuario
language sql
stable
security definer
set search_path = public, privado, pg_temp
as $$
  select rol from public.perfiles where id = auth.uid() and activo
$$;

create or replace function privado.es_administracion()
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$ select coalesce(privado.rol_actual() = 'administracion', false) $$;

create or replace function privado.es_compras_o_admin()
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$ select coalesce(privado.rol_actual() in ('administracion', 'compras'), false) $$;

create or replace function privado.proveedor_actual_id()
returns uuid
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select proveedor_id from public.perfiles
   where id = auth.uid() and activo and rol = 'proveedor'
$$;

create or replace function privado.encargado_de(p_edificio_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select exists (
    select 1 from public.perfiles p
    where p.id = auth.uid() and p.activo and p.rol = 'encargado'
      and (p.edificio_principal_id = p_edificio_id
           or exists (select 1 from public.encargados_edificios ee
                      where ee.perfil_id = p.id and ee.edificio_id = p_edificio_id
                        and ee.activo))
  )
$$;

create or replace function privado.vive_en_unidad(p_unidad_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select p_unidad_id is not null and exists (
    select 1 from public.unidad_ocupantes uo
    join public.perfiles p on p.id = uo.perfil_id
    where uo.unidad_id = p_unidad_id and uo.perfil_id = auth.uid()
      and uo.activo and uo.hasta is null and p.activo
      and p.rol in ('copropietario', 'inquilino')
  )
$$;

create or replace function privado.puede_ver_edificio(p_edificio_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select privado.es_compras_o_admin()
      or privado.encargado_de(p_edificio_id)
      or exists (
           select 1 from public.unidad_ocupantes uo
           join public.unidades u on u.id = uo.unidad_id
           where u.edificio_id = p_edificio_id and uo.perfil_id = auth.uid()
             and uo.activo and uo.hasta is null)
      or exists (
           select 1 from public.ordenes_trabajo o
           where o.edificio_id = p_edificio_id
             and o.proveedor_id = privado.proveedor_actual_id())
$$;


create or replace function privado.ocupante_de_edificio(p_edificio_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select exists (
    select 1 from public.unidad_ocupantes uo
    join public.unidades u on u.id = uo.unidad_id
    where u.edificio_id = p_edificio_id and uo.perfil_id = auth.uid()
      and uo.activo and uo.hasta is null)
$$;

create or replace function privado.puede_ver_unidad(p_unidad_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select privado.es_administracion()
      or privado.vive_en_unidad(p_unidad_id)
      or exists (
           select 1 from public.unidades u
           where u.id = p_unidad_id and privado.encargado_de(u.edificio_id))
      or exists (
           select 1 from public.ordenes_trabajo o
           where o.unidad_id = p_unidad_id
             and o.proveedor_id = privado.proveedor_actual_id())
$$;

create or replace function privado.puede_ver_orden(p_orden_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select exists (
    select 1 from public.ordenes_trabajo o
    where o.id = p_orden_id
      and (privado.es_administracion()
           or privado.encargado_de(o.edificio_id)
           or o.proveedor_id = privado.proveedor_actual_id()
           or privado.vive_en_unidad(o.unidad_id))
  )
$$;

create or replace function privado.puede_ver_compra(p_compra_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select exists (
    select 1 from public.compras c
    where c.id = p_compra_id
      and (privado.es_compras_o_admin()
           or c.proveedor_id = privado.proveedor_actual_id())
  )
$$;

create or replace function privado.puede_ver_liquidacion(p_liquidacion_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select exists (
    select 1 from public.liquidaciones l
    where l.id = p_liquidacion_id
      and (privado.es_administracion()
           or privado.encargado_de(l.edificio_id)
           or exists (
                select 1 from public.unidad_ocupantes uo
                join public.unidades u on u.id = uo.unidad_id
                where u.edificio_id = l.edificio_id
                  and uo.perfil_id = auth.uid() and uo.activo and uo.hasta is null))
  )
$$;

create or replace function privado.puede_ver_pago(p_pago_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select exists (
    select 1 from public.pagos pg
    join public.unidades u on u.id = pg.unidad_id
    where pg.id = p_pago_id
      and (privado.es_administracion()
           or privado.encargado_de(u.edificio_id)
           or privado.vive_en_unidad(pg.unidad_id)
           or pg.pagador_perfil_id = auth.uid())
  )
$$;

create or replace function privado.puede_ver_proveedor(p_proveedor_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select privado.es_compras_o_admin()
      or p_proveedor_id = privado.proveedor_actual_id()
      or exists (
           select 1 from public.ordenes_trabajo o
           where o.proveedor_id = p_proveedor_id
             and privado.encargado_de(o.edificio_id))
$$;

create or replace function privado.puede_ver_evento(p_entidad_tipo text, p_entidad_id uuid)
returns boolean
language sql stable security definer
set search_path = public, privado, pg_temp
as $$
  select case p_entidad_tipo
    when 'pedidos' then exists (
      select 1 from public.pedidos x where x.id = p_entidad_id
        and (privado.es_administracion() or privado.encargado_de(x.edificio_id)
             or privado.vive_en_unidad(x.unidad_id)
             or x.solicitante_perfil_id = auth.uid()))
    when 'ordenes_trabajo' then privado.puede_ver_orden(p_entidad_id)
    when 'compras' then privado.puede_ver_compra(p_entidad_id)
    when 'presupuestos' then exists (
      select 1 from public.presupuestos x where x.id = p_entidad_id
        and (privado.es_compras_o_admin()
             or x.proveedor_id = privado.proveedor_actual_id()))
    when 'facturas_proveedor' then exists (
      select 1 from public.facturas_proveedor x where x.id = p_entidad_id
        and (privado.es_compras_o_admin()
             or x.proveedor_id = privado.proveedor_actual_id()))
    when 'liquidaciones' then privado.puede_ver_liquidacion(p_entidad_id)
    when 'cargos_unidad' then exists (
      select 1 from public.cargos_unidad x
      join public.unidades u on u.id = x.unidad_id
      where x.id = p_entidad_id
        and (privado.es_administracion() or privado.encargado_de(u.edificio_id)
             or privado.vive_en_unidad(x.unidad_id)))
    when 'pagos' then privado.puede_ver_pago(p_entidad_id)
    when 'propuestas' then exists (
      select 1 from public.propuestas x where x.id = p_entidad_id
        and (privado.es_administracion() or x.propuesta_por = auth.uid()))
    when 'solicitudes_compra' then exists (
      select 1 from public.solicitudes_compra x where x.id = p_entidad_id
        and (privado.es_compras_o_admin() or privado.encargado_de(x.edificio_id)))
    when 'gastos_edificio' then exists (
      select 1 from public.gastos_edificio x where x.id = p_entidad_id
        and (privado.es_administracion() or privado.encargado_de(x.edificio_id)
             or privado.ocupante_de_edificio(x.edificio_id)))
    else privado.es_administracion()
  end
$$;

-- ---------------------------------------------------------------------------
-- Activar RLS en todas las tablas
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'edificios','proveedores','perfiles','unidades','unidad_ocupantes',
    'encargados_edificios','preventivas','pedidos','ordenes_trabajo',
    'insumos','orden_materiales','solicitudes_compra','movimientos_stock',
    'compras','compra_items','presupuestos','recepciones_compra',
    'recepcion_items','facturas_proveedor','gastos_edificio','liquidaciones',
    'liquidacion_items','liquidacion_coeficientes','cargos_unidad','pagos',
    'pago_aplicaciones','fondo_reserva_movimientos','cierres_liquidacion',
    'comandos','eventos','propuestas'
  ]
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- Políticas de lectura por rol
-- ---------------------------------------------------------------------------
create policy edificios_select on public.edificios for select to authenticated
  using (privado.puede_ver_edificio(id));
create policy proveedores_select on public.proveedores for select to authenticated
  using (privado.puede_ver_proveedor(id));
create policy perfiles_select on public.perfiles for select to authenticated
  using (id = auth.uid() or privado.es_administracion());
create policy unidades_select on public.unidades for select to authenticated
  using (privado.puede_ver_unidad(id));
create policy unidad_ocupantes_select on public.unidad_ocupantes for select to authenticated
  using (privado.es_administracion() or perfil_id = auth.uid()
         or privado.vive_en_unidad(unidad_id)
         or exists (select 1 from public.unidades u
                    where u.id = unidad_id and privado.encargado_de(u.edificio_id)));
create policy encargados_edificios_select on public.encargados_edificios for select to authenticated
  using (privado.es_administracion() or perfil_id = auth.uid());
create policy preventivas_select on public.preventivas for select to authenticated
  using (privado.es_administracion() or privado.encargado_de(edificio_id)
         or proveedor_id = privado.proveedor_actual_id());
create policy pedidos_select on public.pedidos for select to authenticated
  using (privado.es_administracion() or privado.encargado_de(edificio_id)
         or privado.vive_en_unidad(unidad_id)
         or solicitante_perfil_id = auth.uid());
create policy ordenes_select on public.ordenes_trabajo for select to authenticated
  using (privado.puede_ver_orden(id));
create policy insumos_select on public.insumos for select to authenticated
  using (privado.es_compras_o_admin()
         or privado.rol_actual() = 'encargado');
create policy orden_materiales_select on public.orden_materiales for select to authenticated
  using (privado.puede_ver_orden(orden_id)
         or privado.es_compras_o_admin());
create policy solicitudes_compra_select on public.solicitudes_compra for select to authenticated
  using (privado.es_compras_o_admin() or privado.encargado_de(edificio_id));
create policy movimientos_stock_select on public.movimientos_stock for select to authenticated
  using (privado.es_compras_o_admin()
         or (orden_id is not null and privado.puede_ver_orden(orden_id)
             and privado.rol_actual() = 'encargado'));
create policy compras_select on public.compras for select to authenticated
  using (privado.puede_ver_compra(id));
create policy compra_items_select on public.compra_items for select to authenticated
  using (privado.puede_ver_compra(compra_id));
create policy presupuestos_select on public.presupuestos for select to authenticated
  using (privado.es_compras_o_admin()
         or proveedor_id = privado.proveedor_actual_id());
create policy recepciones_select on public.recepciones_compra for select to authenticated
  using (privado.puede_ver_compra(compra_id));
create policy recepcion_items_select on public.recepcion_items for select to authenticated
  using (exists (select 1 from public.recepciones_compra r
                 where r.id = recepcion_id and privado.puede_ver_compra(r.compra_id)));
create policy facturas_select on public.facturas_proveedor for select to authenticated
  using (privado.es_compras_o_admin()
         or proveedor_id = privado.proveedor_actual_id());
create policy gastos_edificio_select on public.gastos_edificio for select to authenticated
  using (privado.es_administracion() or privado.encargado_de(edificio_id)
         or privado.ocupante_de_edificio(edificio_id));
create policy liquidaciones_select on public.liquidaciones for select to authenticated
  using (privado.puede_ver_liquidacion(id));
create policy liquidacion_items_select on public.liquidacion_items for select to authenticated
  using (privado.puede_ver_liquidacion(liquidacion_id));
create policy liquidacion_coeficientes_select on public.liquidacion_coeficientes
  for select to authenticated
  using (privado.es_administracion() or privado.vive_en_unidad(unidad_id)
         or exists (select 1 from public.liquidaciones l
                    where l.id = liquidacion_id and privado.encargado_de(l.edificio_id)));
create policy cargos_select on public.cargos_unidad for select to authenticated
  using (privado.es_administracion() or privado.vive_en_unidad(unidad_id)
         or exists (select 1 from public.unidades u
                    where u.id = unidad_id and privado.encargado_de(u.edificio_id)));
create policy pagos_select on public.pagos for select to authenticated
  using (privado.puede_ver_pago(id));
create policy pago_aplicaciones_select on public.pago_aplicaciones for select to authenticated
  using (privado.puede_ver_pago(pago_id));
create policy fondo_movimientos_select on public.fondo_reserva_movimientos
  for select to authenticated
  using (privado.es_administracion() or privado.encargado_de(edificio_id)
         or privado.ocupante_de_edificio(edificio_id));
create policy cierres_select on public.cierres_liquidacion for select to authenticated
  using (privado.puede_ver_liquidacion(liquidacion_id));
create policy comandos_select on public.comandos for select to authenticated
  using (privado.es_administracion() or actor_perfil_id = auth.uid());
create policy eventos_select on public.eventos for select to authenticated
  using (privado.es_administracion() or actor_perfil_id = auth.uid()
         or privado.puede_ver_evento(entidad_tipo, entidad_id));
create policy propuestas_select on public.propuestas for select to authenticated
  using (privado.es_administracion() or propuesta_por = auth.uid()
         or (privado.rol_actual() = 'compras' and tipo in ('compra', 'deposito'))
         or privado.encargado_de(edificio_id));

-- ---------------------------------------------------------------------------
-- Escritura directa solo en catálogos; el resto va por RPC transaccional.
-- ---------------------------------------------------------------------------
create policy edificios_write on public.edificios for all to authenticated
  using (privado.es_administracion()) with check (privado.es_administracion());
create policy unidades_write on public.unidades for all to authenticated
  using (privado.es_administracion()) with check (privado.es_administracion());
create policy perfiles_update on public.perfiles for update to authenticated
  using (privado.es_administracion()) with check (privado.es_administracion());
create policy unidad_ocupantes_write on public.unidad_ocupantes for all to authenticated
  using (privado.es_administracion()
         or exists (select 1 from public.unidades u
                    where u.id = unidad_id and privado.encargado_de(u.edificio_id)))
  with check (privado.es_administracion()
         or exists (select 1 from public.unidades u
                    where u.id = unidad_id and privado.encargado_de(u.edificio_id)));
create policy encargados_edificios_write on public.encargados_edificios for all to authenticated
  using (privado.es_administracion()) with check (privado.es_administracion());
create policy proveedores_write on public.proveedores for all to authenticated
  using (privado.es_compras_o_admin()) with check (privado.es_compras_o_admin());
create policy insumos_write on public.insumos for all to authenticated
  using (privado.es_compras_o_admin()) with check (privado.es_compras_o_admin());
create policy preventivas_write on public.preventivas for all to authenticated
  using (privado.es_administracion() or privado.encargado_de(edificio_id))
  with check (privado.es_administracion() or privado.encargado_de(edificio_id));
create policy propuestas_insert on public.propuestas for insert to authenticated
  with check (propuesta_por = auth.uid() and privado.rol_actual() is not null);
create policy propuestas_update on public.propuestas for update to authenticated
  using (privado.es_administracion()
         or (privado.rol_actual() = 'compras' and tipo in ('compra', 'deposito')))
  with check (privado.es_administracion()
         or (privado.rol_actual() = 'compras' and tipo in ('compra', 'deposito')));

-- ---------------------------------------------------------------------------
-- Permisos: nada para anon; lectura autenticada con RLS; escritura acotada.
-- ---------------------------------------------------------------------------
revoke all on all tables in schema public from public, anon;
grant select on all tables in schema public to authenticated;
grant insert, update, delete on
  public.edificios, public.unidades, public.unidad_ocupantes,
  public.encargados_edificios, public.proveedores, public.insumos,
  public.preventivas
  to authenticated;
grant update on public.perfiles to authenticated;
grant insert, update on public.propuestas to authenticated;
grant usage, select on all sequences in schema public to authenticated;

revoke all on schema privado from public, anon;
grant usage on schema privado to authenticated;
grant execute on function
  privado.rol_actual(), privado.es_administracion(),
  privado.es_compras_o_admin(), privado.proveedor_actual_id(),
  privado.encargado_de(uuid), privado.vive_en_unidad(uuid),
  privado.puede_ver_edificio(uuid), privado.puede_ver_unidad(uuid),
  privado.puede_ver_orden(uuid), privado.puede_ver_compra(uuid),
  privado.puede_ver_liquidacion(uuid), privado.puede_ver_pago(uuid),
  privado.puede_ver_proveedor(uuid), privado.puede_ver_evento(text, uuid),
  privado.ocupante_de_edificio(uuid)
  to authenticated;

-- >>> supabase/migrations/20261222000700_rpc_operaciones_compras.sql

-- RPC transaccionales de pedidos, órdenes, depósito y compras.
-- Todas: SECURITY DEFINER con search_path explícito, validación de rol,
-- comando idempotente (id + hash de payload) y revisión esperada cuando
-- modifican una entidad existente. Devuelven jsonb {ok, ...}; un rechazo
-- queda registrado en comandos con estado 'rechazado'. Sin service_role.

create or replace function privado.exigir_rol(p_roles public.rol_usuario[])
returns public.rol_usuario
language plpgsql
stable
security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_rol public.rol_usuario := privado.rol_actual();
begin
  if v_rol is null then
    raise exception 'usuario sin rol activo: administración debe activar el perfil'
      using errcode = '42501';
  end if;
  if not (v_rol = any (p_roles)) then
    raise exception 'el rol % no puede ejecutar esta operación', v_rol
      using errcode = '42501';
  end if;
  return v_rol;
end;
$$;

-- ---------------------------------------------------------------------------
create or replace function public.asignar_rol_usuario(
  p_comando_id uuid, p_perfil_id uuid, p_rol public.rol_usuario,
  p_edificio_principal_id uuid default null, p_proveedor_id uuid default null,
  p_activo boolean default true, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('perfil_id', p_perfil_id, 'rol', p_rol,
    'edificio_principal_id', p_edificio_principal_id, 'proveedor_id', p_proveedor_id,
    'activo', p_activo, 'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_perfil public.perfiles%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'asignar_rol_usuario',
    v_payload, p_revision_esperada, 'perfiles', p_perfil_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion']::public.rol_usuario[]);
    select * into v_perfil from public.perfiles where id = p_perfil_id for update;
    if not found then raise exception 'perfil inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_perfil.revision, p_revision_esperada);
    if p_rol = 'proveedor' and p_proveedor_id is null then
      raise exception 'un proveedor necesita proveedor_id' using errcode = '23514';
    end if;
    if p_rol = 'encargado' and p_edificio_principal_id is null then
      raise exception 'un encargado necesita edificio_principal_id' using errcode = '23514';
    end if;
    update public.perfiles
       set rol = p_rol, activo = p_activo,
           edificio_principal_id = p_edificio_principal_id,
           proveedor_id = p_proveedor_id
     where id = p_perfil_id
     returning * into v_perfil;
    if p_rol = 'encargado' then
      insert into public.encargados_edificios (perfil_id, edificio_id)
      values (p_perfil_id, p_edificio_principal_id)
      on conflict (perfil_id, edificio_id) do update set activo = true;
    end if;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'perfil_id', v_perfil.id, 'rol', v_perfil.rol, 'activo', v_perfil.activo,
      'revision', v_perfil.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_perfil.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- ---------------------------------------------------------------------------
create or replace function public.crear_pedido(
  p_comando_id uuid, p_edificio_id uuid, p_unidad_id uuid, p_titulo text,
  p_descripcion text default '', p_categoria text default 'general',
  p_prioridad public.prioridad default 'Media', p_fecha_limite date default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('edificio_id', p_edificio_id,
    'unidad_id', p_unidad_id, 'titulo', p_titulo, 'descripcion', p_descripcion,
    'categoria', p_categoria, 'prioridad', p_prioridad, 'fecha_limite', p_fecha_limite);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_pedido public.pedidos%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'crear_pedido', v_payload,
    null, 'pedidos', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(
      array['administracion','encargado','copropietario','inquilino']::public.rol_usuario[]);
    if v_rol = 'encargado' and not privado.encargado_de(p_edificio_id) then
      raise exception 'el encargado solo crea pedidos de su edificio' using errcode = '42501';
    end if;
    if v_rol in ('copropietario', 'inquilino')
       and not privado.vive_en_unidad(p_unidad_id) then
      raise exception 'solo se pueden crear pedidos de la propia unidad' using errcode = '42501';
    end if;
    insert into public.pedidos (edificio_id, unidad_id, solicitante_perfil_id,
      titulo, descripcion, categoria, prioridad, fecha_limite)
    values (p_edificio_id, p_unidad_id, auth.uid(), p_titulo, p_descripcion,
      p_categoria, p_prioridad, p_fecha_limite)
    returning * into v_pedido;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'pedido_id', v_pedido.id, 'numero', v_pedido.numero,
      'estado', v_pedido.estado, 'revision', v_pedido.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_pedido.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.cambiar_estado_pedido(
  p_comando_id uuid, p_pedido_id uuid, p_estado public.estado_pedido,
  p_motivo_rechazo text default null, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('pedido_id', p_pedido_id, 'estado', p_estado,
    'motivo_rechazo', p_motivo_rechazo, 'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_pedido public.pedidos%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'cambiar_estado_pedido',
    v_payload, p_revision_esperada, 'pedidos', p_pedido_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(
      array['administracion','encargado','copropietario','inquilino']::public.rol_usuario[]);
    select * into v_pedido from public.pedidos where id = p_pedido_id for update;
    if not found then raise exception 'pedido inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_pedido.revision, p_revision_esperada);
    if v_rol = 'encargado' and not privado.encargado_de(v_pedido.edificio_id) then
      raise exception 'pedido de otro edificio' using errcode = '42501';
    end if;
    if v_rol in ('copropietario', 'inquilino')
       and not (v_pedido.solicitante_perfil_id = auth.uid()
                and p_estado = 'Cancelado' and v_pedido.estado = 'Nuevo') then
      raise exception 'solo se puede cancelar el propio pedido nuevo' using errcode = '42501';
    end if;
    if p_estado = 'Convertido en orden' then
      raise exception 'usar convertir_pedido_en_orden' using errcode = '23514';
    end if;
    update public.pedidos
       set estado = p_estado,
           motivo_rechazo = case when p_estado = 'Rechazado'
                                 then p_motivo_rechazo else motivo_rechazo end
     where id = p_pedido_id returning * into v_pedido;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'pedido_id', v_pedido.id, 'estado', v_pedido.estado, 'revision', v_pedido.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_pedido.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.convertir_pedido_en_orden(
  p_comando_id uuid, p_pedido_id uuid, p_proveedor_id uuid default null,
  p_monto_presupuesto_aprobado numeric default null,
  p_fecha_programada date default null, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('pedido_id', p_pedido_id,
    'proveedor_id', p_proveedor_id,
    'monto_presupuesto_aprobado', p_monto_presupuesto_aprobado,
    'fecha_programada', p_fecha_programada, 'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_pedido public.pedidos%rowtype; v_orden public.ordenes_trabajo%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'convertir_pedido_en_orden',
    v_payload, p_revision_esperada, 'pedidos', p_pedido_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(array['administracion','encargado']::public.rol_usuario[]);
    select * into v_pedido from public.pedidos where id = p_pedido_id for update;
    if not found then raise exception 'pedido inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_pedido.revision, p_revision_esperada);
    if v_rol = 'encargado' and not privado.encargado_de(v_pedido.edificio_id) then
      raise exception 'pedido de otro edificio' using errcode = '42501';
    end if;
    if v_pedido.estado in ('Convertido en orden', 'Rechazado', 'Cancelado') then
      raise exception 'el pedido está en estado % y no se convierte', v_pedido.estado
        using errcode = '23514';
    end if;
    insert into public.ordenes_trabajo (pedido_id, edificio_id, unidad_id,
      proveedor_id, encargado_perfil_id, titulo, descripcion, categoria,
      prioridad, estado, fecha_programada, monto_presupuesto_aprobado)
    values (v_pedido.id, v_pedido.edificio_id, v_pedido.unidad_id, p_proveedor_id,
      case when v_rol = 'encargado' then auth.uid() end,
      v_pedido.titulo, v_pedido.descripcion, v_pedido.categoria, v_pedido.prioridad,
      case when p_proveedor_id is null then 'Pendiente' else 'Asignada' end,
      p_fecha_programada, p_monto_presupuesto_aprobado)
    returning * into v_orden;
    update public.pedidos set estado = 'Convertido en orden', orden_id = v_orden.id
     where id = p_pedido_id;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'pedido_id', p_pedido_id, 'orden_id', v_orden.id, 'numero', v_orden.numero,
      'estado', v_orden.estado, 'revision', v_orden.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_orden.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.asignar_proveedor_orden(
  p_comando_id uuid, p_orden_id uuid, p_proveedor_id uuid,
  p_monto_presupuesto_aprobado numeric default null,
  p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('orden_id', p_orden_id,
    'proveedor_id', p_proveedor_id,
    'monto_presupuesto_aprobado', p_monto_presupuesto_aprobado,
    'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_orden public.ordenes_trabajo%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'asignar_proveedor_orden',
    v_payload, p_revision_esperada, 'ordenes_trabajo', p_orden_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(array['administracion','encargado']::public.rol_usuario[]);
    select * into v_orden from public.ordenes_trabajo where id = p_orden_id for update;
    if not found then raise exception 'orden inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_orden.revision, p_revision_esperada);
    if v_rol = 'encargado' and not privado.encargado_de(v_orden.edificio_id) then
      raise exception 'orden de otro edificio' using errcode = '42501';
    end if;
    if v_orden.estado in ('Cerrada', 'Cancelada') then
      raise exception 'la orden está %', v_orden.estado using errcode = '23514';
    end if;
    update public.ordenes_trabajo
       set proveedor_id = p_proveedor_id,
           monto_presupuesto_aprobado =
             coalesce(p_monto_presupuesto_aprobado, monto_presupuesto_aprobado),
           estado = case when estado = 'Pendiente'
                         then 'Asignada'::public.estado_orden else estado end
     where id = p_orden_id returning * into v_orden;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'orden_id', v_orden.id, 'estado', v_orden.estado, 'revision', v_orden.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_orden.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.cambiar_estado_orden(
  p_comando_id uuid, p_orden_id uuid, p_estado public.estado_orden,
  p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('orden_id', p_orden_id, 'estado', p_estado,
    'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_orden public.ordenes_trabajo%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'cambiar_estado_orden',
    v_payload, p_revision_esperada, 'ordenes_trabajo', p_orden_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(
      array['administracion','encargado','proveedor']::public.rol_usuario[]);
    select * into v_orden from public.ordenes_trabajo where id = p_orden_id for update;
    if not found then raise exception 'orden inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_orden.revision, p_revision_esperada);
    if v_rol = 'encargado' and not privado.encargado_de(v_orden.edificio_id) then
      raise exception 'orden de otro edificio' using errcode = '42501';
    end if;
    if v_rol = 'proveedor' then
      if v_orden.proveedor_id is distinct from privado.proveedor_actual_id() then
        raise exception 'orden de otro proveedor' using errcode = '42501';
      end if;
      if p_estado not in ('En curso', 'Esperando conformidad') then
        raise exception 'el proveedor solo pasa la orden a En curso o Esperando conformidad'
          using errcode = '42501';
      end if;
    end if;
    if v_orden.estado in ('Cerrada', 'Cancelada') then
      raise exception 'la orden está % y no cambia de estado', v_orden.estado
        using errcode = '23514';
    end if;
    if p_estado = 'Cerrada' then
      raise exception 'usar cerrar_orden (exige conformidad del encargado)'
        using errcode = '23514';
    end if;
    update public.ordenes_trabajo
       set estado = p_estado,
           fecha_inicio = case when p_estado = 'En curso'
                               then coalesce(fecha_inicio, current_date)
                               else fecha_inicio end,
           fecha_fin = case when p_estado = 'Esperando conformidad'
                            then coalesce(fecha_fin, current_date) else fecha_fin end,
           conformidad_encargado = case when p_estado = 'En curso'
                                        then false else conformidad_encargado end
     where id = p_orden_id returning * into v_orden;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'orden_id', v_orden.id, 'estado', v_orden.estado, 'revision', v_orden.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_orden.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Conformidad: solo el encargado del edificio. Ni administración la reemplaza.
create or replace function public.dar_conformidad_orden(
  p_comando_id uuid, p_orden_id uuid, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('orden_id', p_orden_id,
    'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb;
  v_orden public.ordenes_trabajo%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'dar_conformidad_orden',
    v_payload, p_revision_esperada, 'ordenes_trabajo', p_orden_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['encargado']::public.rol_usuario[]);
    select * into v_orden from public.ordenes_trabajo where id = p_orden_id for update;
    if not found then raise exception 'orden inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_orden.revision, p_revision_esperada);
    if not privado.encargado_de(v_orden.edificio_id) then
      raise exception 'solo el encargado del edificio da conformidad' using errcode = '42501';
    end if;
    if v_orden.estado not in ('En curso', 'Esperando conformidad') then
      raise exception 'la orden está % y no admite conformidad', v_orden.estado
        using errcode = '23514';
    end if;
    update public.ordenes_trabajo
       set conformidad_encargado = true, conformidad_por = auth.uid(),
           conformidad_en = now(), encargado_perfil_id = auth.uid(),
           estado = 'Esperando conformidad',
           fecha_fin = coalesce(fecha_fin, current_date)
     where id = p_orden_id returning * into v_orden;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'orden_id', v_orden.id, 'conformidad_encargado', true,
      'estado', v_orden.estado, 'revision', v_orden.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_orden.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.cerrar_orden(
  p_comando_id uuid, p_orden_id uuid, p_costo_mano_obra numeric default null,
  p_fecha_fin date default null, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('orden_id', p_orden_id,
    'costo_mano_obra', p_costo_mano_obra, 'fecha_fin', p_fecha_fin,
    'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_orden public.ordenes_trabajo%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'cerrar_orden',
    v_payload, p_revision_esperada, 'ordenes_trabajo', p_orden_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(
      array['administracion','encargado','proveedor']::public.rol_usuario[]);
    select * into v_orden from public.ordenes_trabajo where id = p_orden_id for update;
    if not found then raise exception 'orden inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_orden.revision, p_revision_esperada);
    if v_rol = 'encargado' and not privado.encargado_de(v_orden.edificio_id) then
      raise exception 'orden de otro edificio' using errcode = '42501';
    end if;
    if v_rol = 'proveedor'
       and v_orden.proveedor_id is distinct from privado.proveedor_actual_id() then
      raise exception 'orden de otro proveedor' using errcode = '42501';
    end if;
    if not v_orden.conformidad_encargado then
      raise exception 'cierre solo con conformidad del encargado' using errcode = '23514';
    end if;
    if v_orden.estado in ('Cerrada', 'Cancelada') then
      raise exception 'la orden ya está %', v_orden.estado using errcode = '23514';
    end if;
    update public.ordenes_trabajo
       set estado = 'Cerrada',
           costo_mano_obra = coalesce(p_costo_mano_obra, costo_mano_obra),
           fecha_fin = coalesce(p_fecha_fin, fecha_fin, current_date),
           mes_liquidacion = public.periodo_de_fecha(
             coalesce(p_fecha_fin, fecha_fin, current_date))
     where id = p_orden_id returning * into v_orden;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'orden_id', v_orden.id, 'estado', v_orden.estado,
      'costo_total', v_orden.costo_total, 'mes_liquidacion', v_orden.mes_liquidacion,
      'revision', v_orden.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_orden.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- ---------------------------------------------------------------------------
-- Depósito
-- ---------------------------------------------------------------------------
create or replace function public.registrar_entrada_stock(
  p_comando_id uuid, p_insumo_id uuid, p_cantidad numeric,
  p_costo_unitario numeric, p_motivo text default 'Entrada a depósito'
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('insumo_id', p_insumo_id,
    'cantidad', p_cantidad, 'costo_unitario', p_costo_unitario, 'motivo', p_motivo);
  v_inicio jsonb; v_resultado jsonb;
  v_mov public.movimientos_stock%rowtype; v_insumo public.insumos%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'registrar_entrada_stock',
    v_payload, null, 'insumos', p_insumo_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion','compras']::public.rol_usuario[]);
    if p_cantidad <= 0 then
      raise exception 'la cantidad debe ser positiva' using errcode = '23514';
    end if;
    insert into public.movimientos_stock
      (insumo_id, tipo, cantidad, costo_unitario, motivo, creado_por, comando_id)
    values (p_insumo_id, 'entrada', p_cantidad, p_costo_unitario, p_motivo,
      auth.uid(), p_comando_id)
    returning * into v_mov;
    select * into v_insumo from public.insumos where id = p_insumo_id;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'movimiento_id', v_mov.id, 'stock_actual', v_insumo.stock_actual,
      'costo_promedio', v_insumo.costo_promedio);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_insumo.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Salida atada a orden. Si falta stock, entrega lo disponible, genera (o
-- suma a) la solicitud de compra y deja la orden en Esperando material.
create or replace function public.registrar_salida_stock(
  p_comando_id uuid, p_orden_id uuid, p_insumo_id uuid, p_cantidad numeric,
  p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('orden_id', p_orden_id,
    'insumo_id', p_insumo_id, 'cantidad', p_cantidad,
    'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_orden public.ordenes_trabajo%rowtype; v_insumo public.insumos%rowtype;
  v_entregada numeric(14,3); v_faltante numeric(14,3);
  v_solicitud_id uuid; v_costo numeric(14,2);
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'registrar_salida_stock',
    v_payload, p_revision_esperada, 'ordenes_trabajo', p_orden_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(
      array['administracion','compras','encargado']::public.rol_usuario[]);
    if p_cantidad <= 0 then
      raise exception 'la cantidad debe ser positiva' using errcode = '23514';
    end if;
    select * into v_orden from public.ordenes_trabajo where id = p_orden_id for update;
    if not found then raise exception 'orden inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_orden.revision, p_revision_esperada);
    if v_rol = 'encargado' and not privado.encargado_de(v_orden.edificio_id) then
      raise exception 'orden de otro edificio' using errcode = '42501';
    end if;
    if v_orden.estado in ('Cerrada', 'Cancelada') then
      raise exception 'no se entrega material a una orden %', v_orden.estado
        using errcode = '23514';
    end if;
    select * into v_insumo from public.insumos where id = p_insumo_id for update;
    if not found then raise exception 'insumo inexistente' using errcode = '23503'; end if;

    v_entregada := least(v_insumo.stock_actual, p_cantidad);
    v_faltante := p_cantidad - v_entregada;
    v_costo := round(v_entregada * v_insumo.costo_promedio, 2);

    if v_entregada > 0 then
      insert into public.movimientos_stock
        (insumo_id, tipo, cantidad, costo_unitario, orden_id, motivo,
         creado_por, comando_id)
      values (p_insumo_id, 'salida', v_entregada, v_insumo.costo_promedio,
        p_orden_id, 'Salida a orden de trabajo', auth.uid(), p_comando_id);
    end if;

    insert into public.orden_materiales
      (orden_id, insumo_id, cantidad_requerida, cantidad_entregada,
       costo_unitario_snapshot)
    values (p_orden_id, p_insumo_id, p_cantidad, v_entregada, v_insumo.costo_promedio)
    on conflict (orden_id, insumo_id) do update
      set cantidad_requerida = public.orden_materiales.cantidad_requerida + excluded.cantidad_requerida,
          cantidad_entregada = public.orden_materiales.cantidad_entregada + excluded.cantidad_entregada,
          costo_unitario_snapshot = excluded.costo_unitario_snapshot;

    if v_faltante > 0 then
      select id into v_solicitud_id from public.solicitudes_compra
       where orden_id = p_orden_id and insumo_id = p_insumo_id
         and estado in ('Pendiente', 'En compra') for update;
      if v_solicitud_id is null then
        insert into public.solicitudes_compra
          (orden_id, insumo_id, edificio_id, cantidad_faltante, motivo, solicitada_por)
        values (p_orden_id, p_insumo_id, v_orden.edificio_id, v_faltante,
          'Faltante de depósito para la orden', auth.uid())
        returning id into v_solicitud_id;
      else
        update public.solicitudes_compra
           set cantidad_faltante = cantidad_faltante + v_faltante
         where id = v_solicitud_id;
      end if;
    end if;

    update public.ordenes_trabajo
       set costo_materiales = costo_materiales + v_costo,
           estado = case
             when v_faltante > 0 then 'Esperando material'::public.estado_orden
             when estado = 'Esperando material' then 'En curso'::public.estado_orden
             else estado end
     where id = p_orden_id returning * into v_orden;
    select * into v_insumo from public.insumos where id = p_insumo_id;

    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'orden_id', p_orden_id, 'insumo_id', p_insumo_id,
      'cantidad_entregada', v_entregada, 'cantidad_faltante', v_faltante,
      'solicitud_compra_id', v_solicitud_id, 'estado_orden', v_orden.estado,
      'stock_actual', v_insumo.stock_actual, 'revision', v_orden.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_orden.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- ---------------------------------------------------------------------------
-- Compras
-- ---------------------------------------------------------------------------
create or replace function public.crear_compra(
  p_comando_id uuid, p_descripcion text, p_items jsonb,
  p_edificio_id uuid default null, p_orden_id uuid default null,
  p_solicitud_id uuid default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('descripcion', p_descripcion,
    'items', p_items, 'edificio_id', p_edificio_id, 'orden_id', p_orden_id,
    'solicitud_id', p_solicitud_id);
  v_inicio jsonb; v_resultado jsonb;
  v_compra public.compras%rowtype; v_item jsonb; v_estimado numeric(14,2) := 0;
  v_solicitud public.solicitudes_compra%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'crear_compra', v_payload,
    null, 'compras', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion','compras']::public.rol_usuario[]);
    if p_items is null or jsonb_typeof(p_items) <> 'array'
       or jsonb_array_length(p_items) = 0 then
      raise exception 'la compra necesita al menos un ítem' using errcode = '23514';
    end if;
    if p_solicitud_id is not null then
      select * into v_solicitud from public.solicitudes_compra
       where id = p_solicitud_id for update;
      if not found then raise exception 'solicitud inexistente' using errcode = '23503'; end if;
      p_orden_id := coalesce(p_orden_id, v_solicitud.orden_id);
      p_edificio_id := coalesce(p_edificio_id, v_solicitud.edificio_id);
    end if;
    select coalesce(sum((i ->> 'cantidad')::numeric
                        * coalesce((i ->> 'precio_unitario')::numeric, 0)), 0)
      into v_estimado from jsonb_array_elements(p_items) as i;
    insert into public.compras (edificio_id, solicitud_id, orden_id, descripcion,
      estado, monto_estimado, creada_por)
    values (p_edificio_id, p_solicitud_id, p_orden_id, p_descripcion,
      'Solicitud', round(v_estimado, 2), auth.uid())
    returning * into v_compra;
    for v_item in select * from jsonb_array_elements(p_items) loop
      insert into public.compra_items (compra_id, insumo_id, descripcion,
        cantidad_solicitada, precio_unitario_aprobado)
      values (v_compra.id, nullif(v_item ->> 'insumo_id', '')::uuid,
        coalesce(v_item ->> 'descripcion', 'Ítem'),
        (v_item ->> 'cantidad')::numeric,
        coalesce((v_item ->> 'precio_unitario')::numeric, 0));
    end loop;
    if p_solicitud_id is not null then
      update public.solicitudes_compra
         set estado = 'En compra', compra_id = v_compra.id
       where id = p_solicitud_id;
    end if;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'compra_id', v_compra.id, 'numero', v_compra.numero,
      'estado', v_compra.estado, 'monto_estimado', v_compra.monto_estimado,
      'revision', v_compra.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_compra.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.registrar_presupuesto(
  p_comando_id uuid, p_compra_id uuid, p_proveedor_id uuid, p_numero text,
  p_monto_total numeric, p_validez_hasta date default null,
  p_archivo_url text default null, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('compra_id', p_compra_id,
    'proveedor_id', p_proveedor_id, 'numero', p_numero,
    'monto_total', p_monto_total, 'validez_hasta', p_validez_hasta,
    'archivo_url', p_archivo_url, 'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_compra public.compras%rowtype; v_presupuesto public.presupuestos%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'registrar_presupuesto',
    v_payload, p_revision_esperada, 'compras', p_compra_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(
      array['administracion','compras','proveedor']::public.rol_usuario[]);
    if v_rol = 'proveedor'
       and p_proveedor_id is distinct from privado.proveedor_actual_id() then
      raise exception 'el proveedor solo presenta presupuestos propios'
        using errcode = '42501';
    end if;
    select * into v_compra from public.compras where id = p_compra_id for update;
    if not found then raise exception 'compra inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_compra.revision, p_revision_esperada);
    if v_compra.estado not in ('Solicitud', 'Presupuestando', 'Esperando aprobación') then
      raise exception 'la compra está % y no admite presupuestos', v_compra.estado
        using errcode = '23514';
    end if;
    insert into public.presupuestos (compra_id, proveedor_id, numero, monto_total,
      validez_hasta, archivo_url, creado_por)
    values (p_compra_id, p_proveedor_id, p_numero, p_monto_total,
      p_validez_hasta, p_archivo_url, auth.uid())
    returning * into v_presupuesto;
    update public.compras
       set estado = case
             when greatest(monto_estimado, p_monto_total) > 25000
               then 'Esperando aprobación'::public.estado_compra
             else 'Presupuestando'::public.estado_compra end
     where id = p_compra_id returning * into v_compra;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'presupuesto_id', v_presupuesto.id, 'compra_id', p_compra_id,
      'estado_compra', v_compra.estado, 'revision', v_compra.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_compra.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.aprobar_compra(
  p_comando_id uuid, p_compra_id uuid, p_presupuesto_id uuid,
  p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('compra_id', p_compra_id,
    'presupuesto_id', p_presupuesto_id, 'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_compra public.compras%rowtype; v_presupuesto public.presupuestos%rowtype;
  v_proveedores integer;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'aprobar_compra',
    v_payload, p_revision_esperada, 'compras', p_compra_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(array['administracion','compras']::public.rol_usuario[]);
    select * into v_compra from public.compras where id = p_compra_id for update;
    if not found then raise exception 'compra inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_compra.revision, p_revision_esperada);
    select * into v_presupuesto from public.presupuestos
     where id = p_presupuesto_id and compra_id = p_compra_id for update;
    if not found then
      raise exception 'presupuesto obligatorio: no hay presupuesto para aprobar'
        using errcode = '23514';
    end if;
    select count(distinct proveedor_id) into v_proveedores
      from public.presupuestos
     where compra_id = p_compra_id and estado in ('Presentado', 'Aprobado');
    if v_presupuesto.monto_total > 25000 then
      if v_proveedores < 2 then
        raise exception 'más de 25000 UYU exige dos presupuestos de proveedores distintos'
          using errcode = '23514';
      end if;
      if v_rol <> 'administracion' then
        raise exception 'más de 25000 UYU requiere aprobación de administración'
          using errcode = '42501';
      end if;
    end if;
    update public.presupuestos set estado = 'Aprobado' where id = p_presupuesto_id;
    update public.compras
       set estado = 'Aprobada', proveedor_id = v_presupuesto.proveedor_id,
           monto_aprobado = v_presupuesto.monto_total,
           aprobada_por = auth.uid(), aprobada_en = now(),
           fecha_orden = coalesce(fecha_orden, current_date)
     where id = p_compra_id returning * into v_compra;
    -- Recién después de aprobar se rechazan los demás presupuestos, para
    -- que la validación de dos presupuestos vea los recibidos.
    update public.presupuestos set estado = 'Rechazado'
     where compra_id = p_compra_id and id <> p_presupuesto_id
       and estado = 'Presentado';
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'compra_id', v_compra.id, 'estado', v_compra.estado,
      'monto_aprobado', v_compra.monto_aprobado,
      'requiere_aprobacion_admin', v_compra.requiere_aprobacion_admin,
      'revision', v_compra.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_compra.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Recepción parcial o total: p_items = [{compra_item_id, cantidad, costo_unitario}]
create or replace function public.registrar_recepcion(
  p_comando_id uuid, p_compra_id uuid, p_items jsonb,
  p_remito text default null, p_fecha date default current_date,
  p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('compra_id', p_compra_id, 'items', p_items,
    'remito', p_remito, 'fecha', p_fecha, 'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb;
  v_compra public.compras%rowtype; v_recepcion public.recepciones_compra%rowtype;
  v_item jsonb; v_completa boolean;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'registrar_recepcion',
    v_payload, p_revision_esperada, 'compras', p_compra_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion','compras']::public.rol_usuario[]);
    select * into v_compra from public.compras where id = p_compra_id for update;
    if not found then raise exception 'compra inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_compra.revision, p_revision_esperada);
    if v_compra.estado not in ('Aprobada', 'Ordenada', 'Recibida parcial') then
      raise exception 'la compra está % y no admite recepción', v_compra.estado
        using errcode = '23514';
    end if;
    if p_items is null or jsonb_typeof(p_items) <> 'array'
       or jsonb_array_length(p_items) = 0 then
      raise exception 'la recepción necesita al menos un ítem' using errcode = '23514';
    end if;
    insert into public.recepciones_compra (compra_id, fecha, remito, recibida_por)
    values (p_compra_id, p_fecha, p_remito, auth.uid())
    returning * into v_recepcion;
    for v_item in select * from jsonb_array_elements(p_items) loop
      if not exists (select 1 from public.compra_items ci
                     where ci.id = (v_item ->> 'compra_item_id')::uuid
                       and ci.compra_id = p_compra_id) then
        raise exception 'ítem que no pertenece a la compra' using errcode = '23514';
      end if;
      insert into public.recepcion_items
        (recepcion_id, compra_item_id, cantidad, costo_unitario)
      values (v_recepcion.id, (v_item ->> 'compra_item_id')::uuid,
        (v_item ->> 'cantidad')::numeric,
        coalesce((v_item ->> 'costo_unitario')::numeric, 0));
    end loop;
    select bool_and(cantidad_recibida >= cantidad_solicitada) into v_completa
      from public.compra_items where compra_id = p_compra_id;
    update public.compras
       set estado = case when v_completa then 'Recibida'::public.estado_compra
                         else 'Recibida parcial'::public.estado_compra end
     where id = p_compra_id returning * into v_compra;
    if v_completa and v_compra.solicitud_id is not null then
      update public.solicitudes_compra set estado = 'Cumplida'
       where id = v_compra.solicitud_id;
      if v_compra.orden_id is not null then
        update public.ordenes_trabajo set estado = 'En curso'
         where id = v_compra.orden_id and estado = 'Esperando material';
      end if;
    end if;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'recepcion_id', v_recepcion.id, 'compra_id', p_compra_id,
      'estado_compra', v_compra.estado, 'recepcion_completa', v_completa,
      'revision', v_compra.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_compra.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Factura: hasta +10 % del presupuesto aprobado sin nueva aprobación.
create or replace function public.registrar_factura_proveedor(
  p_comando_id uuid, p_proveedor_id uuid, p_numero text, p_monto numeric,
  p_compra_id uuid default null, p_orden_id uuid default null,
  p_fecha date default current_date, p_aprobar_exceso boolean default false
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('proveedor_id', p_proveedor_id,
    'numero', p_numero, 'monto', p_monto, 'compra_id', p_compra_id,
    'orden_id', p_orden_id, 'fecha', p_fecha, 'aprobar_exceso', p_aprobar_exceso);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_aprobado numeric(14,2); v_estado public.estado_factura;
  v_factura public.facturas_proveedor%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'registrar_factura_proveedor',
    v_payload, null, 'facturas_proveedor', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(
      array['administracion','compras','proveedor']::public.rol_usuario[]);
    if v_rol = 'proveedor'
       and p_proveedor_id is distinct from privado.proveedor_actual_id() then
      raise exception 'el proveedor solo factura lo propio' using errcode = '42501';
    end if;
    if p_compra_id is not null then
      select monto_aprobado into v_aprobado from public.compras where id = p_compra_id;
    elsif p_orden_id is not null then
      select monto_presupuesto_aprobado into v_aprobado
        from public.ordenes_trabajo where id = p_orden_id;
    end if;
    if v_aprobado is null then
      raise exception 'presupuesto obligatorio: no hay monto aprobado contra el que facturar'
        using errcode = '23514';
    end if;
    v_estado := case
      when p_monto <= round(v_aprobado * 1.10, 2) then 'Aprobada'::public.estado_factura
      when p_aprobar_exceso and v_rol = 'administracion'
        then 'Aprobada'::public.estado_factura
      else 'Pendiente aprobación'::public.estado_factura end;
    insert into public.facturas_proveedor (proveedor_id, compra_id, orden_id,
      numero, fecha, monto, monto_presupuesto_aprobado, estado,
      nueva_aprobacion_por, nueva_aprobacion_en)
    values (p_proveedor_id, p_compra_id, p_orden_id, p_numero, p_fecha, p_monto,
      v_aprobado, v_estado,
      case when v_estado = 'Aprobada' and p_monto > round(v_aprobado * 1.10, 2)
           then auth.uid() end,
      case when v_estado = 'Aprobada' and p_monto > round(v_aprobado * 1.10, 2)
           then now() end)
    returning * into v_factura;
    if p_compra_id is not null and v_estado = 'Aprobada' then
      update public.compras set estado = 'Facturada'
       where id = p_compra_id and estado = 'Recibida';
    end if;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'factura_id', v_factura.id, 'estado', v_factura.estado,
      'diferencia_porcentaje', v_factura.diferencia_porcentaje,
      'revision', v_factura.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_factura.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.aprobar_factura_proveedor(
  p_comando_id uuid, p_factura_id uuid, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('factura_id', p_factura_id,
    'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb;
  v_factura public.facturas_proveedor%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'aprobar_factura_proveedor',
    v_payload, p_revision_esperada, 'facturas_proveedor', p_factura_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion']::public.rol_usuario[]);
    select * into v_factura from public.facturas_proveedor
     where id = p_factura_id for update;
    if not found then raise exception 'factura inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_factura.revision, p_revision_esperada);
    update public.facturas_proveedor
       set estado = 'Aprobada', nueva_aprobacion_por = auth.uid(),
           nueva_aprobacion_en = now()
     where id = p_factura_id returning * into v_factura;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'factura_id', v_factura.id, 'estado', v_factura.estado,
      'revision', v_factura.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_factura.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Preventivas vencidas => pedidos; la próxima fecha avanza por frecuencia.
create or replace function public.generar_pedidos_preventivos(
  p_comando_id uuid, p_fecha date default current_date
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('fecha', p_fecha);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_preventiva public.preventivas%rowtype; v_pedido_id uuid;
  v_ids uuid[] := '{}'; v_proxima date;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'generar_pedidos_preventivos',
    v_payload, null, 'preventivas', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(array['administracion','encargado']::public.rol_usuario[]);
    for v_preventiva in
      select * from public.preventivas
       where activa and proxima_ejecucion <= p_fecha
         and (v_rol = 'administracion' or privado.encargado_de(edificio_id))
       order by proxima_ejecucion
       for update
    loop
      insert into public.pedidos (edificio_id, solicitante_perfil_id, preventiva_id,
        titulo, descripcion, categoria, prioridad, fecha_limite)
      values (v_preventiva.edificio_id, auth.uid(), v_preventiva.id,
        'Preventiva: ' || v_preventiva.nombre, v_preventiva.descripcion,
        'preventiva', 'Media', v_preventiva.proxima_ejecucion)
      returning id into v_pedido_id;
      v_ids := v_ids || v_pedido_id;
      v_proxima := v_preventiva.proxima_ejecucion;
      while v_proxima <= p_fecha loop
        v_proxima := v_proxima + v_preventiva.frecuencia_dias;
      end loop;
      update public.preventivas set proxima_ejecucion = v_proxima
       where id = v_preventiva.id;
    end loop;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'cantidad', cardinality(v_ids), 'pedido_ids', to_jsonb(v_ids));
    perform privado.finalizar_comando(p_comando_id, v_resultado, null);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- >>> supabase/migrations/20261222000800_rpc_liquidacion_cobranza.sql

-- RPC transaccionales de liquidación, cobranza, fondo y propuestas.
-- Mismo contrato que la migración anterior: SECURITY DEFINER, search_path
-- explícito, comando idempotente, revisión esperada, jsonb {ok, ...}.

create or replace function public.crear_liquidacion(
  p_comando_id uuid, p_edificio_id uuid, p_periodo date
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('edificio_id', p_edificio_id,
    'periodo', public.periodo_de_fecha(p_periodo));
  v_inicio jsonb; v_resultado jsonb;
  v_liquidacion public.liquidaciones%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'crear_liquidacion',
    v_payload, null, 'liquidaciones', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion']::public.rol_usuario[]);
    insert into public.liquidaciones (edificio_id, periodo)
    values (p_edificio_id, public.periodo_de_fecha(p_periodo))
    returning * into v_liquidacion;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'liquidacion_id', v_liquidacion.id, 'periodo', v_liquidacion.periodo,
      'estado', v_liquidacion.estado, 'revision', v_liquidacion.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_liquidacion.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Gasto de sueldo/servicio/ajuste. Si el mes ya cerró, va al siguiente abierto.
create or replace function public.registrar_gasto_edificio(
  p_comando_id uuid, p_edificio_id uuid, p_tipo public.tipo_gasto_edificio,
  p_descripcion text, p_monto numeric, p_fecha date default current_date,
  p_proveedor_id uuid default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('edificio_id', p_edificio_id,
    'tipo', p_tipo, 'descripcion', p_descripcion, 'monto', p_monto,
    'fecha', p_fecha, 'proveedor_id', p_proveedor_id);
  v_inicio jsonb; v_resultado jsonb;
  v_gasto public.gastos_edificio%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'registrar_gasto_edificio',
    v_payload, null, 'gastos_edificio', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion']::public.rol_usuario[]);
    insert into public.gastos_edificio (edificio_id, tipo, descripcion, monto,
      fecha, periodo_original, periodo_imputacion, proveedor_id, creado_por)
    values (p_edificio_id, p_tipo, p_descripcion, p_monto, p_fecha,
      public.periodo_de_fecha(p_fecha), public.periodo_de_fecha(p_fecha),
      p_proveedor_id, auth.uid())
    returning * into v_gasto;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'gasto_id', v_gasto.id, 'periodo_original', v_gasto.periodo_original,
      'periodo_imputacion', v_gasto.periodo_imputacion,
      'es_gasto_tardio', v_gasto.periodo_imputacion > v_gasto.periodo_original,
      'revision', v_gasto.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_gasto.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Cierre de mes: órdenes cerradas + sueldos + servicios + ajustes + fondo 10 %.
-- Congela coeficientes, reparte con suma exacta, emite cargos con
-- vencimiento día 10 y aporta al fondo de reserva. Todo en una transacción.
create or replace function public.cerrar_liquidacion(
  p_comando_id uuid, p_liquidacion_id uuid, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('liquidacion_id', p_liquidacion_id,
    'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb;
  v_liq public.liquidaciones%rowtype;
  v_ordenes numeric(14,2); v_sueldos numeric(14,2);
  v_servicios numeric(14,2); v_ajustes numeric(14,2);
  v_subtotal numeric(14,2); v_fondo numeric(14,2); v_total numeric(14,2);
  v_unidades uuid[]; v_coeficientes numeric[]; v_cantidad integer;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'cerrar_liquidacion',
    v_payload, p_revision_esperada, 'liquidaciones', p_liquidacion_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion']::public.rol_usuario[]);
    select * into v_liq from public.liquidaciones
     where id = p_liquidacion_id for update;
    if not found then raise exception 'liquidación inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_liq.revision, p_revision_esperada);
    if v_liq.estado = 'Cerrada' then
      raise exception 'la liquidación del período % ya está cerrada', v_liq.periodo
        using errcode = '23514';
    end if;
    perform public.validar_coeficientes(v_liq.edificio_id);

    -- Recálculo limpio mientras sigue abierta.
    update public.ordenes_trabajo set liquidacion_id = null
     where liquidacion_id = p_liquidacion_id;
    update public.gastos_edificio set liquidacion_id = null
     where liquidacion_id = p_liquidacion_id;
    delete from public.liquidacion_items where liquidacion_id = p_liquidacion_id;
    delete from public.liquidacion_coeficientes where liquidacion_id = p_liquidacion_id;
    delete from public.cargos_unidad where liquidacion_id = p_liquidacion_id;

    select coalesce(sum(costo_total), 0) into v_ordenes
      from public.ordenes_trabajo
     where edificio_id = v_liq.edificio_id and estado = 'Cerrada'
       and mes_liquidacion = v_liq.periodo and liquidacion_id is null;
    select coalesce(sum(monto) filter (where tipo = 'sueldo'), 0),
           coalesce(sum(monto) filter (where tipo = 'servicio'), 0),
           coalesce(sum(monto) filter (where tipo = 'ajuste'), 0)
      into v_sueldos, v_servicios, v_ajustes
      from public.gastos_edificio
     where edificio_id = v_liq.edificio_id
       and periodo_imputacion = v_liq.periodo and liquidacion_id is null;

    v_subtotal := v_ordenes + v_sueldos + v_servicios + v_ajustes;
    v_fondo := round(v_subtotal * v_liq.fondo_reserva_porcentaje / 100, 2);
    v_total := v_subtotal + v_fondo;

    insert into public.liquidacion_items (liquidacion_id, tipo, descripcion,
      monto, orden_id, fecha_gasto, periodo_original, es_gasto_tardio)
    select p_liquidacion_id, 'orden', titulo, costo_total, id, fecha_fin,
           public.periodo_de_fecha(coalesce(fecha_fin, mes_liquidacion)),
           public.periodo_de_fecha(coalesce(fecha_fin, mes_liquidacion)) < v_liq.periodo
      from public.ordenes_trabajo
     where edificio_id = v_liq.edificio_id and estado = 'Cerrada'
       and mes_liquidacion = v_liq.periodo and liquidacion_id is null;

    insert into public.liquidacion_items (liquidacion_id, tipo, descripcion,
      monto, gasto_id, fecha_gasto, periodo_original, es_gasto_tardio)
    select p_liquidacion_id, tipo::text::public.tipo_item_liquidacion,
           descripcion, monto, id, fecha, periodo_original,
           periodo_original < v_liq.periodo
      from public.gastos_edificio
     where edificio_id = v_liq.edificio_id
       and periodo_imputacion = v_liq.periodo and liquidacion_id is null;

    if v_fondo > 0 then
      insert into public.liquidacion_items (liquidacion_id, tipo, descripcion, monto)
      values (p_liquidacion_id, 'fondo_reserva',
        'Fondo de reserva ' || v_liq.fondo_reserva_porcentaje || ' %', v_fondo);
    end if;

    update public.ordenes_trabajo set liquidacion_id = p_liquidacion_id
     where edificio_id = v_liq.edificio_id and estado = 'Cerrada'
       and mes_liquidacion = v_liq.periodo and liquidacion_id is null;
    update public.gastos_edificio set liquidacion_id = p_liquidacion_id
     where edificio_id = v_liq.edificio_id
       and periodo_imputacion = v_liq.periodo and liquidacion_id is null;

    select array_agg(id order by id), array_agg(coeficiente order by id), count(*)
      into v_unidades, v_coeficientes, v_cantidad
      from public.unidades
     where edificio_id = v_liq.edificio_id and activa;

    insert into public.liquidacion_coeficientes
      (liquidacion_id, unidad_id, coeficiente_congelado, monto_asignado)
    select p_liquidacion_id, r.unidad_id, r.coeficiente, r.monto
      from public.repartir_por_coeficientes(v_total, v_unidades, v_coeficientes) r;

    insert into public.cargos_unidad (liquidacion_id, unidad_id,
      responsable_ocupante_id, periodo, monto_original, saldo, fecha_vencimiento)
    select p_liquidacion_id, lc.unidad_id, resp.id, v_liq.periodo,
           lc.monto_asignado, lc.monto_asignado,
           public.fecha_vencimiento(v_liq.periodo)
      from public.liquidacion_coeficientes lc
      left join lateral (
        select uo.id from public.unidad_ocupantes uo
         where uo.unidad_id = lc.unidad_id and uo.activo and uo.hasta is null
           and uo.es_responsable_pago
         limit 1
      ) resp on true
     where lc.liquidacion_id = p_liquidacion_id;

    update public.liquidaciones
       set estado = 'Cerrada', total_ordenes = v_ordenes,
           total_sueldos = v_sueldos, total_servicios = v_servicios,
           total_ajustes = v_ajustes, subtotal = v_subtotal,
           monto_fondo_reserva = v_fondo, total = v_total,
           cerrada_por = auth.uid(), cerrada_en = now()
     where id = p_liquidacion_id returning * into v_liq;

    if v_fondo > 0 then
      insert into public.fondo_reserva_movimientos
        (edificio_id, liquidacion_id, tipo, monto, descripcion, creado_por)
      values (v_liq.edificio_id, p_liquidacion_id, 'aporte', v_fondo,
        'Aporte de la liquidación ' || to_char(v_liq.periodo, 'YYYY-MM'), auth.uid());
    end if;

    insert into public.cierres_liquidacion
      (liquidacion_id, cerrado_por, total, cantidad_unidades, resumen)
    values (p_liquidacion_id, auth.uid(), v_total, v_cantidad,
      jsonb_build_object('ordenes', v_ordenes, 'sueldos', v_sueldos,
        'servicios', v_servicios, 'ajustes', v_ajustes,
        'fondo_reserva', v_fondo, 'periodo', v_liq.periodo));

    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'liquidacion_id', v_liq.id, 'periodo', v_liq.periodo, 'estado', v_liq.estado,
      'total_ordenes', v_ordenes, 'total_sueldos', v_sueldos,
      'total_servicios', v_servicios, 'total_ajustes', v_ajustes,
      'monto_fondo_reserva', v_fondo, 'total', v_total,
      'cantidad_unidades', v_cantidad, 'revision', v_liq.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_liq.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Cobranza: recargo 2 % mensual prorrateado; el pago imputa primero el
-- recargo y capital de la deuda más vieja, luego la siguiente.
create or replace function public.registrar_pago(
  p_comando_id uuid, p_unidad_id uuid, p_monto numeric,
  p_fecha date default current_date, p_medio text default 'transferencia',
  p_referencia text default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('unidad_id', p_unidad_id,
    'monto', p_monto, 'fecha', p_fecha, 'medio', p_medio,
    'referencia', p_referencia);
  v_inicio jsonb; v_resultado jsonb;
  v_pago public.pagos%rowtype; v_cargo public.cargos_unidad%rowtype;
  v_restante numeric(14,2) := p_monto;
  v_deuda numeric(14,2); v_recargo_nuevo numeric(14,2);
  v_aplica_recargo numeric(14,2); v_aplica_capital numeric(14,2);
  v_orden integer := 0; v_aplicaciones jsonb := '[]'::jsonb;
  v_responsable uuid;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'registrar_pago',
    v_payload, null, 'pagos', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion']::public.rol_usuario[]);
    if p_monto <= 0 then
      raise exception 'el monto del pago debe ser positivo' using errcode = '23514';
    end if;

    -- Devengar recargo hasta la fecha del pago en cada cargo con saldo.
    for v_cargo in
      select * from public.cargos_unidad
       where unidad_id = p_unidad_id and (saldo > 0 or recargo_pendiente > 0)
         and estado <> 'Anulada'
       order by periodo asc, fecha_vencimiento asc, id asc
       for update
    loop
      v_recargo_nuevo := public.calcular_recargo(
        v_cargo.saldo,
        greatest(v_cargo.fecha_vencimiento,
                 coalesce(v_cargo.ultimo_calculo_recargo, v_cargo.fecha_vencimiento)),
        p_fecha);
      if v_recargo_nuevo > 0 or v_cargo.ultimo_calculo_recargo is null then
        perform set_config('app.en_calculo_recargo', '1', true);
        update public.cargos_unidad
           set recargo_pendiente = recargo_pendiente + v_recargo_nuevo,
               ultimo_calculo_recargo = greatest(p_fecha, fecha_vencimiento)
         where id = v_cargo.id;
        perform set_config('app.en_calculo_recargo', '', true);
      end if;
    end loop;

    select coalesce(sum(saldo + recargo_pendiente), 0) into v_deuda
      from public.cargos_unidad
     where unidad_id = p_unidad_id and estado <> 'Anulada';
    if p_monto > v_deuda then
      raise exception 'el pago % supera la deuda total % de la unidad',
        p_monto, v_deuda using errcode = '23514';
    end if;

    select id into v_responsable from public.unidad_ocupantes
     where unidad_id = p_unidad_id and activo and hasta is null
       and es_responsable_pago limit 1;
    insert into public.pagos (unidad_id, pagador_ocupante_id, fecha, monto,
      medio, referencia, creado_por, comando_id)
    values (p_unidad_id, v_responsable, p_fecha, p_monto, p_medio,
      p_referencia, auth.uid(), p_comando_id)
    returning * into v_pago;

    for v_cargo in
      select * from public.cargos_unidad
       where unidad_id = p_unidad_id and (saldo > 0 or recargo_pendiente > 0)
         and estado <> 'Anulada'
       order by periodo asc, fecha_vencimiento asc, id asc
       for update
    loop
      exit when v_restante <= 0;
      v_orden := v_orden + 1;
      v_aplica_recargo := least(v_restante, v_cargo.recargo_pendiente);
      v_restante := v_restante - v_aplica_recargo;
      v_aplica_capital := least(v_restante, v_cargo.saldo);
      v_restante := v_restante - v_aplica_capital;
      if v_aplica_recargo + v_aplica_capital > 0 then
        insert into public.pago_aplicaciones
          (pago_id, cargo_id, monto_recargo, monto_capital, orden_imputacion)
        values (v_pago.id, v_cargo.id, v_aplica_recargo, v_aplica_capital, v_orden);
        v_aplicaciones := v_aplicaciones || jsonb_build_object(
          'cargo_id', v_cargo.id, 'periodo', v_cargo.periodo,
          'monto_recargo', v_aplica_recargo, 'monto_capital', v_aplica_capital,
          'orden_imputacion', v_orden);
      end if;
    end loop;

    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'pago_id', v_pago.id,
      'numero_recibo', lpad(v_pago.numero_recibo::text, 4, '0'),
      'monto', v_pago.monto, 'aplicaciones', v_aplicaciones);
    perform privado.finalizar_comando(p_comando_id, v_resultado, null);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Marca Morosa la deuda con más de 2 meses de atraso (y desmarca si se pagó).
create or replace function public.actualizar_morosidad(
  p_comando_id uuid, p_fecha date default current_date
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('fecha', p_fecha);
  v_inicio jsonb; v_resultado jsonb; v_morosas integer;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'actualizar_morosidad',
    v_payload, null, 'cargos_unidad', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion']::public.rol_usuario[]);
    update public.cargos_unidad
       set estado = case
             when saldo + recargo_pendiente <= 0 then 'Pagada'::public.estado_cargo
             when fecha_vencimiento < (p_fecha - interval '2 months')::date
               then 'Morosa'::public.estado_cargo
             when saldo < monto_original then 'Parcial'::public.estado_cargo
             else 'Pendiente'::public.estado_cargo end
     where estado <> 'Anulada';
    select count(*) into v_morosas from public.cargos_unidad where estado = 'Morosa';
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'fecha', p_fecha, 'cargos_morosos', v_morosas);
    perform privado.finalizar_comando(p_comando_id, v_resultado, null);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Uso del fondo: puede bajar del piso (alerta), nunca quedar negativo.
create or replace function public.usar_fondo_reserva(
  p_comando_id uuid, p_edificio_id uuid, p_monto numeric, p_descripcion text
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('edificio_id', p_edificio_id,
    'monto', p_monto, 'descripcion', p_descripcion);
  v_inicio jsonb; v_resultado jsonb;
  v_mov public.fondo_reserva_movimientos%rowtype;
  v_edificio public.edificios%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'usar_fondo_reserva',
    v_payload, null, 'edificios', p_edificio_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(array['administracion']::public.rol_usuario[]);
    if p_monto <= 0 then
      raise exception 'el monto debe ser positivo' using errcode = '23514';
    end if;
    insert into public.fondo_reserva_movimientos
      (edificio_id, tipo, monto, descripcion, creado_por)
    values (p_edificio_id, 'uso', -p_monto, p_descripcion, auth.uid())
    returning * into v_mov;
    select * into v_edificio from public.edificios where id = p_edificio_id;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'movimiento_id', v_mov.id, 'saldo_resultante', v_mov.saldo_resultante,
      'piso', v_edificio.fondo_reserva_piso,
      'alerta_bajo_piso', v_mov.saldo_resultante < v_edificio.fondo_reserva_piso);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_edificio.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- ---------------------------------------------------------------------------
-- Propuestas (ej.: ajuste de un mes cerrado, que entra en el mes abierto)
-- ---------------------------------------------------------------------------
create or replace function public.crear_propuesta(
  p_comando_id uuid, p_tipo text, p_titulo text, p_descripcion text default '',
  p_entidad_tipo text default null, p_entidad_id uuid default null,
  p_edificio_id uuid default null, p_payload_propuesta jsonb default '{}'::jsonb
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('tipo', p_tipo, 'titulo', p_titulo,
    'descripcion', p_descripcion, 'entidad_tipo', p_entidad_tipo,
    'entidad_id', p_entidad_id, 'edificio_id', p_edificio_id,
    'payload_propuesta', p_payload_propuesta);
  v_inicio jsonb; v_resultado jsonb;
  v_propuesta public.propuestas%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'crear_propuesta',
    v_payload, null, 'propuestas', null);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    perform privado.exigir_rol(
      array['administracion','compras','encargado','proveedor',
            'copropietario','inquilino']::public.rol_usuario[]);
    insert into public.propuestas (tipo, titulo, descripcion, entidad_tipo,
      entidad_id, edificio_id, payload, propuesta_por, comando_id)
    values (p_tipo, p_titulo, p_descripcion, p_entidad_tipo, p_entidad_id,
      p_edificio_id, p_payload_propuesta, auth.uid(), p_comando_id)
    returning * into v_propuesta;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'propuesta_id', v_propuesta.id, 'estado', v_propuesta.estado,
      'revision', v_propuesta.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_propuesta.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

create or replace function public.resolver_propuesta(
  p_comando_id uuid, p_propuesta_id uuid, p_estado public.estado_propuesta,
  p_motivo_resolucion text default null, p_revision_esperada integer default null
)
returns jsonb language plpgsql security definer
set search_path = public, privado, pg_temp
as $$
declare
  v_payload jsonb := jsonb_build_object('propuesta_id', p_propuesta_id,
    'estado', p_estado, 'motivo_resolucion', p_motivo_resolucion,
    'revision_esperada', p_revision_esperada);
  v_inicio jsonb; v_resultado jsonb; v_rol public.rol_usuario;
  v_propuesta public.propuestas%rowtype;
begin
  v_inicio := privado.iniciar_comando(p_comando_id, 'resolver_propuesta',
    v_payload, p_revision_esperada, 'propuestas', p_propuesta_id);
  if v_inicio ->> 'accion' <> 'ejecutar' then return v_inicio -> 'respuesta'; end if;
  begin
    v_rol := privado.exigir_rol(array['administracion','compras']::public.rol_usuario[]);
    select * into v_propuesta from public.propuestas
     where id = p_propuesta_id for update;
    if not found then raise exception 'propuesta inexistente' using errcode = '23503'; end if;
    perform privado.verificar_revision(v_propuesta.revision, p_revision_esperada);
    if v_rol = 'compras' and v_propuesta.tipo not in ('compra', 'deposito') then
      raise exception 'compras solo resuelve propuestas de compra o depósito'
        using errcode = '42501';
    end if;
    if p_estado = 'pendiente' then
      raise exception 'la resolución debe ser aprobada, rechazada o aplicada'
        using errcode = '23514';
    end if;
    update public.propuestas
       set estado = p_estado, resuelta_por = auth.uid(), resuelta_en = now(),
           motivo_resolucion = p_motivo_resolucion
     where id = p_propuesta_id returning * into v_propuesta;
    v_resultado := jsonb_build_object('ok', true, 'comando_id', p_comando_id,
      'propuesta_id', v_propuesta.id, 'estado', v_propuesta.estado,
      'revision', v_propuesta.revision);
    perform privado.finalizar_comando(p_comando_id, v_resultado, v_propuesta.revision);
    return v_resultado;
  exception when others then
    v_resultado := jsonb_build_object('ok', false, 'comando_id', p_comando_id,
      'error', sqlerrm, 'codigo', sqlstate);
    perform privado.rechazar_comando(p_comando_id, v_resultado, sqlstate, sqlerrm);
    return v_resultado;
  end;
end;
$$;

-- Ejecución de RPC solo para usuarios autenticados (el rol se valida adentro).
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;

-- >>> supabase/migrations/20261222000900_vistas.sql

-- Vistas de lectura. security_invoker: aplican las políticas RLS de quien
-- consulta, así que cada rol ve solo lo suyo también por las vistas.

create view public.stock_bajo_minimo
with (security_invoker = true) as
select i.id, i.codigo, i.nombre, i.unidad_medida, i.stock_actual,
       i.stock_minimo, i.costo_promedio, i.costo_referencia,
       (i.stock_minimo - i.stock_actual) as faltante_para_minimo
  from public.insumos i
 where i.activo and i.stock_actual < i.stock_minimo;

create view public.fondo_reserva_alertas
with (security_invoker = true) as
select e.id as edificio_id, e.codigo, e.nombre,
       e.fondo_reserva_saldo, e.fondo_reserva_piso,
       (e.fondo_reserva_piso - e.fondo_reserva_saldo) as faltante_para_piso,
       e.fondo_reserva_saldo < e.fondo_reserva_piso as alerta_bajo_piso
  from public.edificios e
 where e.activo;

create view public.ordenes_esperando_material
with (security_invoker = true) as
select o.id as orden_id, o.numero, o.titulo, o.edificio_id, e.nombre as edificio,
       o.proveedor_id, o.prioridad, o.fecha_programada,
       s.id as solicitud_compra_id, s.insumo_id, i.nombre as insumo,
       s.cantidad_faltante, s.estado as estado_solicitud
  from public.ordenes_trabajo o
  join public.edificios e on e.id = o.edificio_id
  left join public.solicitudes_compra s
    on s.orden_id = o.id and s.estado in ('Pendiente', 'En compra')
  left join public.insumos i on i.id = s.insumo_id
 where o.estado = 'Esperando material';

create view public.compras_pendientes_aprobacion
with (security_invoker = true) as
select c.id as compra_id, c.numero, c.descripcion, c.estado,
       c.monto_estimado, c.monto_aprobado, c.requiere_aprobacion_admin,
       c.edificio_id, c.proveedor_id,
       (select count(distinct p.proveedor_id) from public.presupuestos p
         where p.compra_id = c.id and p.estado in ('Presentado', 'Aprobado'))
         as presupuestos_recibidos,
       case when coalesce(c.monto_aprobado, c.monto_estimado) > 25000
            then 2 else 1 end as presupuestos_requeridos
  from public.compras c
 where c.estado in ('Solicitud', 'Presupuestando', 'Esperando aprobación');

create view public.preventivas_proximas
with (security_invoker = true) as
select p.id, p.edificio_id, e.nombre as edificio, p.nombre, p.descripcion,
       p.frecuencia_dias, p.ultima_ejecucion, p.proxima_ejecucion,
       (p.proxima_ejecucion - current_date) as dias_para_vencer,
       p.proxima_ejecucion <= current_date as vencida
  from public.preventivas p
  join public.edificios e on e.id = p.edificio_id
 where p.activa;

create view public.deuda_por_unidad
with (security_invoker = true) as
select u.id as unidad_id, u.edificio_id, e.nombre as edificio, u.codigo as unidad,
       coalesce(sum(c.saldo), 0) as saldo_capital,
       coalesce(sum(c.recargo_pendiente), 0) as recargo_pendiente,
       coalesce(sum(c.saldo + c.recargo_pendiente), 0) as deuda_total,
       min(c.fecha_vencimiento) filter (where c.saldo + c.recargo_pendiente > 0)
         as vencimiento_mas_viejo,
       bool_or(c.estado = 'Morosa') as tiene_deuda_morosa,
       count(*) filter (where c.saldo + c.recargo_pendiente > 0) as cargos_con_saldo
  from public.unidades u
  join public.edificios e on e.id = u.edificio_id
  left join public.cargos_unidad c
    on c.unidad_id = u.id and c.estado <> 'Anulada'
 group by u.id, u.edificio_id, e.nombre, u.codigo;

create view public.cargos_con_estado_calculado
with (security_invoker = true) as
select c.*,
       case
         when c.estado = 'Anulada' then 'Anulada'::public.estado_cargo
         when c.saldo + c.recargo_pendiente <= 0 then 'Pagada'::public.estado_cargo
         when c.fecha_vencimiento < (current_date - interval '2 months')::date
           then 'Morosa'::public.estado_cargo
         when c.saldo < c.monto_original then 'Parcial'::public.estado_cargo
         else 'Pendiente'::public.estado_cargo
       end as estado_calculado,
       public.calcular_recargo(c.saldo,
         greatest(c.fecha_vencimiento,
                  coalesce(c.ultimo_calculo_recargo, c.fecha_vencimiento)),
         current_date) as recargo_devengado_no_registrado
  from public.cargos_unidad c;

create view public.pagos_con_recibo
with (security_invoker = true) as
select p.*, lpad(p.numero_recibo::text, 4, '0') as recibo,
       u.codigo as unidad, u.edificio_id
  from public.pagos p
  join public.unidades u on u.id = p.unidad_id;

create view public.liquidacion_resumen
with (security_invoker = true) as
select l.id as liquidacion_id, l.edificio_id, e.nombre as edificio,
       l.periodo, l.estado, l.total_ordenes, l.total_sueldos,
       l.total_servicios, l.total_ajustes, l.subtotal,
       l.fondo_reserva_porcentaje, l.monto_fondo_reserva, l.total,
       (select coalesce(sum(lc.monto_asignado), 0)
          from public.liquidacion_coeficientes lc
         where lc.liquidacion_id = l.id) as suma_reparto,
       (select count(*) from public.cargos_unidad c
         where c.liquidacion_id = l.id) as cargos_emitidos,
       (select coalesce(sum(c.saldo + c.recargo_pendiente), 0)
          from public.cargos_unidad c
         where c.liquidacion_id = l.id and c.estado <> 'Anulada') as saldo_por_cobrar
  from public.liquidaciones l
  join public.edificios e on e.id = l.edificio_id;

create view public.coeficientes_por_edificio
with (security_invoker = true) as
select e.id as edificio_id, e.nombre as edificio,
       count(u.id) filter (where u.activa) as unidades_activas,
       coalesce(sum(u.coeficiente) filter (where u.activa), 0) as suma_coeficientes,
       abs(coalesce(sum(u.coeficiente) filter (where u.activa), 0) - 100) <= 0.000001
         as suma_correcta
  from public.edificios e
  left join public.unidades u on u.edificio_id = e.id
 group by e.id, e.nombre;

revoke all on
  public.stock_bajo_minimo, public.fondo_reserva_alertas,
  public.ordenes_esperando_material, public.compras_pendientes_aprobacion,
  public.preventivas_proximas, public.deuda_por_unidad,
  public.cargos_con_estado_calculado, public.pagos_con_recibo,
  public.liquidacion_resumen, public.coeficientes_por_edificio
  from public, anon;
grant select on
  public.stock_bajo_minimo, public.fondo_reserva_alertas,
  public.ordenes_esperando_material, public.compras_pendientes_aprobacion,
  public.preventivas_proximas, public.deuda_por_unidad,
  public.cargos_con_estado_calculado, public.pagos_con_recibo,
  public.liquidacion_resumen, public.coeficientes_por_edificio
  to authenticated;

-- >>> supabase/usuarios_prueba.sql

-- Usuarios de prueba de Supabase Auth (uno por rol, datos sintéticos).
-- Contraseña de prueba para todas las cuentas: Prueba2026!
-- Sin confirmación ni recuperación por correo: quedan confirmados al crearlos.
-- El rol NO va en user_metadata: lo asigna seed.sql en public.perfiles
-- (ejecutar este archivo ANTES de seed.sql, o volver a ejecutar seed.sql después).
-- Idempotente: si el correo ya existe en Auth, no lo duplica ni le cambia la clave.

create extension if not exists pgcrypto with schema extensions;

do $$
declare
  v_usuario record;
  v_id uuid;
begin
  for v_usuario in
    select * from (values
      ('administracion@inmobiliaria-rios.test', 'Administración de prueba'),
      ('compras@inmobiliaria-rios.test', 'Compras de prueba'),
      ('encargado.rambla@inmobiliaria-rios.test', 'Encargado Rambla de prueba'),
      ('proveedor.electricidad@inmobiliaria-rios.test', 'Proveedor electricidad de prueba'),
      ('copropietario@inmobiliaria-rios.test', 'Copropietario de prueba'),
      ('inquilino@inmobiliaria-rios.test', 'Inquilino de prueba')
    ) as t(email, nombre)
  loop
    select id into v_id from auth.users where lower(email) = v_usuario.email;
    if v_id is null then
      v_id := gen_random_uuid();
      insert into auth.users (
        instance_id, id, aud, role, email, encrypted_password,
        email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
        created_at, updated_at,
        confirmation_token, recovery_token, email_change_token_new, email_change
      ) values (
        '00000000-0000-0000-0000-000000000000', v_id, 'authenticated', 'authenticated',
        v_usuario.email,
        extensions.crypt('Prueba2026!', extensions.gen_salt('bf')),
        now(),
        '{"provider":"email","providers":["email"]}'::jsonb,
        jsonb_build_object('nombre', v_usuario.nombre),
        now(), now(), '', '', '', ''
      );
      insert into auth.identities (
        id, user_id, provider_id, identity_data, provider,
        last_sign_in_at, created_at, updated_at
      ) values (
        gen_random_uuid(), v_id, v_id::text,
        jsonb_build_object('sub', v_id::text, 'email', v_usuario.email, 'email_verified', true),
        'email', now(), now(), now()
      );
    end if;
  end loop;
end;
$$;

-- >>> supabase/seed.sql

-- Semilla de demostración Inmobiliaria Ríos (datos ficticios, UYU).
-- Idempotente: se puede volver a ejecutar sin duplicar conteos.
-- Conteos: 4 edificios (24+16+12+10 unidades, coeficientes suman 100),
-- 18 insumos, 6 proveedores, 4 preventivas (90/180/180/60 días),
-- 35 pedidos, 28 órdenes, 9 compras, liquidación Rambla Norte con
-- 3 meses cerrados (2026-09/10/11) + 1 abierto (2026-12), 140 pagos
-- con recibo desde 0001, 6 comandos (5 aplicados, 1 rechazado),
-- 2 propuestas (pendiente de ajuste y rechazada) y 1 cierre detallado.
-- Usuarios de prueba: NO se crean acá ni hay contraseñas. Crear en
-- Authentication > Users y volver a ejecutar esta semilla para vincular
-- perfiles y roles (ver supabase/README.md).

begin;

create or replace function pg_temp.uuid_semilla(p_clave text)
returns uuid language sql immutable as $$
  select (substr(md5(p_clave), 1, 8) || '-' || substr(md5(p_clave), 9, 4)
          || '-4' || substr(md5(p_clave), 14, 3)
          || '-8' || substr(md5(p_clave), 18, 3)
          || '-' || substr(md5(p_clave), 21, 12))::uuid
$$;

-- ---------------------------------------------------------------------------
-- Edificios y unidades
-- ---------------------------------------------------------------------------
insert into public.edificios (id, codigo, nombre, direccion, fondo_reserva_piso)
values
  (pg_temp.uuid_semilla('edificio-rambla-norte'), 'RAMBLA-NORTE', 'Rambla Norte',
   'Rambla República del Perú 1200', 40000),
  (pg_temp.uuid_semilla('edificio-plaza-chica'), 'PLAZA-CHICA', 'Plaza Chica',
   'Plaza Independencia 450', 40000),
  (pg_temp.uuid_semilla('edificio-los-platanos'), 'LOS-PLATANOS', 'Los Plátanos',
   'Av. Italia 3200', 40000),
  (pg_temp.uuid_semilla('edificio-patio-azul'), 'PATIO-AZUL', 'Patio Azul',
   'Ciudad Vieja, Pérez Castellano 1500', 40000)
on conflict (id) do nothing;

do $$
declare
  v_edificio record;
  v_i integer;
  v_coeficiente numeric;
begin
  for v_edificio in
    select * from (values
      ('rambla-norte', 24), ('plaza-chica', 16),
      ('los-platanos', 12), ('patio-azul', 10)
    ) as t(slug, unidades)
  loop
    for v_i in 1..v_edificio.unidades loop
      v_coeficiente := case v_edificio.slug
        when 'rambla-norte' then case when v_i <= 10 then 5 when v_i <= 20 then 4 else 2.5 end
        when 'plaza-chica' then case when v_i <= 8 then 7.5 else 5 end
        when 'los-platanos' then case when v_i <= 4 then 10 else 7.5 end
        else 10
      end;
      insert into public.unidades (id, edificio_id, codigo, piso, puerta, coeficiente)
      values (
        pg_temp.uuid_semilla('unidad-' || v_edificio.slug || '-' || v_i),
        pg_temp.uuid_semilla('edificio-' || v_edificio.slug),
        (100 + v_i)::text, ((v_i - 1) / 4 + 1)::text, (100 + v_i)::text,
        v_coeficiente
      )
      on conflict (id) do nothing;
    end loop;
  end loop;
end;
$$;

-- Ocupantes ficticios: propietario en todas las unidades; en Rambla Norte
-- seis unidades tienen inquilino responsable del pago.
do $$
declare
  v_edificio record;
  v_i integer;
  v_unidad_id uuid;
  v_con_inquilino boolean;
begin
  for v_edificio in
    select * from (values
      ('rambla-norte', 'RN', 24), ('plaza-chica', 'PC', 16),
      ('los-platanos', 'LP', 12), ('patio-azul', 'PA', 10)
    ) as t(slug, sigla, unidades)
  loop
    for v_i in 1..v_edificio.unidades loop
      v_unidad_id := pg_temp.uuid_semilla('unidad-' || v_edificio.slug || '-' || v_i);
      v_con_inquilino := v_edificio.slug = 'rambla-norte'
        and v_i in (2, 5, 8, 11, 14, 17);
      insert into public.unidad_ocupantes
        (id, unidad_id, tipo, nombre, email, es_responsable_pago, desde)
      values (
        pg_temp.uuid_semilla('propietario-' || v_edificio.slug || '-' || v_i),
        v_unidad_id, 'propietario',
        'Propietario de prueba ' || v_edificio.sigla || '-' || (100 + v_i),
        'propietario.' || lower(v_edificio.sigla) || (100 + v_i) || '@ejemplo.test',
        not v_con_inquilino, date '2025-01-01'
      )
      on conflict (id) do nothing;
      if v_con_inquilino then
        insert into public.unidad_ocupantes
          (id, unidad_id, tipo, nombre, email, es_responsable_pago, desde)
        values (
          pg_temp.uuid_semilla('inquilino-' || v_edificio.slug || '-' || v_i),
          v_unidad_id, 'inquilino',
          'Inquilino de prueba ' || v_edificio.sigla || '-' || (100 + v_i),
          'inquilino.' || lower(v_edificio.sigla) || (100 + v_i) || '@ejemplo.test',
          true, date '2026-03-01'
        )
        on conflict (id) do nothing;
      end if;
    end loop;
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- Proveedores e insumos
-- ---------------------------------------------------------------------------
insert into public.proveedores (id, razon_social, nombre_fantasia, rut, rubro, email)
values
  (pg_temp.uuid_semilla('proveedor-1'), 'ElectroSur S.A. (prueba)', 'ElectroSur',
   'RUT-PRUEBA-01', 'electricidad', 'contacto@electrosur.ejemplo.test'),
  (pg_temp.uuid_semilla('proveedor-2'), 'LimpiaTotal S.R.L. (prueba)', 'LimpiaTotal',
   'RUT-PRUEBA-02', 'limpieza', 'ventas@limpiatotal.ejemplo.test'),
  (pg_temp.uuid_semilla('proveedor-3'), 'Sanitaria del Puerto (prueba)', 'Sanitaria del Puerto',
   'RUT-PRUEBA-03', 'sanitaria', 'pedidos@sanitariapuerto.ejemplo.test'),
  (pg_temp.uuid_semilla('proveedor-4'), 'Cerrajería Central (prueba)', 'Cerrajería Central',
   'RUT-PRUEBA-04', 'cerrajería', 'taller@cerrajeriacentral.ejemplo.test'),
  (pg_temp.uuid_semilla('proveedor-5'), 'Pinturas del Este (prueba)', 'Pinturas del Este',
   'RUT-PRUEBA-05', 'pintura', 'obra@pinturasdeleste.ejemplo.test'),
  (pg_temp.uuid_semilla('proveedor-6'), 'Ascensores Rambla (prueba)', 'Ascensores Rambla',
   'RUT-PRUEBA-06', 'ascensores', 'service@ascensoresrambla.ejemplo.test')
on conflict (id) do nothing;

insert into public.insumos
  (id, codigo, nombre, unidad_medida, stock_minimo, costo_referencia)
values
  (pg_temp.uuid_semilla('insumo-1'),  'LAM-LED-9W',       'Lámpara LED 9W',              'unidad', 20, 95),
  (pg_temp.uuid_semilla('insumo-2'),  'TUB-LED-18W',      'Tubo LED 18W',                'unidad', 10, 210),
  (pg_temp.uuid_semilla('insumo-3'),  'CINTA-AISL',       'Cinta aisladora',             'rollo',  10, 60),
  (pg_temp.uuid_semilla('insumo-4'),  'FUSIBLE',          'Fusible',                     'unidad', 15, 45),
  (pg_temp.uuid_semilla('insumo-5'),  'LIMPIADOR-5L',     'Limpiador multiuso 5 L',      'bidón',   6, 420),
  (pg_temp.uuid_semilla('insumo-6'),  'HIPOCLORITO-5L',   'Hipoclorito 5 L',             'bidón',   8, 180),
  (pg_temp.uuid_semilla('insumo-7'),  'BOLSAS-30',        'Bolsas de residuos x30',      'pack',   12, 140),
  (pg_temp.uuid_semilla('insumo-8'),  'CANILLA',          'Canilla monocomando',         'unidad',  3, 650),
  (pg_temp.uuid_semilla('insumo-9'),  'FLEX-40',          'Flexible 40 cm',              'unidad',  6, 190),
  (pg_temp.uuid_semilla('insumo-10'), 'PILA-AA-X4',       'Pila AA x4',                  'pack',    5, 160),
  (pg_temp.uuid_semilla('insumo-11'), 'PINTURA-20L',      'Pintura látex 20 L',          'balde',   2, 3200),
  (pg_temp.uuid_semilla('insumo-12'), 'RODILLO',          'Rodillo de pintura',          'unidad',  4, 240),
  (pg_temp.uuid_semilla('insumo-13'), 'SILICONA',         'Silicona neutra',             'cartucho',6, 180),
  (pg_temp.uuid_semilla('insumo-14'), 'CERRADURA',        'Cerradura de seguridad',      'unidad',  2, 1450),
  (pg_temp.uuid_semilla('insumo-15'), 'BISAGRA',          'Bisagra reforzada',           'unidad',  6, 320),
  (pg_temp.uuid_semilla('insumo-16'), 'DESTORNILLADORES', 'Juego de destornilladores',   'juego',   2, 890),
  (pg_temp.uuid_semilla('insumo-17'), 'GUANTES-NITRILO',  'Guantes de nitrilo x100',     'caja',    5, 390),
  (pg_temp.uuid_semilla('insumo-18'), 'ESCOBA',           'Escoba industrial',           'unidad',  4, 260)
on conflict (id) do nothing;

-- Stock inicial por movimiento de entrada (fija stock y costo promedio).
insert into public.movimientos_stock
  (id, insumo_id, tipo, cantidad, costo_unitario, motivo)
select pg_temp.uuid_semilla('stock-inicial-' || t.n),
       pg_temp.uuid_semilla('insumo-' || t.n),
       'entrada', t.stock, i.costo_referencia, 'Stock inicial de semilla'
  from (values
    (1,38),(2,16),(3,9),(4,26),(5,11),(6,14),(7,20),(8,2),(9,9),
    (10,12),(11,5),(12,7),(13,10),(14,3),(15,8),(16,2),(17,9),(18,6)
  ) as t(n, stock)
  join public.insumos i on i.id = pg_temp.uuid_semilla('insumo-' || t.n)
 where not exists (
   select 1 from public.movimientos_stock m
    where m.insumo_id = i.id and m.motivo = 'Stock inicial de semilla');

-- Preventivas: 90 / 180 / 180 / 60 días.
insert into public.preventivas
  (id, edificio_id, nombre, descripcion, frecuencia_dias,
   ultima_ejecucion, proxima_ejecucion, proveedor_id)
values
  (pg_temp.uuid_semilla('preventiva-1'),
   pg_temp.uuid_semilla('edificio-rambla-norte'),
   'Service de ascensores', 'Revisión trimestral de ascensores y sala de máquinas.',
   90, date '2026-10-05', date '2027-01-03', pg_temp.uuid_semilla('proveedor-6')),
  (pg_temp.uuid_semilla('preventiva-2'),
   pg_temp.uuid_semilla('edificio-rambla-norte'),
   'Bomba de agua y tanque', 'Control semestral de bomba, flotante y limpieza de tanque.',
   180, date '2026-08-10', date '2027-02-06', pg_temp.uuid_semilla('proveedor-3')),
  (pg_temp.uuid_semilla('preventiva-3'),
   pg_temp.uuid_semilla('edificio-plaza-chica'),
   'Extintores', 'Recarga y control semestral de extintores.',
   180, date '2026-07-20', date '2027-01-16', pg_temp.uuid_semilla('proveedor-4')),
  (pg_temp.uuid_semilla('preventiva-4'),
   pg_temp.uuid_semilla('edificio-patio-azul'),
   'Limpieza de azotea y desagües', 'Limpieza bimestral de azotea, canaletas y desagües.',
   60, date '2026-11-15', date '2027-01-14', pg_temp.uuid_semilla('proveedor-2'))
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- Pedidos (35) y órdenes (28)
-- ---------------------------------------------------------------------------
do $$
declare
  v_i integer;
  v_slug text;
  v_unidades integer;
  v_titulos text[] := array[
    'Lámpara quemada en hall', 'Pérdida de agua en baño', 'Portero eléctrico sin audio',
    'Cerradura de puerta principal dura', 'Humedad en pared del dormitorio',
    'Tubo LED parpadea en garage', 'Canilla que gotea en cocina',
    'Ascensor hace ruido al frenar', 'Bolsas y limpieza de contenedores',
    'Pintura descascarada en escalera', 'Flexible de bidet pinchado',
    'Fusible de tablero que salta'];
  v_estado public.estado_pedido;
begin
  for v_i in 1..35 loop
    if v_i <= 14 then v_slug := 'rambla-norte'; v_unidades := 24;
    elsif v_i <= 20 then v_slug := 'plaza-chica'; v_unidades := 16;
    elsif v_i <= 25 then v_slug := 'los-platanos'; v_unidades := 12;
    elsif v_i <= 28 then v_slug := 'patio-azul'; v_unidades := 10;
    elsif v_i <= 32 then v_slug := 'rambla-norte'; v_unidades := 24;
    else v_slug := 'plaza-chica'; v_unidades := 16;
    end if;
    v_estado := case
      when v_i <= 22 then 'Convertido en orden'
      when v_i in (23, 24, 25, 26, 29, 30) then 'Nuevo'
      when v_i in (27, 28, 31, 32, 33) then 'En revisión'
      when v_i = 34 then 'Rechazado'
      else 'Cancelado' end;
    insert into public.pedidos
      (id, numero, edificio_id, unidad_id, titulo, descripcion, categoria,
       prioridad, estado, motivo_rechazo, fecha_solicitada, fecha_limite)
    values (
      pg_temp.uuid_semilla('pedido-' || v_i), v_i,
      pg_temp.uuid_semilla('edificio-' || v_slug),
      pg_temp.uuid_semilla('unidad-' || v_slug || '-' || ((v_i - 1) % v_unidades + 1)),
      v_titulos[(v_i - 1) % 12 + 1],
      'Pedido de demostración N.º ' || v_i || '.',
      (array['electricidad','sanitaria','cerrajería','pintura','limpieza'])[(v_i - 1) % 5 + 1],
      (array['Baja','Media','Alta','Urgente']::public.prioridad[])[(v_i - 1) % 4 + 1],
      v_estado,
      case when v_estado = 'Rechazado' then 'Corresponde al propietario de la unidad.' end,
      date '2026-09-01' + (v_i * 3),
      date '2026-09-08' + (v_i * 3)
    )
    on conflict (id) do nothing;
  end loop;
end;
$$;

do $$
declare
  v_i integer;
  v_slug text;
  v_unidades integer;
  v_estado public.estado_orden;
  v_mes date;
  v_fin date;
  v_mano numeric;
  v_materiales numeric;
begin
  for v_i in 1..28 loop
    if v_i <= 14 then v_slug := 'rambla-norte'; v_unidades := 24;
    elsif v_i <= 20 then v_slug := 'plaza-chica'; v_unidades := 16;
    elsif v_i <= 25 then v_slug := 'los-platanos'; v_unidades := 12;
    else v_slug := 'patio-azul'; v_unidades := 10;
    end if;
    v_estado := case
      when v_i <= 14 then 'Cerrada'
      when v_i <= 19 then 'En curso'
      when v_i <= 22 then 'Asignada'
      when v_i <= 24 then 'Esperando material'
      when v_i <= 26 then 'Esperando conformidad'
      when v_i = 27 then 'Pendiente'
      else 'Cancelada' end;
    v_mes := case
      when v_i <= 4 then date '2026-09-01'
      when v_i <= 8 then date '2026-10-01'
      when v_i <= 11 then date '2026-11-01'
      when v_i <= 14 then date '2026-12-01'
      else date '2026-12-01' end;
    v_fin := v_mes + (9 + v_i % 15);
    v_mano := 8000 + v_i * 700;
    v_materiales := 1500 + v_i * 180;
    insert into public.ordenes_trabajo
      (id, numero, pedido_id, edificio_id, unidad_id, proveedor_id, titulo,
       descripcion, categoria, prioridad, estado, fecha_programada,
       fecha_inicio, fecha_fin, costo_mano_obra, costo_materiales,
       monto_presupuesto_aprobado, conformidad_encargado, conformidad_en,
       mes_liquidacion)
    select
      pg_temp.uuid_semilla('orden-' || v_i), v_i,
      case when v_i <= 22 then pg_temp.uuid_semilla('pedido-' || v_i) end,
      pg_temp.uuid_semilla('edificio-' || v_slug),
      pg_temp.uuid_semilla('unidad-' || v_slug || '-' || ((v_i - 1) % v_unidades + 1)),
      case when v_estado = 'Pendiente' then null
           else pg_temp.uuid_semilla('proveedor-' || ((v_i - 1) % 6 + 1)) end,
      coalesce(p.titulo, 'Trabajo programado de demostración ' || v_i),
      'Orden de demostración N.º ' || v_i || '.',
      coalesce(p.categoria, 'general'),
      coalesce(p.prioridad, 'Media'::public.prioridad),
      v_estado,
      v_fin - 5,
      case when v_estado in ('Pendiente', 'Asignada', 'Cancelada') then null
           else v_fin - 3 end,
      case when v_estado in ('Cerrada', 'Esperando conformidad') then v_fin end,
      v_mano, v_materiales,
      round((v_mano + v_materiales) * 0.95, 2),
      v_estado = 'Cerrada' or v_i = 25,
      case when v_estado = 'Cerrada' or v_i = 25 then v_fin::timestamptz end,
      case when v_estado = 'Cerrada' then v_mes end
    from (select 1) as dummy
    left join public.pedidos p on p.id = pg_temp.uuid_semilla('pedido-' || v_i)
    on conflict (id) do nothing;
  end loop;
end;
$$;

update public.pedidos p
   set orden_id = pg_temp.uuid_semilla('orden-' || p.numero)
 where p.numero between 1 and 22 and p.orden_id is null;

-- Salidas de depósito atadas a órdenes + faltantes que esperan material.
insert into public.movimientos_stock
  (id, insumo_id, tipo, cantidad, orden_id, motivo)
select pg_temp.uuid_semilla('salida-semilla-' || t.orden || '-' || t.insumo),
       pg_temp.uuid_semilla('insumo-' || t.insumo), 'salida', t.cantidad,
       pg_temp.uuid_semilla('orden-' || t.orden), 'Salida de semilla'
  from (values (1,1,4),(2,3,2),(5,5,1),(9,8,1),(10,9,2),(23,8,1),(24,14,2))
    as t(orden, insumo, cantidad)
 where not exists (
   select 1 from public.movimientos_stock m
    where m.orden_id = pg_temp.uuid_semilla('orden-' || t.orden)
      and m.insumo_id = pg_temp.uuid_semilla('insumo-' || t.insumo)
      and m.motivo = 'Salida de semilla');

insert into public.orden_materiales
  (orden_id, insumo_id, cantidad_requerida, cantidad_entregada, costo_unitario_snapshot)
values
  (pg_temp.uuid_semilla('orden-23'), pg_temp.uuid_semilla('insumo-8'), 3, 1, 650),
  (pg_temp.uuid_semilla('orden-24'), pg_temp.uuid_semilla('insumo-14'), 5, 2, 1450)
on conflict (orden_id, insumo_id) do nothing;

insert into public.solicitudes_compra
  (id, orden_id, insumo_id, edificio_id, cantidad_faltante, motivo, estado)
values
  (pg_temp.uuid_semilla('solicitud-1'), pg_temp.uuid_semilla('orden-23'),
   pg_temp.uuid_semilla('insumo-8'), pg_temp.uuid_semilla('edificio-los-platanos'),
   2, 'Faltante de depósito para la orden', 'Pendiente'),
  (pg_temp.uuid_semilla('solicitud-2'), pg_temp.uuid_semilla('orden-24'),
   pg_temp.uuid_semilla('insumo-14'), pg_temp.uuid_semilla('edificio-los-platanos'),
   3, 'Faltante de depósito para la orden', 'Pendiente')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- Compras (9) con presupuestos, recepciones parciales y facturas
-- ---------------------------------------------------------------------------
insert into public.compras
  (id, numero, edificio_id, descripcion, estado, monto_estimado, fecha_orden)
values
  (pg_temp.uuid_semilla('compra-1'), 1, pg_temp.uuid_semilla('edificio-rambla-norte'),
   'Reposición de lámparas LED 9W', 'Solicitud', 3800, null),
  (pg_temp.uuid_semilla('compra-2'), 2, null,
   'Tubos LED 18W para garages', 'Solicitud', 4200, null),
  (pg_temp.uuid_semilla('compra-3'), 3, pg_temp.uuid_semilla('edificio-rambla-norte'),
   'Pintura de hall y escalera', 'Solicitud', 38500, null),
  (pg_temp.uuid_semilla('compra-4'), 4, null,
   'Canillas monocomando', 'Solicitud', 3900, null),
  (pg_temp.uuid_semilla('compra-5'), 5, null,
   'Limpiador multiuso 5 L', 'Solicitud', 5040, null),
  (pg_temp.uuid_semilla('compra-6'), 6, null,
   'Bolsas de residuos x30', 'Solicitud', 4200, null),
  (pg_temp.uuid_semilla('compra-7'), 7, null,
   'Cinta aisladora', 'Solicitud', 1500, null),
  (pg_temp.uuid_semilla('compra-8'), 8, null,
   'Hipoclorito 5 L', 'Solicitud', 2880, null),
  (pg_temp.uuid_semilla('compra-9'), 9, null,
   'Flexibles 40 cm', 'Solicitud', 1900, null)
on conflict (id) do nothing;

insert into public.compra_items
  (id, compra_id, insumo_id, descripcion, cantidad_solicitada, precio_unitario_aprobado)
values
  (pg_temp.uuid_semilla('compra-item-1'), pg_temp.uuid_semilla('compra-1'),
   pg_temp.uuid_semilla('insumo-1'), 'Lámpara LED 9W', 40, 95),
  (pg_temp.uuid_semilla('compra-item-2'), pg_temp.uuid_semilla('compra-2'),
   pg_temp.uuid_semilla('insumo-2'), 'Tubo LED 18W', 20, 210),
  (pg_temp.uuid_semilla('compra-item-3'), pg_temp.uuid_semilla('compra-3'),
   null, 'Pintura de hall y escalera (materiales y mano de obra)', 1, 38500),
  (pg_temp.uuid_semilla('compra-item-4'), pg_temp.uuid_semilla('compra-4'),
   pg_temp.uuid_semilla('insumo-8'), 'Canilla monocomando', 6, 650),
  (pg_temp.uuid_semilla('compra-item-5'), pg_temp.uuid_semilla('compra-5'),
   pg_temp.uuid_semilla('insumo-5'), 'Limpiador multiuso 5 L', 12, 420),
  (pg_temp.uuid_semilla('compra-item-6'), pg_temp.uuid_semilla('compra-6'),
   pg_temp.uuid_semilla('insumo-7'), 'Bolsas de residuos x30', 30, 140),
  (pg_temp.uuid_semilla('compra-item-7'), pg_temp.uuid_semilla('compra-7'),
   pg_temp.uuid_semilla('insumo-3'), 'Cinta aisladora', 25, 60),
  (pg_temp.uuid_semilla('compra-item-8'), pg_temp.uuid_semilla('compra-8'),
   pg_temp.uuid_semilla('insumo-6'), 'Hipoclorito 5 L', 16, 180),
  (pg_temp.uuid_semilla('compra-item-9'), pg_temp.uuid_semilla('compra-9'),
   pg_temp.uuid_semilla('insumo-9'), 'Flexible 40 cm', 10, 190)
on conflict (id) do nothing;

insert into public.presupuestos
  (id, compra_id, proveedor_id, numero, monto_total, fecha, validez_hasta, estado)
values
  (pg_temp.uuid_semilla('presupuesto-2'), pg_temp.uuid_semilla('compra-2'),
   pg_temp.uuid_semilla('proveedor-1'), 'P-2001', 4200, '2026-12-15', '2027-01-15', 'Presentado'),
  (pg_temp.uuid_semilla('presupuesto-3a'), pg_temp.uuid_semilla('compra-3'),
   pg_temp.uuid_semilla('proveedor-5'), 'P-3001', 38500, '2026-12-10', '2027-01-10', 'Presentado'),
  (pg_temp.uuid_semilla('presupuesto-3b'), pg_temp.uuid_semilla('compra-3'),
   pg_temp.uuid_semilla('proveedor-3'), 'P-3002', 40200, '2026-12-12', '2027-01-12', 'Presentado'),
  (pg_temp.uuid_semilla('presupuesto-4'), pg_temp.uuid_semilla('compra-4'),
   pg_temp.uuid_semilla('proveedor-3'), 'P-4001', 3900, '2026-12-01', '2027-01-01', 'Aprobado'),
  (pg_temp.uuid_semilla('presupuesto-5'), pg_temp.uuid_semilla('compra-5'),
   pg_temp.uuid_semilla('proveedor-2'), 'P-5001', 5040, '2026-12-02', '2027-01-02', 'Aprobado'),
  (pg_temp.uuid_semilla('presupuesto-6'), pg_temp.uuid_semilla('compra-6'),
   pg_temp.uuid_semilla('proveedor-2'), 'P-6001', 4200, '2026-11-20', '2026-12-20', 'Aprobado'),
  (pg_temp.uuid_semilla('presupuesto-7'), pg_temp.uuid_semilla('compra-7'),
   pg_temp.uuid_semilla('proveedor-1'), 'P-7001', 1500, '2026-11-18', '2026-12-18', 'Aprobado'),
  (pg_temp.uuid_semilla('presupuesto-8'), pg_temp.uuid_semilla('compra-8'),
   pg_temp.uuid_semilla('proveedor-2'), 'P-8001', 2880, '2026-11-15', '2026-12-15', 'Aprobado'),
  (pg_temp.uuid_semilla('presupuesto-9'), pg_temp.uuid_semilla('compra-9'),
   pg_temp.uuid_semilla('proveedor-3'), 'P-9001', 1900, '2026-11-10', '2026-12-10', 'Aprobado')
on conflict (id) do nothing;

insert into public.recepciones_compra (id, compra_id, fecha, remito)
values
  (pg_temp.uuid_semilla('recepcion-6'), pg_temp.uuid_semilla('compra-6'),
   '2026-12-05', 'R-6001'),
  (pg_temp.uuid_semilla('recepcion-7'), pg_temp.uuid_semilla('compra-7'),
   '2026-11-25', 'R-7001'),
  (pg_temp.uuid_semilla('recepcion-8'), pg_temp.uuid_semilla('compra-8'),
   '2026-11-22', 'R-8001'),
  (pg_temp.uuid_semilla('recepcion-9'), pg_temp.uuid_semilla('compra-9'),
   '2026-11-17', 'R-9001')
on conflict (id) do nothing;

-- Compra 6 recibida parcial (12 de 30); 7, 8 y 9 completas.
insert into public.recepcion_items (id, recepcion_id, compra_item_id, cantidad, costo_unitario)
select pg_temp.uuid_semilla('recepcion-item-' || t.n),
       pg_temp.uuid_semilla('recepcion-' || t.n),
       pg_temp.uuid_semilla('compra-item-' || t.n), t.cantidad, t.costo
  from (values (6,12,140),(7,25,60),(8,16,180),(9,10,190)) as t(n, cantidad, costo)
 where not exists (
   select 1 from public.recepcion_items ri
    where ri.id = pg_temp.uuid_semilla('recepcion-item-' || t.n));

update public.compras c
   set estado = t.estado, proveedor_id = t.proveedor_id,
       monto_aprobado = t.monto_aprobado,
       aprobada_en = case when t.monto_aprobado is not null then now() end,
       fecha_orden = t.fecha_orden
  from (values
    (2, 'Presupuestando'::public.estado_compra, null::uuid, null::numeric, null::date),
    (3, 'Esperando aprobación'::public.estado_compra, null, null, null),
    (4, 'Aprobada'::public.estado_compra, pg_temp.uuid_semilla('proveedor-3'), 3900::numeric, date '2026-12-03'),
    (5, 'Ordenada'::public.estado_compra, pg_temp.uuid_semilla('proveedor-2'), 5040, date '2026-12-04'),
    (6, 'Recibida parcial'::public.estado_compra, pg_temp.uuid_semilla('proveedor-2'), 4200, date '2026-11-24'),
    (7, 'Recibida'::public.estado_compra, pg_temp.uuid_semilla('proveedor-1'), 1500, date '2026-11-20'),
    (8, 'Facturada'::public.estado_compra, pg_temp.uuid_semilla('proveedor-2'), 2880, date '2026-11-17'),
    (9, 'Cerrada'::public.estado_compra, pg_temp.uuid_semilla('proveedor-3'), 1900, date '2026-11-12')
  ) as t(n, estado, proveedor_id, monto_aprobado, fecha_orden)
 where c.id = pg_temp.uuid_semilla('compra-' || t.n)
   and c.estado is distinct from t.estado;

-- Facturas: +8 % aprobada sin nueva aprobación; +15 % pendiente.
insert into public.facturas_proveedor
  (id, proveedor_id, compra_id, numero, fecha, monto,
   monto_presupuesto_aprobado, estado)
values
  (pg_temp.uuid_semilla('factura-8'), pg_temp.uuid_semilla('proveedor-2'),
   pg_temp.uuid_semilla('compra-8'), 'F-8001', '2026-11-28', 3110.40, 2880, 'Aprobada'),
  (pg_temp.uuid_semilla('factura-9'), pg_temp.uuid_semilla('proveedor-3'),
   pg_temp.uuid_semilla('compra-9'), 'F-9001', '2026-11-20', 1900, 1900, 'Pagada')
on conflict (id) do nothing;

insert into public.facturas_proveedor
  (id, proveedor_id, orden_id, numero, fecha, monto,
   monto_presupuesto_aprobado, estado)
select pg_temp.uuid_semilla('factura-orden-2'), o.proveedor_id, o.id,
       'F-ORD-2', date '2026-09-25',
       round(o.monto_presupuesto_aprobado * 1.15, 2),
       o.monto_presupuesto_aprobado, 'Pendiente aprobación'
  from public.ordenes_trabajo o
 where o.id = pg_temp.uuid_semilla('orden-2')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- Gastos, liquidación Rambla Norte (3 cerrados + 1 abierto) y fondo
-- ---------------------------------------------------------------------------
do $$
declare
  v_mes integer;
  v_periodo date;
begin
  for v_mes in 0..3 loop
    v_periodo := date '2026-09-01' + (v_mes || ' months')::interval;
    insert into public.gastos_edificio
      (id, edificio_id, tipo, descripcion, monto, fecha,
       periodo_original, periodo_imputacion)
    values
      (pg_temp.uuid_semilla('gasto-sueldo-porteria-' || v_mes),
       pg_temp.uuid_semilla('edificio-rambla-norte'), 'sueldo',
       'Sueldo portería', 68000 + v_mes * 1000, v_periodo + 27, v_periodo, v_periodo),
      (pg_temp.uuid_semilla('gasto-sueldo-limpieza-' || v_mes),
       pg_temp.uuid_semilla('edificio-rambla-norte'), 'sueldo',
       'Sueldo limpieza', 27000 + v_mes * 500, v_periodo + 27, v_periodo, v_periodo),
      (pg_temp.uuid_semilla('gasto-servicio-ute-' || v_mes),
       pg_temp.uuid_semilla('edificio-rambla-norte'), 'servicio',
       'UTE espacios comunes', 18500 + v_mes * 400, v_periodo + 18, v_periodo, v_periodo),
      (pg_temp.uuid_semilla('gasto-servicio-ose-' || v_mes),
       pg_temp.uuid_semilla('edificio-rambla-norte'), 'servicio',
       'OSE agua común', 9200 + v_mes * 200, v_periodo + 20, v_periodo, v_periodo),
      (pg_temp.uuid_semilla('gasto-servicio-ascensor-' || v_mes),
       pg_temp.uuid_semilla('edificio-rambla-norte'), 'servicio',
       'Mantenimiento de ascensores', 14500, v_periodo + 15, v_periodo, v_periodo)
    on conflict (id) do nothing;
  end loop;
end;
$$;

do $$
declare
  v_mes integer;
  v_periodo date;
  v_liq_id uuid;
  v_edificio_id uuid := pg_temp.uuid_semilla('edificio-rambla-norte');
  v_ordenes numeric; v_sueldos numeric; v_servicios numeric;
  v_subtotal numeric; v_fondo numeric; v_total numeric;
begin
  for v_mes in 0..3 loop
    v_periodo := date '2026-09-01' + (v_mes || ' months')::interval;
    v_liq_id := pg_temp.uuid_semilla('liquidacion-rambla-' || to_char(v_periodo, 'YYYY-MM'));
    if v_mes = 3 then
      insert into public.liquidaciones (id, edificio_id, periodo, estado)
      values (v_liq_id, v_edificio_id, v_periodo, 'Abierta')
      on conflict (id) do nothing;
      continue;
    end if;

    select coalesce(sum(costo_total), 0) into v_ordenes
      from public.ordenes_trabajo
     where edificio_id = v_edificio_id and estado = 'Cerrada'
       and mes_liquidacion = v_periodo;
    select coalesce(sum(monto) filter (where tipo = 'sueldo'), 0),
           coalesce(sum(monto) filter (where tipo = 'servicio'), 0)
      into v_sueldos, v_servicios
      from public.gastos_edificio
     where edificio_id = v_edificio_id and periodo_imputacion = v_periodo;
    v_subtotal := v_ordenes + v_sueldos + v_servicios;
    v_fondo := round(v_subtotal * 0.10, 2);
    v_total := v_subtotal + v_fondo;

    insert into public.liquidaciones
      (id, edificio_id, periodo, estado, total_ordenes, total_sueldos,
       total_servicios, subtotal, monto_fondo_reserva, total)
    values (v_liq_id, v_edificio_id, v_periodo, 'Abierta', v_ordenes,
      v_sueldos, v_servicios, v_subtotal, v_fondo, v_total)
    on conflict (id) do nothing;

    insert into public.liquidacion_items
      (id, liquidacion_id, tipo, descripcion, monto, orden_id, fecha_gasto,
       periodo_original, es_gasto_tardio)
    select pg_temp.uuid_semilla('liq-item-orden-' || o.numero), v_liq_id,
           'orden', o.titulo, o.costo_total, o.id, o.fecha_fin,
           public.periodo_de_fecha(o.fecha_fin), false
      from public.ordenes_trabajo o
      join public.liquidaciones l on l.id = v_liq_id and l.estado = 'Abierta'
     where o.edificio_id = v_edificio_id and o.estado = 'Cerrada'
       and o.mes_liquidacion = v_periodo
    on conflict (id) do nothing;

    insert into public.liquidacion_items
      (id, liquidacion_id, tipo, descripcion, monto, gasto_id, fecha_gasto,
       periodo_original, es_gasto_tardio)
    select pg_temp.uuid_semilla('liq-item-gasto-' || g.id::text), v_liq_id,
           g.tipo::text::public.tipo_item_liquidacion, g.descripcion, g.monto,
           g.id, g.fecha, g.periodo_original, false
      from public.gastos_edificio g
      join public.liquidaciones l on l.id = v_liq_id and l.estado = 'Abierta'
     where g.edificio_id = v_edificio_id and g.periodo_imputacion = v_periodo
    on conflict (id) do nothing;

    insert into public.liquidacion_items
      (id, liquidacion_id, tipo, descripcion, monto)
    select pg_temp.uuid_semilla('liq-item-fondo-' || to_char(v_periodo, 'YYYY-MM')),
           v_liq_id, 'fondo_reserva', 'Fondo de reserva 10 %', v_fondo
      from public.liquidaciones l
     where l.id = v_liq_id and l.estado = 'Abierta'
    on conflict (id) do nothing;

    update public.ordenes_trabajo set liquidacion_id = v_liq_id
     where edificio_id = v_edificio_id and estado = 'Cerrada'
       and mes_liquidacion = v_periodo and liquidacion_id is null;
    update public.gastos_edificio set liquidacion_id = v_liq_id
     where edificio_id = v_edificio_id and periodo_imputacion = v_periodo
       and liquidacion_id is null;

    insert into public.liquidacion_coeficientes
      (liquidacion_id, unidad_id, coeficiente_congelado, monto_asignado)
    select v_liq_id, r.unidad_id, r.coeficiente, r.monto
      from public.liquidaciones l
      cross join lateral (
        select array_agg(id order by id) as ids,
               array_agg(coeficiente order by id) as coeficientes
          from public.unidades
         where edificio_id = v_edificio_id and activa
      ) u
      cross join lateral public.repartir_por_coeficientes(
        v_total, u.ids, u.coeficientes) r
     where l.id = v_liq_id and l.estado = 'Abierta'
    on conflict (liquidacion_id, unidad_id) do nothing;

    insert into public.cargos_unidad
      (id, liquidacion_id, unidad_id, responsable_ocupante_id, periodo,
       monto_original, saldo, fecha_vencimiento)
    select pg_temp.uuid_semilla(
             'cargo-' || to_char(v_periodo, 'YYYY-MM') || '-' || lc.unidad_id::text),
           v_liq_id, lc.unidad_id, resp.id, v_periodo,
           lc.monto_asignado, lc.monto_asignado,
           public.fecha_vencimiento(v_periodo)
      from public.liquidacion_coeficientes lc
      left join lateral (
        select uo.id from public.unidad_ocupantes uo
         where uo.unidad_id = lc.unidad_id and uo.activo and uo.hasta is null
           and uo.es_responsable_pago limit 1
      ) resp on true
     where lc.liquidacion_id = v_liq_id
    on conflict (id) do nothing;

    update public.liquidaciones
       set estado = 'Cerrada',
           cerrada_en = (v_periodo + interval '1 month' + interval '5 days')::timestamptz
     where id = v_liq_id and estado = 'Abierta';
  end loop;
end;
$$;

-- Fondo de reserva: saldos iniciales, aportes de los 3 cierres y un uso.
-- Rambla Norte y Patio Azul quedan bajo el piso de 40000 (alerta).
insert into public.fondo_reserva_movimientos
  (id, edificio_id, tipo, monto, fecha, descripcion)
select pg_temp.uuid_semilla('fondo-inicial-' || t.slug),
       pg_temp.uuid_semilla('edificio-' || t.slug), 'inicial', t.monto,
       date '2026-09-01', 'Saldo inicial de semilla'
  from (values ('rambla-norte', 26000), ('plaza-chica', 58000),
               ('los-platanos', 47000), ('patio-azul', 32000)) as t(slug, monto)
 where not exists (
   select 1 from public.fondo_reserva_movimientos f
    where f.edificio_id = pg_temp.uuid_semilla('edificio-' || t.slug)
      and f.tipo = 'inicial');

insert into public.fondo_reserva_movimientos
  (id, edificio_id, liquidacion_id, tipo, monto, fecha, descripcion)
select pg_temp.uuid_semilla('fondo-aporte-' || to_char(l.periodo, 'YYYY-MM')),
       l.edificio_id, l.id, 'aporte', l.monto_fondo_reserva,
       (l.periodo + interval '1 month' + interval '5 days')::date,
       'Aporte de la liquidación ' || to_char(l.periodo, 'YYYY-MM')
  from public.liquidaciones l
 where l.edificio_id = pg_temp.uuid_semilla('edificio-rambla-norte')
   and l.estado = 'Cerrada'
   and not exists (
     select 1 from public.fondo_reserva_movimientos f
      where f.liquidacion_id = l.id and f.tipo = 'aporte');

insert into public.fondo_reserva_movimientos
  (id, edificio_id, tipo, monto, fecha, descripcion)
select pg_temp.uuid_semilla('fondo-uso-rambla'),
       pg_temp.uuid_semilla('edificio-rambla-norte'), 'uso', -48000,
       date '2026-11-18', 'Reparación mayor de ascensor (semilla)'
 where not exists (
   select 1 from public.fondo_reserva_movimientos f
    where f.id = pg_temp.uuid_semilla('fondo-uso-rambla'));

-- Un cierre detallado de ejemplo (noviembre); setiembre y octubre son
-- históricos de semilla sin registro de cierre detallado.
insert into public.cierres_liquidacion
  (id, liquidacion_id, total, cantidad_unidades, resumen, creado_en)
select pg_temp.uuid_semilla('cierre-rambla-2026-11'), l.id, l.total, 24,
       jsonb_build_object('ordenes', l.total_ordenes, 'sueldos', l.total_sueldos,
         'servicios', l.total_servicios, 'fondo_reserva', l.monto_fondo_reserva,
         'periodo', l.periodo, 'origen', 'semilla'),
       l.cerrada_en
  from public.liquidaciones l
 where l.id = pg_temp.uuid_semilla('liquidacion-rambla-2026-11')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- Pagos (140, recibo 0001 en adelante)
-- 52 cargos pagos en 2 cuotas, 8 en 3 cuotas y 12 parciales (4 por mes).
-- Los parciales de setiembre quedan Morosa al 2026-12-22.
-- ---------------------------------------------------------------------------
do $$
declare
  v_cargo record;
  v_recibo integer := 0;
  v_cuotas numeric[];
  v_fechas date[];
  v_k integer;
  v_monto numeric;
  v_pago_id uuid;
begin
  for v_cargo in
    select c.*, row_number() over (
             partition by c.periodo order by u.codigo) as rn
      from public.cargos_unidad c
      join public.unidades u on u.id = c.unidad_id
     where c.periodo in (date '2026-09-01', date '2026-10-01', date '2026-11-01')
       and c.liquidacion_id in (
       select id from public.liquidaciones
        where edificio_id = pg_temp.uuid_semilla('edificio-rambla-norte')
          and estado = 'Cerrada')
     order by c.periodo, u.codigo
  loop
    if v_cargo.rn in (3, 9, 15, 21) then
      v_cuotas := array[round(v_cargo.monto_original * 0.40, 2)];
      v_fechas := array[v_cargo.fecha_vencimiento + 12];
    elsif v_cargo.rn in (1, 2)
          or (v_cargo.rn = 4 and v_cargo.periodo <> date '2026-10-01') then
      v_cuotas := array[round(v_cargo.monto_original * 0.40, 2),
                        round(v_cargo.monto_original * 0.40, 2),
                        v_cargo.monto_original
                          - 2 * round(v_cargo.monto_original * 0.40, 2)];
      v_fechas := array[v_cargo.fecha_vencimiento - 7,
                        v_cargo.fecha_vencimiento - 3,
                        v_cargo.fecha_vencimiento - 1];
    else
      v_cuotas := array[round(v_cargo.monto_original * 0.50, 2),
                        v_cargo.monto_original
                          - round(v_cargo.monto_original * 0.50, 2)];
      v_fechas := array[v_cargo.fecha_vencimiento - 5,
                        v_cargo.fecha_vencimiento - 1];
    end if;

    for v_k in 1..cardinality(v_cuotas) loop
      v_recibo := v_recibo + 1;
      v_monto := v_cuotas[v_k];
      v_pago_id := pg_temp.uuid_semilla('pago-' || v_recibo);
      insert into public.pagos
        (id, numero_recibo, unidad_id, pagador_ocupante_id, fecha, monto,
         medio, referencia)
      values (v_pago_id, v_recibo, v_cargo.unidad_id,
        v_cargo.responsable_ocupante_id, v_fechas[v_k], v_monto,
        (array['transferencia','débito','efectivo'])[(v_recibo - 1) % 3 + 1],
        'SEMILLA-' || lpad(v_recibo::text, 4, '0'))
      on conflict (id) do nothing;
      insert into public.pago_aplicaciones
        (id, pago_id, cargo_id, monto_recargo, monto_capital, orden_imputacion)
      select pg_temp.uuid_semilla('pago-aplicacion-' || v_recibo),
             v_pago_id, v_cargo.id, 0, v_monto, 1
       where not exists (
         select 1 from public.pago_aplicaciones pa where pa.pago_id = v_pago_id);
    end loop;
  end loop;
end;
$$;

-- Recargo devengado y morosidad de los parciales, al 2026-12-22.
do $$
begin
  perform set_config('app.en_calculo_recargo', '1', true);
  update public.cargos_unidad
     set recargo_pendiente = public.calcular_recargo(
           saldo, fecha_vencimiento, date '2026-12-22'),
         ultimo_calculo_recargo = date '2026-12-22',
         estado = case
           when saldo + public.calcular_recargo(
                  saldo, fecha_vencimiento, date '2026-12-22') <= 0
             then 'Pagada'::public.estado_cargo
           when fecha_vencimiento < date '2026-10-22'
             then 'Morosa'::public.estado_cargo
           when saldo < monto_original then 'Parcial'::public.estado_cargo
           else 'Pendiente'::public.estado_cargo end
   where saldo > 0;
  perform set_config('app.en_calculo_recargo', '', true);
end;
$$;

-- ---------------------------------------------------------------------------
-- Trazabilidad de ejemplo: 6 comandos, 2 propuestas
-- ---------------------------------------------------------------------------
insert into public.comandos
  (id, tipo, entidad_tipo, entidad_id, payload, payload_hash,
   revision_esperada, revision_resultante, estado, resultado,
   error_codigo, error_detalle, resuelto_en)
select pg_temp.uuid_semilla('comando-' || t.n), t.tipo, t.entidad_tipo,
       t.entidad_id, t.payload, privado.hash_payload(t.tipo, t.payload),
       t.revision_esperada, t.revision_resultante, t.estado, t.resultado,
       t.error_codigo, t.error_detalle, now()
  from (values
    (1, 'crear_pedido', 'pedidos', pg_temp.uuid_semilla('pedido-1'),
     '{"titulo":"Lámpara quemada en hall"}'::jsonb, null::integer, 1,
     'aplicado'::public.estado_comando, '{"ok":true}'::jsonb, null::text, null::text),
    (2, 'registrar_salida_stock', 'ordenes_trabajo', pg_temp.uuid_semilla('orden-23'),
     '{"cantidad":3}'::jsonb, 1, 2, 'aplicado', '{"ok":true,"cantidad_faltante":2}'::jsonb,
     null, null),
    (3, 'aprobar_compra', 'compras', pg_temp.uuid_semilla('compra-4'),
     '{"monto":3900}'::jsonb, 1, 2, 'aplicado', '{"ok":true}'::jsonb, null, null),
    (4, 'registrar_pago', 'pagos', pg_temp.uuid_semilla('pago-1'),
     '{"medio":"transferencia"}'::jsonb, null, null, 'aplicado',
     '{"ok":true,"numero_recibo":"0001"}'::jsonb, null, null),
    (5, 'cerrar_liquidacion', 'liquidaciones',
     pg_temp.uuid_semilla('liquidacion-rambla-2026-11'),
     '{"periodo":"2026-11-01"}'::jsonb, 1, 2, 'aplicado', '{"ok":true}'::jsonb,
     null, null),
    (6, 'cambiar_estado_orden', 'ordenes_trabajo', pg_temp.uuid_semilla('orden-15'),
     '{"estado":"En curso"}'::jsonb, 1, null, 'rechazado',
     '{"ok":false,"codigo":"40001"}'::jsonb, '40001',
     'revisión esperada 1 pero la entidad está en revisión 2')
  ) as t(n, tipo, entidad_tipo, entidad_id, payload, revision_esperada,
         revision_resultante, estado, resultado, error_codigo, error_detalle)
on conflict (id) do nothing;

insert into public.propuestas
  (id, tipo, titulo, descripcion, entidad_tipo, entidad_id, edificio_id,
   payload, estado, resuelta_en, motivo_resolucion)
values
  (pg_temp.uuid_semilla('propuesta-ajuste-1'), 'ajuste_liquidacion',
   'Ajuste por gasto tardío de noviembre',
   'Factura de service que llegó después del cierre de noviembre: '
     || 'se propone imputarla como ajuste en diciembre.',
   'liquidaciones', pg_temp.uuid_semilla('liquidacion-rambla-2026-11'),
   pg_temp.uuid_semilla('edificio-rambla-norte'),
   '{"monto":3500,"periodo_imputacion":"2026-12-01","tipo_gasto":"ajuste"}'::jsonb,
   'pendiente', null, null),
  (pg_temp.uuid_semilla('propuesta-rechazada-1'), 'cambio_proveedor',
   'Cambiar proveedor de limpieza',
   'Propuesta de ejemplo rechazada por administración.',
   'proveedores', pg_temp.uuid_semilla('proveedor-2'),
   pg_temp.uuid_semilla('edificio-rambla-norte'),
   '{"proveedor_actual":"proveedor-2"}'::jsonb,
   'rechazada', now(), 'Se mantiene el proveedor actual hasta fin de contrato.')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- Usuarios de prueba: vincular perfiles si ya fueron creados en Auth.
-- Sin contraseñas en la semilla; el rol no se elige en registro público.
--   administracion@inmobiliaria-rios.test  -> administracion
--   compras@inmobiliaria-rios.test         -> compras
--   encargado.rambla@inmobiliaria-rios.test-> encargado (Rambla Norte)
--   proveedor.electricidad@inmobiliaria-rios.test -> proveedor (ElectroSur)
--   copropietario@inmobiliaria-rios.test   -> copropietario (Rambla Norte 101)
--   inquilino@inmobiliaria-rios.test       -> inquilino (Rambla Norte 102)
-- ---------------------------------------------------------------------------
insert into public.perfiles
  (id, email, nombre, rol, activo, edificio_principal_id, proveedor_id)
select u.id, u.email, t.nombre, t.rol, true,
       case when t.rol = 'encargado'
            then pg_temp.uuid_semilla('edificio-rambla-norte') end,
       case when t.rol = 'proveedor'
            then pg_temp.uuid_semilla('proveedor-1') end
  from (values
    ('administracion@inmobiliaria-rios.test', 'Administración de prueba',
     'administracion'::public.rol_usuario),
    ('compras@inmobiliaria-rios.test', 'Compras de prueba', 'compras'),
    ('encargado.rambla@inmobiliaria-rios.test', 'Encargado Rambla de prueba',
     'encargado'),
    ('proveedor.electricidad@inmobiliaria-rios.test', 'Proveedor electricidad de prueba',
     'proveedor'),
    ('copropietario@inmobiliaria-rios.test', 'Copropietario de prueba',
     'copropietario'),
    ('inquilino@inmobiliaria-rios.test', 'Inquilino de prueba', 'inquilino')
  ) as t(email, nombre, rol)
  join auth.users u on lower(u.email) = t.email
on conflict (id) do update
  set email = excluded.email, nombre = excluded.nombre, rol = excluded.rol,
      activo = true, edificio_principal_id = excluded.edificio_principal_id,
      proveedor_id = excluded.proveedor_id;

insert into public.encargados_edificios (perfil_id, edificio_id)
select p.id, pg_temp.uuid_semilla('edificio-rambla-norte')
  from public.perfiles p
 where lower(p.email) = 'encargado.rambla@inmobiliaria-rios.test'
on conflict (perfil_id, edificio_id) do update set activo = true;

update public.unidad_ocupantes uo
   set perfil_id = p.id
  from public.perfiles p
 where lower(p.email) = 'copropietario@inmobiliaria-rios.test'
   and uo.id = pg_temp.uuid_semilla('propietario-rambla-norte-1')
   and uo.perfil_id is distinct from p.id;

update public.unidad_ocupantes uo
   set perfil_id = p.id
  from public.perfiles p
 where lower(p.email) = 'inquilino@inmobiliaria-rios.test'
   and uo.id = pg_temp.uuid_semilla('inquilino-rambla-norte-2')
   and uo.perfil_id is distinct from p.id;

update public.ordenes_trabajo o
   set encargado_perfil_id = p.id
  from public.perfiles p
 where lower(p.email) = 'encargado.rambla@inmobiliaria-rios.test'
   and o.edificio_id = pg_temp.uuid_semilla('edificio-rambla-norte')
   and o.encargado_perfil_id is null;

update public.pedidos pd
   set solicitante_perfil_id = p.id
  from public.perfiles p
 where lower(p.email) = 'copropietario@inmobiliaria-rios.test'
   and pd.id = pg_temp.uuid_semilla('pedido-1')
   and pd.solicitante_perfil_id is null;

-- Secuencias al día tras los números explícitos de la semilla.
select setval(pg_get_serial_sequence('public.pedidos', 'numero'),
              (select max(numero) from public.pedidos));
select setval(pg_get_serial_sequence('public.ordenes_trabajo', 'numero'),
              (select max(numero) from public.ordenes_trabajo));
select setval(pg_get_serial_sequence('public.compras', 'numero'),
              (select max(numero) from public.compras));
select setval(pg_get_serial_sequence('public.pagos', 'numero_recibo'),
              (select max(numero_recibo) from public.pagos));

commit;

-- >>> supabase/tests/verificacion.sql

-- Verificación posterior a migraciones + seed.sql.
-- Uso: psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/verificacion.sql
-- Falla con excepción si algún conteo o regla no se cumple.

do $$
declare
  v_count integer;
  v_monto numeric;
  v_reparto numeric[];
begin
  -- Conteos de la semilla
  select count(*) into v_count from public.edificios;
  if v_count <> 4 then raise exception 'edificios: % (esperado 4)', v_count; end if;
  select count(*) into v_count from public.unidades where activa;
  if v_count <> 62 then raise exception 'unidades: % (esperado 62)', v_count; end if;
  select count(*) into v_count from public.insumos;
  if v_count <> 18 then raise exception 'insumos: % (esperado 18)', v_count; end if;
  select count(*) into v_count from public.proveedores;
  if v_count <> 6 then raise exception 'proveedores: % (esperado 6)', v_count; end if;
  select count(*) into v_count from public.pedidos;
  if v_count <> 35 then raise exception 'pedidos: % (esperado 35)', v_count; end if;
  select count(*) into v_count from public.ordenes_trabajo;
  if v_count <> 28 then raise exception 'órdenes: % (esperado 28)', v_count; end if;
  select count(*) into v_count from public.compras;
  if v_count <> 9 then raise exception 'compras: % (esperado 9)', v_count; end if;
  select count(*) into v_count from public.liquidaciones where estado = 'Cerrada';
  if v_count <> 3 then raise exception 'liquidaciones cerradas: % (esperado 3)', v_count; end if;
  select count(*) into v_count from public.liquidaciones where estado = 'Abierta';
  if v_count <> 1 then raise exception 'liquidaciones abiertas: % (esperado 1)', v_count; end if;
  select count(*) into v_count from public.pagos;
  if v_count <> 140 then raise exception 'pagos: % (esperado 140)', v_count; end if;
  select min(numero_recibo) into v_count from public.pagos;
  if v_count <> 1 then raise exception 'primer recibo: % (esperado 1 = 0001)', v_count; end if;
  select count(*) into v_count from public.comandos where estado = 'aplicado';
  if v_count <> 5 then raise exception 'comandos aplicados: % (esperado 5)', v_count; end if;
  select count(*) into v_count from public.comandos where estado = 'rechazado';
  if v_count <> 1 then raise exception 'comandos rechazados: % (esperado 1)', v_count; end if;
  select count(*) into v_count from public.propuestas;
  if v_count <> 2 then raise exception 'propuestas: % (esperado 2)', v_count; end if;
  select count(*) into v_count from public.cierres_liquidacion;
  if v_count <> 1 then raise exception 'cierres detallados: % (esperado 1)', v_count; end if;

  -- Coeficientes por edificio suman 100 y unidades por edificio
  if exists (select 1 from public.coeficientes_por_edificio where not suma_correcta) then
    raise exception 'hay edificios cuyos coeficientes no suman 100';
  end if;
  select count(*) into v_count
    from public.unidades u join public.edificios e on e.id = u.edificio_id
   where e.codigo = 'RAMBLA-NORTE';
  if v_count <> 24 then raise exception 'Rambla Norte: % unidades (esperado 24)', v_count; end if;

  -- Reparto de cada liquidación cerrada suma exactamente el total
  if exists (
    select 1 from public.liquidacion_resumen
     where estado = 'Cerrada' and suma_reparto <> total
  ) then
    raise exception 'el reparto de una liquidación cerrada no suma el total';
  end if;

  -- Fixture de reparto: 100 entre 3 coeficientes iguales
  select array_agg(monto order by unidad_id) into v_reparto
    from public.repartir_por_coeficientes(
      100,
      array['00000000-0000-4000-8000-000000000001',
            '00000000-0000-4000-8000-000000000002',
            '00000000-0000-4000-8000-000000000003']::uuid[],
      array[33.333333, 33.333333, 33.333333]::numeric[]);
  if v_reparto <> array[33.34, 33.33, 33.33]::numeric[] then
    raise exception 'fixture de reparto: % (esperado 33.34, 33.33, 33.33)', v_reparto;
  end if;

  -- Stock nunca negativo y salidas atadas a orden
  if exists (select 1 from public.insumos where stock_actual < 0) then
    raise exception 'hay stock negativo';
  end if;
  if exists (select 1 from public.movimientos_stock
              where tipo in ('salida', 'ajuste_salida') and orden_id is null) then
    raise exception 'hay salidas de stock sin orden';
  end if;

  -- Morosidad: parciales de setiembre (vencimiento 2026-10-10) son Morosa
  select count(*) into v_count from public.cargos_unidad where estado = 'Morosa';
  if v_count <> 4 then raise exception 'cargos morosos: % (esperado 4)', v_count; end if;

  -- Fondo de reserva: Rambla Norte y Patio Azul bajo el piso de 40000
  select count(*) into v_count from public.fondo_reserva_alertas where alerta_bajo_piso;
  if v_count <> 2 then raise exception 'edificios bajo el piso del fondo: % (esperado 2)', v_count; end if;

  -- RLS activado en todas las tablas públicas
  select count(*) into v_count
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity;
  if v_count <> 0 then
    raise exception 'hay % tablas públicas sin RLS', v_count;
  end if;

  raise notice 'Verificación OK: conteos, coeficientes, reparto, stock, morosidad, fondo y RLS.';
end;
$$;
