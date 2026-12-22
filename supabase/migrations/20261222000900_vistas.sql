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
