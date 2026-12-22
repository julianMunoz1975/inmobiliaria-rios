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
