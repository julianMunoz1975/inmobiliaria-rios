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
