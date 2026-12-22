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
