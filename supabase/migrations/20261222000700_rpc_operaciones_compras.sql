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
