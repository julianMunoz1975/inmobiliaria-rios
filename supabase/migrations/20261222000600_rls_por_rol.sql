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
