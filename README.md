# Inmobiliaria Ríos — Administración de edificios

Sistema de punta a punta para una administración de edificios (Uruguay, español rioplatense):
pedidos de copropietarios → órdenes de trabajo → depósito y compras → liquidación mensual
por coeficiente → cobranzas. Datos 100 % sintéticos; alias del cliente, sin contacto con el negocio real.

## Estado de la entrega (2026-12-22)

- **Previsualización funcionando contra Supabase real:** https://inmobiliaria-rios.vercel.app
  (ya no es modo demo: muestra pantalla de ingreso Supabase Auth).
- **Proyecto Supabase real creado:** `inmobiliaria-rios`, región `sa-east-1` (América del Sur,
  São Paulo), URL `https://zsmzszmvnuuobsveidck.supabase.co`.
- **SQL ejecutado OK en el SQL Editor** del proyecto: las 9 migraciones + cuentas de prueba
  (`usuarios_prueba.sql`) + `seed.sql` + `tests/verificacion.sql`, sin errores.
- **Variables en Vercel cargadas** (Production + Preview) y producción redesplegada:
  `VITE_SUPABASE_URL` y `VITE_SUPABASE_PUBLISHABLE_KEY` (solo clave pública/publishable;
  ninguna clave secreta en el repo ni en el frontend).
- **Ingreso verificado en vivo** con la cuenta de administración de prueba: sesión iniciada
  con rol Administración y datos reales de la semilla (4 edificios, 35 pedidos, 140 pagos
  con recibo desde `0001`).
- **Repositorio compartido:** Kodarvia (@kodarvia, `partners@kodarvia.com`) invitada como
  colaboradora de https://github.com/julianMunoz1975/inmobiliaria-rios — invitación
  pendiente de aceptación por su parte.

## Stack

- **React 18 + Vite + Tailwind CSS** (identidad: `#17324D #4F6D8A #E9EEF2 #F2A541 #B33A3A #2E7D5B #1B1F24`,
  IBM Plex Sans en títulos, Source Sans 3 en texto; usable en celular de 360 px y con teclado).
- **Supabase** (proyecto gratuito propio): Auth con un rol por usuario en tabla de perfiles y
  **RLS por rol en todas las tablas expuestas**. La clave `service_role` nunca va en el navegador ni en el repo.
- Sin pagos reales, emails, SMS, mapas ni IA: cobros a mano, avisos con botón que comparte por
  WhatsApp el texto armado (+ «Copiar texto») y liquidación en vista imprimible.

## Cómo correrla

```bash
npm install
cp .env.example .env.local   # completar URL y clave pública anon de tu proyecto Supabase
npm run dev
npm test                     # pruebas de dominio (node --test)
npm run build
```

Sin variables de Supabase, la app corre en **modo demo** con la semilla sintética
(`src/domain/semilla.js`). Con variables, el ingreso es Supabase Auth (sin registro
público), el rol sale de la tabla `perfiles` y las pantallas leen/escriben en Postgres
con RLS por rol (escrituras por RPC transaccionales). La previsualización publicada
(https://inmobiliaria-rios.vercel.app) ya corre con variables, contra Supabase real.

### Proyecto Supabase de esta entrega

- Proyecto gratuito propio `inmobiliaria-rios`, región `sa-east-1` (América del Sur,
  São Paulo), creado el 2026-12-22.
- URL: `https://zsmzszmvnuuobsveidck.supabase.co`
- En Vercel (Production + Preview) ya están cargadas `VITE_SUPABASE_URL` con esa URL y
  `VITE_SUPABASE_PUBLISHABLE_KEY` con la clave publishable del proyecto
  (Project Settings → API Keys), y producción fue redesplegada. También se aceptan los
  nombres `NEXT_PUBLIC_SUPABASE_URL` / `NEXT_PUBLIC_SUPABASE_ANON_KEY` de la integración
  Supabase-Vercel. La clave `service_role` nunca va en Vercel para el frontend ni en el repo.
- La base ya fue instalada ejecutando `supabase/instalar-en-sql-editor.sql` en el SQL
  Editor del panel (2026-12-22, sin errores): incluye las 9 migraciones en orden, las
  cuentas de prueba, el seed y la verificación de conteos. Para recrearla en otro
  proyecto, pegar ese mismo archivo en el SQL Editor y ejecutar.

## Supabase: esquema, RLS y semilla

En `supabase/`:

- `migrations/` — esquema completo (edificios, unidades, perfiles, pedidos, órdenes, depósito,
  compras/presupuestos, proveedores, liquidaciones, pagos, comandos, eventos, propuestas),
  políticas RLS por rol y funciones RPC transaccionales (`SECURITY DEFINER`, `search_path`
  explícito) para operaciones críticas: id de comando + actor autenticado + revisión esperada,
  idempotencia (mismo id y datos devuelve el resultado; mismo id con otros datos, conflicto),
  rechazo sin escrituras ante revisión desactualizada y rollback total ante error.
- `seed.sql` — datos sintéticos: 4 edificios (Rambla Norte 24 u., Plaza Chica 16, Los Plátanos 12,
  Patio Azul 10; coeficientes suman 100), 18 insumos, 6 proveedores, tareas preventivas
  (90/180/180/60 días), 35 pedidos, 28 órdenes, 9 compras, 3 meses cerrados + 1 abierto,
  140 pagos con recibo desde `0001`, 6 comandos (5 aplicados, 1 rechazado), 2 propuestas
  (pendiente y rechazada), 1 cierre y 1 propuesta de ajuste.

Aplicar con Supabase CLI (`supabase db push` + `psql -f supabase/seed.sql`) o pegando
`supabase/instalar-en-sql-editor.sql` (todo concatenado en orden) en el SQL Editor del panel.

### Cuentas de prueba (una por rol)

Las crea `supabase/usuarios_prueba.sql` (incluido en el SQL de instalación), ya confirmadas,
sin confirmación ni recuperación por correo. El rol lo asigna `seed.sql` en la tabla
`perfiles` — no se elige ni se cambia desde ningún formulario público.
**Contraseña de prueba para todas: `Prueba2026!`**

| Rol | Correo de prueba |
|---|---|
| administración | administracion@inmobiliaria-rios.test |
| compras | compras@inmobiliaria-rios.test |
| encargado | encargado.rambla@inmobiliaria-rios.test |
| proveedor | proveedor.electricidad@inmobiliaria-rios.test |
| copropietario | copropietario@inmobiliaria-rios.test |
| inquilino | inquilino@inmobiliaria-rios.test |

RLS: el copropietario ve solo sus unidades, el encargado pedidos/órdenes de su edificio,
el proveedor solo sus órdenes y compras, compras ve depósito/compras/proveedores y
administración ve todo. Cambiar un id nunca expone filas fuera del alcance del rol.

## Reglas implementadas

- Urgencias Baja 10 días / Media 3 días / Urgente 24 h; orden urgente sin asignar en 2 h, en rojo.
- Espacio común reparte por coeficiente; unidad particular carga solo a esa unidad.
- Depósito: stock nunca negativo, costo promedio recalculado en cada recepción, salida atada
  a una orden al costo vigente; faltante genera solicitud de compra y orden «Esperando material».
- Compras: presupuesto obligatorio; más de $U 25.000, dos presupuestos y aprobación de
  administración; recepción parcial, solo lo recibido entra al depósito.
- Proveedores: factura máx. +10 % sobre el presupuesto aprobado sin nueva aprobación;
  cierre solo con conformidad del encargado.
- Liquidación por edificio/mes: órdenes cerradas + sueldos/servicios + fondo de reserva 10 %;
  mes cerrado bloqueado, gasto tardío al mes siguiente con nota; coeficientes congelados al
  cerrar con regla de redondeo guardada.
- **Redondeo del reparto:** piso por unidad y centavos residuales de a uno por mayor resto
  fraccionario, desempatando por mayor coeficiente y luego por id. Así conviven el criterio
  «redondeo a la unidad de mayor coeficiente» y el fixture «gasto 100, tres coeficientes
  iguales → 33,34 / 33,33 / 33,33 desempate por id». La suma emitida coincide con el gasto.
- Fondo de reserva: piso $U 40.000 por edificio con alerta; gasto extraordinario solo si
  administración lo marca y el saldo alcanza.
- Cobranza: vence el día 10, recargo 2 % mensual, pago imputa a la deuda más vieja,
  más de 2 meses → «Morosa»; recibo repetido no duplica; anulación deja el recibo visible.
- Propietario paga fondo de reserva y extraordinarios; quien ocupa paga ordinarios;
  el propietario que no vive en el edificio ve si su inquilino pagó.
- Trazabilidad: comandos (id, tipo, entidad, actor, instante, revisión esperada, datos),
  eventos (comando origen, estado anterior/nuevo, efecto, motivo), propuestas (registro,
  versión, cambios, motivo, creador, decisión, decisor); sin contadores independientes;
  archivar oculta sin borrar; precios históricos congelados; correcciones como ajuste vinculado.
- Indicadores sin datos muestran «Sin datos», nunca 0 %.

### Caso de aceptación

Edificio Los Plátanos, orden de portón: compra $U 31.000 (supera el tope → dos presupuestos
y aprobación), factura $U 33.500 (dentro del 10 %), conformidad del encargado y reparto entre
las 12 unidades por coeficiente sumando exactamente $U 33.500. Si el mes ya estaba cerrado,
el gasto aparece en la liquidación siguiente con su nota. Cubierto por `tests/dominio.test.js`
y visible en la semilla (orden de portón + compra C-0001).

## Pruebas

`npm test` — 16 pruebas de dominio: fixture de reparto, coeficientes congelados, stock
negativo, costo promedio, tope de compra, factura +10 %, conformidad, mes cerrado,
imputación de pagos, recargos, fondo, urgencias, «Sin datos» y conteos de semilla.
Los casos adversos de base (concurrencia sobre el último recurso, reintento tras commit,
rollback ante error intermedio, RLS entre propietarios) están implementados en las RPC/SQL
de `supabase/` y se verifican contra el proyecto Supabase real (ver `supabase/README.md`).

## Entrega

- Repositorio: https://github.com/julianMunoz1975/inmobiliaria-rios — Kodarvia
  (@kodarvia, `partners@kodarvia.com`) invitada como colaboradora el 2026-12-22,
  invitación pendiente de aceptación.
- Previsualización: https://inmobiliaria-rios.vercel.app funcionando contra el proyecto
  Supabase real `inmobiliaria-rios` (`sa-east-1`), con ingreso verificado (administración,
  4 edificios, 35 pedidos, 140 pagos).
- Este README, archivos SQL en `supabase/` y `.env.example` (solo nombres y valores de
  prueba; sin claves secretas).
- Plazos del encargo: cierre de postulaciones 2026-12-28, asignación prevista 2026-12-29,
  entrega prevista 2027-01-19 (asignación + 21 días), avance funcional hacia el día 11.
- Dudas de alcance: `partners@kodarvia.com` (nunca al cliente).

## Estructura

```
src/domain/reglas.js    motor de reglas (fuera de componentes)
src/domain/semilla.js   semilla sintética determinista (modo demo)
src/lib/supabase.js     cliente Supabase (solo clave pública)
src/App.jsx             pantallas por rol
supabase/               migraciones SQL, RLS, RPC y seed.sql
tests/dominio.test.js   pruebas de dominio y fixture
```
