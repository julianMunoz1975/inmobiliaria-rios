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
