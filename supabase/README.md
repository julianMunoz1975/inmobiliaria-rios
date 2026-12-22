# Supabase — Inmobiliaria Ríos

Base de datos para la app React + Tailwind + Supabase (Uruguay, español
rioplatense, moneda UYU). Solo contiene la capa `supabase/`: migraciones,
semilla, configuración local y verificación. **No se usa `service_role` en la
aplicación**: el frontend usa la clave pública (`anon`/`publishable`) con
sesión de usuario, RLS por rol y RPC transaccionales.

## Estructura

| Archivo | Contenido |
|---|---|
| `migrations/20261222000100_base_perfiles_edificios.sql` | Roles, estados del briefing, edificios, proveedores, perfiles, unidades, ocupantes (propietario/inquilino), encargados |
| `migrations/20261222000200_pedidos_ordenes_deposito.sql` | Preventivas, pedidos, órdenes, insumos, materiales, solicitudes de compra, movimientos de stock |
| `migrations/20261222000300_compras_proveedores.sql` | Compras, ítems, presupuestos, recepciones (parciales), facturas de proveedor |
| `migrations/20261222000400_liquidacion_cobranza_fondo.sql` | Gastos, liquidación mensual, coeficientes congelados, cargos, pagos/recibos, fondo de reserva, cierres |
| `migrations/20261222000500_trazabilidad_comandos_propuestas.sql` | Comandos idempotentes, eventos append-only, propuestas |
| `migrations/20261222000600_rls_por_rol.sql` | RLS en todas las tablas + permisos |
| `migrations/20261222000700_rpc_operaciones_compras.sql` | RPC de pedidos, órdenes, depósito y compras |
| `migrations/20261222000800_rpc_liquidacion_cobranza.sql` | RPC de liquidación, cobranza, fondo y propuestas |
| `migrations/20261222000900_vistas.sql` | Vistas de lectura con `security_invoker` |
| `seed.sql` | Datos ficticios idempotentes (ver conteos abajo) |
| `tests/verificacion.sql` | Aserciones post-semilla |
| `config.toml` | Configuración local; registro público deshabilitado |

## Puesta en marcha

Local (Supabase CLI):

```bash
supabase start
supabase db reset        # aplica migraciones + seed.sql
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/verificacion.sql
```

Proyecto alojado (`inmobiliaria-rios`, `sa-east-1`,
`https://zsmzszmvnuuobsveidck.supabase.co`): pegar
`instalar-en-sql-editor.sql` en el SQL Editor y ejecutar una vez, o vincular
y empujar migraciones (`supabase link`, `supabase db push`) y ejecutar
`usuarios_prueba.sql` + `seed.sql`. La semilla es idempotente: volver a
ejecutarla no duplica conteos.

## Usuarios y roles

El rol vive en `public.perfiles.rol` y **nunca** se toma de
`user_metadata` (un alta pública podría falsificarlo). Al crear un usuario en
Auth, un trigger crea su perfil con `rol = null` y `activo = false`: sin
acceso hasta que administración lo activa con la RPC
`asignar_rol_usuario` o SQL de administración. El registro público está
deshabilitado en `config.toml`; si se habilita, el rol sigue sin ser elegible.

Usuarios de prueba: los crea `usuarios_prueba.sql` ya confirmados, con
contraseña de prueba **`Prueba2026!`** para todas (cuentas sintéticas de
demostración; sin confirmación ni recuperación por correo). Ejecutarlo antes
de `seed.sql` para que la semilla vincule perfil, rol y relaciones. Todo junto
está en `instalar-en-sql-editor.sql` (migraciones + usuarios + seed +
verificación), listo para pegar en el SQL Editor del panel.

| Email | Rol | Vínculo en la semilla |
|---|---|---|
| `administracion@inmobiliaria-rios.test` | `administracion` | — |
| `compras@inmobiliaria-rios.test` | `compras` | — |
| `encargado.rambla@inmobiliaria-rios.test` | `encargado` | Rambla Norte |
| `proveedor.electricidad@inmobiliaria-rios.test` | `proveedor` | ElectroSur (electricidad) |
| `copropietario@inmobiliaria-rios.test` | `copropietario` | Rambla Norte unidad 101 |
| `inquilino@inmobiliaria-rios.test` | `inquilino` | Rambla Norte unidad 102 (responsable de pago) |

Asignación manual equivalente (SQL Editor, como administración):

```sql
update public.perfiles
   set rol = 'encargado', activo = true,
       edificio_principal_id = (select id from public.edificios where codigo = 'RAMBLA-NORTE')
 where lower(email) = 'encargado.rambla@inmobiliaria-rios.test';
insert into public.encargados_edificios (perfil_id, edificio_id)
select id, edificio_principal_id from public.perfiles
 where lower(email) = 'encargado.rambla@inmobiliaria-rios.test'
on conflict do nothing;
```

## Seguridad (RLS por rol)

RLS activado en las 31 tablas públicas; `anon` no tiene permisos. Lectura
autenticada siempre filtrada por políticas; escritura directa solo en
catálogos (edificios, unidades, ocupantes, proveedores, insumos,
preventivas, perfiles solo administración). El resto se muta por RPC.

- **administracion**: todo.
- **compras**: depósito (`insumos`, movimientos), compras, presupuestos,
  recepciones, facturas, proveedores y solicitudes de compra. No ve pedidos,
  órdenes ni cargos (la salida de stock se registra con el `orden_id` que
  trae la solicitud, o la registra el encargado/administración).
- **encargado**: pedidos, órdenes, unidades, cargos y liquidación de su
  edificio; stock en lectura.
- **proveedor**: solo sus órdenes, sus compras, sus presupuestos (no los de
  la competencia) y sus facturas.
- **copropietario / inquilino**: solo sus unidades, pedidos de su unidad,
  cargos y pagos de su unidad, y la liquidación de su edificio (coeficientes
  solo el propio). El responsable de pago puede ser el inquilino; el
  copropietario igual ve la deuda de su unidad.
- Sin rol activo: sin acceso a datos.

## Reglas de negocio implementadas

- **Depósito**: stock nunca negativo (check + bloqueo de fila); costo
  promedio ponderado recalculado en cada entrada y usado al valorizar
  salidas; toda salida va atada a una orden (`movimientos_stock.orden_id`
  obligatorio en salidas). Si falta stock, `registrar_salida_stock` entrega
  lo disponible, genera/suma la solicitud de compra y deja la orden en
  **Esperando material**.
- **Compras**: presupuesto obligatorio para aprobar; más de **25000 UYU**
  exige dos presupuestos de proveedores distintos y aprobación de
  administración (RPC + trigger). Recepción parcial permitida
  (`Recibida parcial`); al completarse, la solicitud pasa a `Cumplida` y la
  orden vuelve a `En curso`.
- **Proveedores**: factura hasta **+10 %** del presupuesto aprobado sin
  nueva aprobación; por encima queda `Pendiente aprobación` hasta que
  administración la aprueba. El cierre de orden exige conformidad del
  encargado del edificio (`dar_conformidad_orden` solo encargado; ni
  administración la reemplaza).
- **Liquidación edificio/mes**: órdenes cerradas del mes + sueldos +
  servicios + ajustes + **fondo de reserva 10 %**. Mes cerrado bloqueado
  (liquidación, ítems y coeficientes inmutables); el gasto tardío se imputa
  al mes siguiente abierto. Coeficientes congelados al cerrar; reparto con
  suma exacta al centésimo (trunca y reparte los centésimos que faltan por
  mayor coeficiente, mayor resto, id ascendente: 100 entre 3 coeficientes
  iguales = 33.34 / 33.33 / 33.33).
- **Fondo de reserva**: piso **40000 UYU** por edificio; la vista
  `fondo_reserva_alertas` marca `alerta_bajo_piso`. Bajar del piso alerta,
  no bloquea; el saldo nunca queda negativo.
- **Cobranza**: vencimiento **día 10** del mes siguiente al período
  liquidado; recargo **2 % mensual** prorrateado por días de atraso
  (simple, sobre capital); deuda con más de 2 meses de atraso = **Morosa**;
  `registrar_pago` imputa primero recargo y capital de la deuda más vieja.
  Recibo correlativo desde `0001` (vista `pagos_con_recibo`).
- **Preventivas**: frecuencias en días; `generar_pedidos_preventivos` crea
  pedidos de las vencidas y avanza la próxima fecha.
- **Estados**: pedidos `Nuevo / En revisión / Convertido en orden /
  Rechazado / Cancelado`; órdenes `Pendiente / Asignada / En curso /
  Esperando material / Esperando conformidad / Cerrada / Cancelada`;
  compras `Solicitud / Presupuestando / Esperando aprobación / Aprobada /
  Ordenada / Recibida parcial / Recibida / Facturada / Cerrada / Rechazada /
  Cancelada`; cargos `Pendiente / Parcial / Pagada / Morosa / Anulada`.

## RPC transaccionales

Todas `SECURITY DEFINER` con `search_path` explícito, validación de rol y
contrato común:

- Parámetro `p_comando_id uuid` generado por el cliente: **idempotencia**
  por id + hash SHA-256 del payload. Repetir el mismo comando con el mismo
  payload devuelve el resultado guardado sin reaplicar; el mismo id con otro
  payload se rechaza (`comando_conflicto`).
- `p_revision_esperada` opcional: concurrencia optimista contra
  `revision` de la entidad (error `40001` si no coincide).
- Devuelven `jsonb {ok, comando_id, ...}`; un rechazo queda registrado en
  `comandos` con estado `rechazado`, código y detalle, sin aplicar cambios.
- Cada cambio en entidades principales genera un evento append-only en
  `eventos` (sin permisos de update/delete para la aplicación).

Funciones: `asignar_rol_usuario`, `crear_pedido`, `cambiar_estado_pedido`,
`convertir_pedido_en_orden`, `asignar_proveedor_orden`,
`cambiar_estado_orden`, `dar_conformidad_orden`, `cerrar_orden`,
`registrar_entrada_stock`, `registrar_salida_stock`, `crear_compra`,
`registrar_presupuesto`, `aprobar_compra`, `registrar_recepcion`,
`registrar_factura_proveedor`, `aprobar_factura_proveedor`,
`generar_pedidos_preventivos`, `crear_liquidacion`,
`registrar_gasto_edificio`, `cerrar_liquidacion`, `registrar_pago`,
`actualizar_morosidad`, `usar_fondo_reserva`, `crear_propuesta`,
`resolver_propuesta`. Utilidades: `repartir_por_coeficientes`,
`calcular_recargo`, `fecha_vencimiento`, `validar_coeficientes`,
`siguiente_periodo_abierto`.

Ejemplo desde el frontend:

```ts
const { data } = await supabase.rpc('registrar_salida_stock', {
  p_comando_id: crypto.randomUUID(),
  p_orden_id: ordenId,
  p_insumo_id: insumoId,
  p_cantidad: 3,
  p_revision_esperada: orden.revision,
})
// data: { ok, cantidad_entregada, cantidad_faltante, solicitud_compra_id, estado_orden, ... }
```

Vistas: `stock_bajo_minimo`, `fondo_reserva_alertas`,
`ordenes_esperando_material`, `compras_pendientes_aprobacion`,
`preventivas_proximas`, `deuda_por_unidad`, `cargos_con_estado_calculado`,
`pagos_con_recibo`, `liquidacion_resumen`, `coeficientes_por_edificio`.

## Semilla (datos ficticios)

- 4 edificios: Rambla Norte (24 unidades), Plaza Chica (16), Los Plátanos
  (12), Patio Azul (10); coeficientes suman 100 en cada uno.
- 18 insumos (los 10 del briefing con precio y mínimo indicados, más
  pintura, rodillo, silicona, cerradura, bisagra, destornilladores, guantes
  y escoba), 6 proveedores, 4 preventivas (90/180/180/60 días).
- 35 pedidos, 28 órdenes (14 cerradas, 2 esperando material con solicitud
  de compra), 9 compras en distintos estados (una de 38500 UYU esperando
  aprobación con dos presupuestos, una recibida parcial, factura +8 %
  aprobada y factura de orden +15 % pendiente).
- Liquidación de Rambla Norte: 2026-09, 2026-10 y 2026-11 cerradas,
  2026-12 abierta; 72 cargos emitidos y **140 pagos** con recibo desde
  `0001` (parciales de setiembre en estado Morosa al 2026-12-22).
- Fondo de reserva: Rambla Norte y Patio Azul bajo el piso de 40000
  (alerta visible en la vista).
- Trazabilidad: 6 comandos (5 aplicados, 1 rechazado por revisión),
  2 propuestas (ajuste de liquidación pendiente y cambio de proveedor
  rechazada) y 1 cierre detallado (noviembre; setiembre y octubre son
  históricos sin registro de cierre detallado).

## Supuestos y limitaciones

- Vencimiento día 10 **del mes siguiente** al período liquidado; recargo
  simple prorrateado por días (2 % × días/30), sin capitalización.
- La suma de coeficientes = 100 se valida al cerrar la liquidación (y en la
  vista `coeficientes_por_edificio`), no al cargar cada unidad, para poder
  dar de alta edificios unidad por unidad.
- Los 3 meses cerrados + 1 abierto son de Rambla Norte (el edificio
  principal de la demostración); el resto de edificios no tiene liquidación
  en la semilla.
- `registrar_pago` rechaza pagos que superan la deuda total de la unidad
  (no maneja saldo a favor ni anulación de pagos).
- No hay Storage ni Edge Functions: `presupuestos.archivo_url` guarda la URL
  del archivo si el frontend lo sube por su cuenta.
- La morosidad almacenada se actualiza al registrar pagos y con
  `actualizar_morosidad`; para lectura siempre al día está
  `cargos_con_estado_calculado`.
- Verificado ejecutando migraciones + semilla (dos veces) +
  `tests/verificacion.sql` y pruebas de RLS/RPC por rol en PostgreSQL 16
  con esquema `auth` simulado; en Supabase real `auth.uid()` y los roles
  `anon`/`authenticated` ya existen.
