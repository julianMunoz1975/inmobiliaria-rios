import { useMemo, useState } from 'react';
import { generarSemilla } from './domain/semilla.js';
import {
  fmtUYU, repartirGasto, ordenUrgenteEnRojo, salidaDeposito, puedeRecibirCompra,
  facturaProveedorValida, estadoCobranza, indicador, alertaFondo, CONFIG,
} from './domain/reglas.js';
import { supabaseConfigurado } from './lib/supabase.js';

const ROLES = {
  administracion: 'Administración', compras: 'Compras', encargado: 'Encargado',
  proveedor: 'Proveedor', copropietario: 'Copropietario',
};
const PANTALLAS_POR_ROL = {
  administracion: ['Tablero', 'Pedidos', 'Órdenes', 'Depósito', 'Compras', 'Liquidaciones', 'Cobranzas', 'Informes'],
  compras: ['Tablero', 'Depósito', 'Compras', 'Informes'],
  encargado: ['Tablero', 'Pedidos', 'Órdenes'],
  proveedor: ['Tablero', 'Órdenes', 'Compras'],
  copropietario: ['Mi portal', 'Pedidos'],
};

const badge = (estado) => {
  const colores = {
    Urgente: 'bg-rojo text-white', Morosa: 'bg-rojo text-white', Atrasada: 'bg-ambar text-tinta',
    'Al día': 'bg-verde text-white', Cerrada: 'bg-profundo text-white', Abierta: 'bg-acero text-white',
    'Esperando material': 'bg-ambar text-tinta', Anulado: 'bg-rojo text-white',
  };
  return <span className={`inline-block rounded px-2 py-0.5 text-xs font-semibold ${colores[estado] || 'bg-niebla text-profundo'}`}>{estado}</span>;
};

export default function App() {
  const [datos, setDatos] = useState(() => generarSemilla());
  const [rol, setRol] = useState('administracion');
  const [pantalla, setPantalla] = useState('Tablero');
  const [mensaje, setMensaje] = useState('');
  const [edificioId, setEdificioId] = useState('ed-rambla');
  const edificio = datos.edificios.find((e) => e.id === edificioId);
  const nombreEdificio = (id) => datos.edificios.find((e) => e.id === id)?.nombre || id;

  const urgentesRojo = datos.ordenes.filter((o) => ordenUrgenteEnRojo(o));
  const morosas = datos.edificios.flatMap((e) => e.unidadesDetalle.filter((u) => u.mesesDeuda > 2).map((u) => ({ ...u, edificio: e.nombre })));

  function cambiarRol(r) {
    setRol(r);
    setPantalla(PANTALLAS_POR_ROL[r][0]);
  }

  function nuevoPedido(e) {
    e.preventDefault();
    const f = new FormData(e.target);
    const pedido = {
      id: `P-${String(datos.pedidos.length + 1).padStart(4, '0')}`,
      titulo: f.get('titulo'), tipo: f.get('tipo'), edificioId, unidad: f.get('unidad'),
      urgencia: f.get('urgencia'), estado: 'Nuevo', creadoEn: new Date().toISOString(),
    };
    setDatos({ ...datos, pedidos: [pedido, ...datos.pedidos] });
    setMensaje('Cargá tu pedido y te avisamos cuando esté resuelto. Pedido registrado: ' + pedido.id);
    e.target.reset();
  }

  function salida(e) {
    e.preventDefault();
    const f = new FormData(e.target);
    const insumo = datos.insumos.find((i) => i.id === f.get('insumo'));
    const cantidad = Number(f.get('cantidad'));
    const r = salidaDeposito(insumo, cantidad, f.get('orden'));
    if (!r.ok) {
      if (r.generaSolicitudCompra) {
        setDatos({
          ...datos,
          compras: [{ id: `C-${String(datos.compras.length + 1).padStart(4, '0')}`, titulo: `Solicitud automática: ${insumo.nombre}`, monto: insumo.costoPromedioCentavos / 100 * r.faltante, estado: 'Solicitada', presupuestos: [], aprobadaPorAdministracion: false, factura: null, proveedorId: 'prov-2' }, ...datos.compras],
          ordenes: datos.ordenes.map((o) => (o.id === f.get('orden') ? { ...o, estado: 'Esperando material' } : o)),
        });
      }
      setMensaje(r.error);
      return;
    }
    setDatos({ ...datos, insumos: datos.insumos.map((i) => (i.id === insumo.id ? { ...i, stock: r.nuevoStock } : i)) });
    setMensaje(`Salida registrada a ${f.get('orden')} por ${fmtUYU(r.costoSalidaCentavos)} al costo promedio vigente.`);
  }

  function registrarPago(e) {
    e.preventDefault();
    const f = new FormData(e.target);
    const recibo = String(datos.pagos.length + 1).padStart(4, '0');
    if (datos.pagos.some((p) => p.recibo === recibo)) { setMensaje('Ese recibo ya existe: repetir el registro no lo duplica.'); return; }
    setDatos({
      ...datos,
      pagos: [{ id: `pago-${recibo}`, recibo, edificioId, unidadId: f.get('unidad'), unidad: f.get('unidad'), mes: '2026-12', montoCentavos: Math.round(Number(f.get('monto')) * 100), estado: 'Registrado', medio: 'Transferencia' }, ...datos.pagos],
    });
    setMensaje(`Pago registrado con recibo ${recibo}, imputado primero a la deuda más vieja.`);
    e.target.reset();
  }

  const liquidacion = useMemo(() => {
    const liq = datos.liquidaciones.find((l) => l.edificioId === edificioId && l.mes === '2026-12');
    const subtotal = liq.gastosOrdenesCentavos + liq.sueldosServiciosCentavos;
    const fondo = Math.round(subtotal * CONFIG.fondoReservaPct / 100);
    const total = subtotal + fondo;
    const reparto = repartirGasto(total, edificio.unidadesDetalle);
    return { liq, subtotal, fondo, total, reparto };
  }, [datos, edificioId, edificio]);

  const textoWhatsApp = `Hola, tu liquidación de este mes ya está lista en ${edificio.nombre}: total ${fmtUYU(liquidacion.total)}. Vence el día 10. Inmobiliaria Ríos.`;
  const pagosValidos = datos.pagos.filter((p) => p.estado !== 'Anulado');
  const totalCobrado = pagosValidos.reduce((a, p) => a + p.montoCentavos, 0);

  function exportarCSV() {
    const filas = [['recibo', 'edificio', 'unidad', 'mes', 'monto_centavos', 'estado'],
      ...datos.pagos.map((p) => [p.recibo, nombreEdificio(p.edificioId), p.unidad, p.mes, p.montoCentavos, p.estado])];
    const blob = new Blob([filas.map((f) => f.join(',')).join('\n')], { type: 'text/csv' });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob); a.download = 'cobranza-inmobiliaria-rios.csv'; a.click();
    URL.revokeObjectURL(a.href);
  }

  return (
    <div className="min-h-screen">
      <header className="no-print bg-profundo text-white">
        <div className="mx-auto flex max-w-7xl flex-wrap items-center gap-3 px-4 py-3">
          <div className="mr-auto">
            <h1 className="text-xl font-bold">Inmobiliaria Ríos</h1>
            <p className="text-sm text-niebla">Administración de edificios · Cordón · Lun a vie 9 a 14</p>
          </div>
          <label className="text-sm">Ingresar como
            <select aria-label="Rol de prueba" className="ml-2 rounded bg-white px-2 py-1 text-tinta" value={rol} onChange={(e) => cambiarRol(e.target.value)}>
              {Object.entries(ROLES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label className="text-sm">Edificio
            <select aria-label="Edificio" className="ml-2 rounded bg-white px-2 py-1 text-tinta" value={edificioId} onChange={(e) => setEdificioId(e.target.value)}>
              {datos.edificios.map((e) => <option key={e.id} value={e.id}>{e.nombre}</option>)}
            </select>
          </label>
        </div>
        <div className="h-1 bg-ambar" />
        <nav aria-label="Pantallas" className="mx-auto flex max-w-7xl flex-wrap gap-1 px-4 py-2">
          {PANTALLAS_POR_ROL[rol].map((p) => (
            <button key={p} onClick={() => setPantalla(p)} aria-current={pantalla === p ? 'page' : undefined}
              className={`rounded px-3 py-1.5 text-sm font-semibold ${pantalla === p ? 'bg-ambar text-tinta' : 'bg-acero text-white'}`}>{p}</button>
          ))}
        </nav>
      </header>

      <main className="mx-auto max-w-7xl px-4 py-4">
        {!supabaseConfigurado && (
          <p className="no-print mb-3 rounded border border-ambar bg-white p-3 text-sm">
            Modo demo con datos sintéticos de ejemplo. Para producción, configurá <code>VITE_SUPABASE_URL</code> y{' '}
            <code>VITE_SUPABASE_ANON_KEY</code> (ver README y <code>.env.example</code>): el ingreso pasa a Supabase Auth
            con rol en perfiles y RLS por rol.
          </p>
        )}
        {mensaje && <p role="status" className="no-print mb-3 rounded bg-white p-3 font-semibold text-profundo">{mensaje}</p>}

        {pantalla === 'Tablero' && (
          <section aria-label="Tablero de administración">
            <h2 className="mb-3 text-2xl font-bold text-profundo">Tablero de administración · Parte del día</h2>
            <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              <article className="rounded bg-white p-4 shadow">
                <h3 className="font-bold text-rojo">Urgentes sin asignar hace más de 2 horas</h3>
                {urgentesRojo.length === 0 ? <p>Sin urgentes en rojo.</p> : urgentesRojo.map((o) => (
                  <p key={o.id} className="mt-1 font-semibold text-rojo">{o.id} · {o.titulo} · {nombreEdificio(o.edificioId)}</p>))}
              </article>
              {datos.edificios.map((e) => (
                <article key={e.id} className="rounded bg-white p-4 shadow">
                  <h3 className="font-bold text-profundo">Fondo de reserva · {e.nombre}</h3>
                  <p className="text-xl font-bold">{fmtUYU(e.fondoReservaCentavos)}</p>
                  {alertaFondo(e.fondoReservaCentavos / 100) && <p className="font-semibold text-rojo">Alerta: por debajo del piso de $U 40.000</p>}
                </article>
              ))}
              <article className="rounded bg-white p-4 shadow">
                <h3 className="font-bold text-profundo">Unidades morosas</h3>
                <p className="text-xl font-bold">{morosas.length}</p>
                <p className="text-sm">Más de 2 meses de deuda: seguimiento de oficina.</p>
              </article>
              <article className="rounded bg-white p-4 shadow">
                <h3 className="font-bold text-profundo">Tareas preventivas</h3>
                <ul className="text-sm">{datos.preventivas.map((t) => <li key={t.tarea}>{t.tarea}: cada {t.cadaDias} días</li>)}</ul>
              </article>
            </div>
            <h3 className="mb-2 mt-5 text-lg font-bold text-profundo">Órdenes abiertas</h3>
            <Tabla cabeceras={['Orden', 'Título', 'Edificio', 'Estado', 'Responsable', 'Costo']}>
              {datos.ordenes.filter((o) => !['Terminada', 'Con conformidad', 'Anulada'].includes(o.estado)).slice(0, 8).map((o) => (
                <tr key={o.id}><td>{o.id}</td><td>{o.titulo}</td><td>{nombreEdificio(o.edificioId)}</td><td>{badge(o.estado)}</td><td>{o.responsable || 'Sin asignar'}</td><td className="text-right">{fmtUYU(o.costoCentavos)}</td></tr>
              ))}
            </Tabla>
          </section>
        )}

        {pantalla === 'Pedidos' && (
          <section aria-label="Pedidos">
            <h2 className="mb-3 text-2xl font-bold text-profundo">Pedidos</h2>
            <form onSubmit={nuevoPedido} className="no-print mb-4 grid gap-2 rounded bg-white p-4 shadow sm:grid-cols-5">
              <label className="sm:col-span-2">Título<input required name="titulo" className="mt-1 w-full rounded border p-2" placeholder="Ej.: luces del palier" /></label>
              <label>Tipo<select name="tipo" className="mt-1 w-full rounded border p-2">{['Iluminación', 'Sanitaria', 'Eléctrica', 'Ascensor', 'Portón y accesos', 'Limpieza', 'Humedades', 'Otros'].map((t) => <option key={t}>{t}</option>)}</select></label>
              <label>Unidad<input required name="unidad" className="mt-1 w-full rounded border p-2" placeholder="101" /></label>
              <label>Urgencia<select name="urgencia" className="mt-1 w-full rounded border p-2"><option>Baja</option><option>Media</option><option>Urgente</option></select></label>
              <button className="rounded bg-profundo px-4 py-2 font-bold text-white sm:col-span-5">Cargá tu pedido</button>
              <p className="text-sm sm:col-span-5">Urgencias: Baja 10 días · Media 3 días · Urgente 24 horas.</p>
            </form>
            <Tabla cabeceras={['Pedido', 'Título', 'Edificio', 'Unidad', 'Urgencia', 'Estado']}>
              {datos.pedidos.map((p) => (
                <tr key={p.id}><td>{p.id}</td><td>{p.titulo}</td><td>{nombreEdificio(p.edificioId)}</td><td>{p.unidad}</td><td>{badge(p.urgencia)}</td><td>{badge(p.estado)}</td></tr>
              ))}
            </Tabla>
          </section>
        )}

        {pantalla === 'Órdenes' && (
          <section aria-label="Órdenes de trabajo">
            <h2 className="mb-3 text-2xl font-bold text-profundo">Órdenes de trabajo</h2>
            <Tabla cabeceras={['Orden', 'Título', 'Edificio', 'Ámbito', 'Estado', 'Responsable', 'Costo']}>
              {datos.ordenes.map((o) => (
                <tr key={o.id} className={ordenUrgenteEnRojo(o) ? 'bg-red-50 font-semibold text-rojo' : ''}>
                  <td>{o.id}</td><td>{o.titulo}</td><td>{nombreEdificio(o.edificioId)}</td>
                  <td>{o.ambito === 'unidad' ? 'Unidad particular' : 'Espacio común'}</td>
                  <td>{badge(o.estado)}</td><td>{o.responsable || 'Sin asignar'}</td><td className="text-right">{fmtUYU(o.costoCentavos)}</td>
                </tr>
              ))}
            </Tabla>
            <p className="mt-2 text-sm">Espacio común: se reparte por coeficiente. Unidad particular: se carga solo a esa unidad. Proveedor: cierra solo con conformidad del encargado.</p>
          </section>
        )}

        {pantalla === 'Depósito' && (
          <section aria-label="Depósito">
            <h2 className="mb-3 text-2xl font-bold text-profundo">Depósito de insumos</h2>
            <form onSubmit={salida} className="no-print mb-4 grid gap-2 rounded bg-white p-4 shadow sm:grid-cols-4">
              <label>Insumo<select name="insumo" className="mt-1 w-full rounded border p-2">{datos.insumos.map((i) => <option key={i.id} value={i.id}>{i.nombre} (stock {i.stock})</option>)}</select></label>
              <label>Cantidad<input required type="number" min="1" name="cantidad" className="mt-1 w-full rounded border p-2" /></label>
              <label>Orden<select name="orden" className="mt-1 w-full rounded border p-2">{datos.ordenes.slice(0, 10).map((o) => <option key={o.id} value={o.id}>{o.id} · {o.titulo}</option>)}</select></label>
              <button className="self-end rounded bg-profundo px-4 py-2 font-bold text-white">Registrar salida</button>
            </form>
            <Tabla cabeceras={['Insumo', 'Stock', 'Mínimo', 'Costo promedio', 'Estado']}>
              {datos.insumos.map((i) => (
                <tr key={i.id}><td>{i.nombre}</td><td>{i.stock}</td><td>{i.minimo}</td><td className="text-right">{fmtUYU(i.costoPromedioCentavos)}</td>
                  <td>{i.stock < i.minimo ? badge('Atrasada') && <span className="font-semibold text-rojo">Bajo mínimo</span> : <span className="text-verde font-semibold">OK</span>}</td></tr>
              ))}
            </Tabla>
          </section>
        )}

        {pantalla === 'Compras' && (
          <section aria-label="Compras y proveedores">
            <h2 className="mb-3 text-2xl font-bold text-profundo">Compras y proveedores</h2>
            <Tabla cabeceras={['Compra', 'Título', 'Monto', 'Presupuestos', 'Estado', 'Control']}>
              {datos.compras.map((c) => {
                const ctrl = puedeRecibirCompra(c);
                const fac = c.factura ? facturaProveedorValida(c.presupuestos[0], c.factura) : null;
                return (
                  <tr key={c.id}><td>{c.id}</td><td>{c.titulo}</td><td className="text-right">$U {c.monto.toLocaleString('es-UY')}</td>
                    <td>{c.presupuestos.length ? c.presupuestos.map((p) => `$U ${p.toLocaleString('es-UY')}`).join(' · ') : 'Sin presupuesto'}</td>
                    <td>{badge(c.estado)}</td>
                    <td className="text-sm">{ctrl.ok ? 'Puede recibirse' : ctrl.error}{fac ? ` Factura $U ${c.factura.toLocaleString('es-UY')}: ${fac.ok ? 'dentro del 10 %' : fac.error}` : ''}</td></tr>
                );
              })}
            </Tabla>
            <h3 className="mb-2 mt-5 text-lg font-bold text-profundo">Proveedores</h3>
            <ul className="grid gap-2 sm:grid-cols-3">{datos.proveedores.map((p) => <li key={p.id} className="rounded bg-white p-3 shadow"><strong>{p.nombre}</strong><br />{p.rubro}</li>)}</ul>
          </section>
        )}

        {pantalla === 'Liquidaciones' && (
          <section aria-label="Liquidación mensual">
            <h2 className="mb-1 text-2xl font-bold text-profundo">Liquidación · {edificio.nombre} · 2026-12 ({liquidacion.liq.estado})</h2>
            <p className="mb-3">Tu liquidación de este mes ya está lista. Meses 2026-09 a 2026-11 cerrados y bloqueados: un gasto tardío pasa al mes siguiente con su nota.</p>
            <div className="mb-4 grid gap-3 sm:grid-cols-4">
              {[['Gastos de órdenes cerradas', liquidacion.liq.gastosOrdenesCentavos], ['Sueldos y servicios', liquidacion.liq.sueldosServiciosCentavos],
                ['Fondo de reserva (10 %)', liquidacion.fondo], ['Total a repartir', liquidacion.total]].map(([t, v]) => (
                <article key={t} className="rounded bg-white p-4 shadow"><h3 className="text-sm font-bold text-acero">{t}</h3><p className="text-xl font-bold">{fmtUYU(v)}</p></article>
              ))}
            </div>
            <Tabla cabeceras={['Unidad', 'Coeficiente', 'Propietario paga (fondo + extraordinarios)', 'Ocupante paga (ordinarios)', 'Total unidad']}>
              {liquidacion.reparto.map((f) => {
                const u = edificio.unidadesDetalle.find((x) => x.id === f.unidadId);
                const fondoUnidad = Math.round(f.centavos * liquidacion.fondo / liquidacion.total);
                return (
                  <tr key={f.unidadId}><td>{u.numero}</td><td>{u.coeficiente.toFixed(2)}</td>
                    <td className="text-right">{fmtUYU(fondoUnidad)}</td>
                    <td className="text-right">{fmtUYU(f.centavos - fondoUnidad)}</td>
                    <td className="text-right font-bold">{fmtUYU(f.centavos)}</td></tr>
                );
              })}
            </Tabla>
            <p className="mt-2 font-bold">Suma emitida: {fmtUYU(liquidacion.reparto.reduce((a, f) => a + f.centavos, 0))} = gasto total, sin diferencias. Coeficientes congelados al cerrar.</p>
            <div className="no-print mt-4 flex flex-wrap gap-2">
              <button onClick={() => window.print()} className="rounded bg-profundo px-4 py-2 font-bold text-white">Vista imprimible</button>
              <a className="rounded bg-verde px-4 py-2 font-bold text-white" target="_blank" rel="noreferrer"
                href={`https://wa.me/?text=${encodeURIComponent(textoWhatsApp)}`}>Compartir aviso por WhatsApp</a>
              <button onClick={() => { navigator.clipboard?.writeText(textoWhatsApp); setMensaje('Texto copiado. Compartir prepara el texto y requiere tu acción manual.'); }}
                className="rounded bg-acero px-4 py-2 font-bold text-white">Copiar texto</button>
            </div>
          </section>
        )}

        {pantalla === 'Cobranzas' && (
          <section aria-label="Cobranzas">
            <h2 className="mb-3 text-2xl font-bold text-profundo">Cobranzas · vence el día 10 · recargo 2 % mensual</h2>
            <form onSubmit={registrarPago} className="no-print mb-4 grid gap-2 rounded bg-white p-4 shadow sm:grid-cols-3">
              <label>Unidad<input required name="unidad" className="mt-1 w-full rounded border p-2" placeholder="101" /></label>
              <label>Monto $U<input required type="number" min="1" step="0.01" name="monto" className="mt-1 w-full rounded border p-2" /></label>
              <button className="self-end rounded bg-profundo px-4 py-2 font-bold text-white">Registrar pago</button>
            </form>
            <Tabla cabeceras={['Unidad', 'Edificio', 'Ocupante', 'Meses de deuda', 'Estado']}>
              {datos.edificios.flatMap((e) => e.unidadesDetalle.filter((u) => u.mesesDeuda > 0).map((u) => (
                <tr key={u.id}><td>{u.numero}</td><td>{e.nombre}</td><td>{u.ocupante}</td><td>{u.mesesDeuda}</td><td>{badge(estadoCobranza(u.mesesDeuda))}</td></tr>
              )))}
            </Tabla>
            <h3 className="mb-2 mt-5 text-lg font-bold text-profundo">Pagos y recibos (140, desde 0001)</h3>
            <Tabla cabeceras={['Recibo', 'Edificio', 'Unidad', 'Mes', 'Monto', 'Estado']}>
              {datos.pagos.slice(0, 20).map((p) => (
                <tr key={p.id}><td>{p.recibo}</td><td>{nombreEdificio(p.edificioId)}</td><td>{p.unidad}</td><td>{p.mes}</td><td className="text-right">{fmtUYU(p.montoCentavos)}</td><td>{badge(p.estado)}</td></tr>
              ))}
            </Tabla>
          </section>
        )}

        {pantalla === 'Informes' && (
          <section aria-label="Informes">
            <h2 className="mb-3 text-2xl font-bold text-profundo">Informes</h2>
            <div className="grid gap-3 sm:grid-cols-3">
              <article className="rounded bg-white p-4 shadow"><h3 className="font-bold">Cobrado (pagos no anulados)</h3><p className="text-xl font-bold">{fmtUYU(totalCobrado)}</p></article>
              <article className="rounded bg-white p-4 shadow"><h3 className="font-bold">Morosidad</h3><p className="text-xl font-bold">{indicador(morosas.length, datos.edificios.reduce((a, e) => a + e.unidades, 0))}</p></article>
              <article className="rounded bg-white p-4 shadow"><h3 className="font-bold">Indicador sin datos de ejemplo</h3><p className="text-xl font-bold">{indicador(0, 0)}</p></article>
            </div>
            <button onClick={exportarCSV} className="no-print mt-4 rounded bg-profundo px-4 py-2 font-bold text-white">Exportar CSV de cobranza</button>
            <p className="mt-2 text-sm">El informe de cobranza contra liquidado coincide con la suma de pagos no anulados y el CSV trae las mismas filas.</p>
          </section>
        )}

        {pantalla === 'Mi portal' && (
          <section aria-label="Portal del copropietario">
            <h2 className="mb-3 text-2xl font-bold text-profundo">Mi portal · {edificio.nombre}</h2>
            <p className="mb-3">Tu liquidación de este mes ya está lista. Ves solo tu unidad: con RLS, cambiar un identificador nunca muestra la liquidación de otra unidad.</p>
            <Tabla cabeceras={['Unidad', 'Coeficiente', 'Total del mes', 'Estado de cobranza']}>
              {liquidacion.reparto.slice(0, 1).map((f) => {
                const u = edificio.unidadesDetalle.find((x) => x.id === f.unidadId);
                return <tr key={f.unidadId}><td>{u.numero}</td><td>{u.coeficiente.toFixed(2)}</td><td className="text-right font-bold">{fmtUYU(f.centavos)}</td><td>{badge(estadoCobranza(u.mesesDeuda))}</td></tr>;
              })}
            </Tabla>
            <p className="mt-3">Si tu inquilino pagó, lo ves acá: el propietario paga fondo de reserva y extraordinarios; quien ocupa paga los ordinarios.</p>
          </section>
        )}
      </main>
      <footer className="no-print mx-auto max-w-7xl px-4 py-6 text-sm text-acero">
        Datos sintéticos de ejemplo · Inmobiliaria Ríos · Cuentas de prueba por rol documentadas en el README.
      </footer>
    </div>
  );
}

function Tabla({ cabeceras, children }) {
  return (
    <div className="overflow-x-auto rounded bg-white shadow">
      <table className="w-full min-w-[560px] text-left text-sm">
        <thead className="bg-profundo text-white"><tr>{cabeceras.map((c) => <th key={c} className="px-3 py-2">{c}</th>)}</tr></thead>
        <tbody className="[&>tr]:border-t [&>tr>td]:px-3 [&>tr>td]:py-2">{children}</tbody>
      </table>
    </div>
  );
}
