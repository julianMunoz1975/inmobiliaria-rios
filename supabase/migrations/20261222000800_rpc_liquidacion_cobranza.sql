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
