import test from 'node:test';
import assert from 'node:assert/strict';
import {
  repartirGasto, cerrarLiquidacion, salidaDeposito, costoPromedioTrasRecepcion,
  requisitosCompra, puedeRecibirCompra, facturaProveedorValida, puedeCerrarOrdenProveedor,
  mesDestinoGasto, imputarPago, recargo, estadoCobranza, indicador, ordenUrgenteEnRojo, puedeUsarFondo,
} from '../src/domain/reglas.js';
import { generarSemilla } from '../src/domain/semilla.js';

test('fixture: gasto 100, tres coeficientes iguales -> 33,34/33,33/33,33 desempate por id', () => {
  const r = repartirGasto(10000, [
    { id: 'u-a', coeficiente: 100 / 3 }, { id: 'u-b', coeficiente: 100 / 3 }, { id: 'u-c', coeficiente: 100 / 3 },
  ]);
  assert.deepEqual(r.map((f) => f.centavos), [3334, 3333, 3333]);
  assert.equal(r.reduce((a, f) => a + f.centavos, 0), 10000);
});

test('reparto suma exactamente el gasto y residual va a mayor coeficiente', () => {
  const s = generarSemilla();
  const platanos = s.edificios.find((e) => e.id === 'ed-platanos');
  const r = repartirGasto(3350000, platanos.unidadesDetalle); // caso aceptación $U 33.500, 12 unidades
  assert.equal(r.length, 12);
  assert.equal(r.reduce((a, f) => a + f.centavos, 0), 3350000);
});

test('coeficientes que no suman 100 bloquean el cierre', () => {
  assert.throws(() => repartirGasto(10000, [{ id: 'a', coeficiente: 40 }, { id: 'b', coeficiente: 40 }]), /no 100/);
});

test('cierre congela coeficientes: cambiarlos después no altera el cierre', () => {
  const unidades = [{ id: 'a', coeficiente: 50 }, { id: 'b', coeficiente: 50 }];
  const cierre = cerrarLiquidacion({ edificioId: 'e', mes: '2026-11', gastoCentavos: 10001, unidades });
  unidades[0].coeficiente = 90; unidades[1].coeficiente = 10;
  assert.equal(cierre.sumaEmitidaCentavos, 10001);
  assert.deepEqual(cierre.coeficientesCongelados.map((u) => u.coeficiente), [50, 50]);
});

test('salida que deja stock negativo se rechaza y genera solicitud + Esperando material', () => {
  const r = salidaDeposito({ nombre: 'Tubo LED de 18 W', stock: 4, costoPromedioCentavos: 21000 }, 10, 'O-0001');
  assert.equal(r.ok, false);
  assert.equal(r.faltante, 6);
  assert.equal(r.nuevoEstadoOrden, 'Esperando material');
  assert.match(r.error, /hay 4/);
});

test('costo promedio se recalcula con cada recepción; salida usa costo vigente', () => {
  assert.equal(costoPromedioTrasRecepcion({ stock: 10, costoPromedioCentavos: 10000 }, 10, 20000), 15000);
  const ok = salidaDeposito({ nombre: 'X', stock: 10, costoPromedioCentavos: 15000 }, 2, 'O-1');
  assert.equal(ok.costoSalidaCentavos, 30000);
});

test('compra > tope exige dos presupuestos y aprobación; sin aprobación no se recibe', () => {
  assert.deepEqual(requisitosCompra(31000), { presupuestosMinimos: 2, requiereAprobacionAdministracion: true });
  assert.equal(puedeRecibirCompra({ monto: 31000, presupuestos: [31000, 32800], aprobadaPorAdministracion: false }).ok, false);
  assert.equal(puedeRecibirCompra({ monto: 31000, presupuestos: [31000], aprobadaPorAdministracion: true }).ok, false);
  assert.equal(puedeRecibirCompra({ monto: 31000, presupuestos: [31000, 32800], aprobadaPorAdministracion: true }).ok, true);
});

test('factura proveedor: 33.500 dentro del 10% de 31.000; más exige nueva aprobación', () => {
  assert.equal(facturaProveedorValida(31000, 33500).ok, true);
  assert.equal(facturaProveedorValida(31000, 35000).ok, false);
  assert.equal(facturaProveedorValida(31000, 35000, true).ok, true);
});

test('orden de proveedor solo cierra con conformidad del encargado', () => {
  assert.equal(puedeCerrarOrdenProveedor({ proveedorId: 'p', conformidadEncargado: false }).ok, false);
  assert.equal(puedeCerrarOrdenProveedor({ proveedorId: 'p', conformidadEncargado: true }).ok, true);
});

test('mes cerrado bloqueado: gasto tardío pasa al mes siguiente con nota', () => {
  const r = mesDestinoGasto('2026-11-20', ['2026-09', '2026-10', '2026-11']);
  assert.equal(r.mes, '2026-12');
  assert.match(r.nota, /ya estaba cerrado/);
});

test('pago imputa primero a la deuda más vieja', () => {
  const r = imputarPago([
    { id: 'd2', mes: '2026-11', saldoCentavos: 5000 },
    { id: 'd1', mes: '2026-10', saldoCentavos: 5000 },
  ], 7000);
  assert.deepEqual(r.imputaciones.map((i) => [i.deudaId, i.aplicadoCentavos]), [['d1', 5000], ['d2', 2000]]);
});

test('recargo 2% mensual y estados de cobranza', () => {
  assert.equal(recargo(100000, 2), 4000);
  assert.equal(estadoCobranza(3), 'Morosa');
  assert.equal(estadoCobranza(1), 'Atrasada');
  assert.equal(estadoCobranza(0), 'Al día');
});

test('fondo de reserva: piso $U 40.000 y marca de administración', () => {
  assert.equal(puedeUsarFondo({ saldoUYU: 50000, montoUYU: 5000, marcadoPorAdministracion: true }).ok, true);
  assert.equal(puedeUsarFondo({ saldoUYU: 42000, montoUYU: 5000, marcadoPorAdministracion: true }).ok, false);
  assert.equal(puedeUsarFondo({ saldoUYU: 90000, montoUYU: 5000, marcadoPorAdministracion: false }).ok, false);
});

test('orden urgente sin asignar >2 h en rojo', () => {
  const ahora = new Date('2026-12-22T12:00:00Z');
  assert.equal(ordenUrgenteEnRojo({ urgencia: 'Urgente', responsable: null, estado: 'Abierta', creadaEn: '2026-12-22T09:00:00Z' }, ahora), true);
  assert.equal(ordenUrgenteEnRojo({ urgencia: 'Urgente', responsable: 'Ana', estado: 'Asignada', creadaEn: '2026-12-22T09:00:00Z' }, ahora), false);
});

test('indicador sin datos no muestra 0%', () => {
  assert.equal(indicador(0, 0), 'Sin datos');
  assert.equal(indicador(1, 4), '25,0 %');
});

test('semilla cumple conteos del briefing', () => {
  const s = generarSemilla();
  assert.equal(s.edificios.length, 4);
  assert.deepEqual(s.edificios.map((e) => e.unidades), [24, 16, 12, 10]);
  for (const e of s.edificios) {
    assert.ok(Math.abs(e.unidadesDetalle.reduce((a, u) => a + u.coeficiente, 0) - 100) < 0.001, e.nombre);
  }
  assert.equal(s.insumos.length, 18);
  assert.equal(s.proveedores.length, 6);
  assert.equal(s.pedidos.length, 35);
  assert.equal(s.ordenes.length, 28);
  assert.equal(s.compras.length, 9);
  assert.equal(s.pagos.length, 140);
  assert.equal(s.pagos[0].recibo, '0001');
  assert.equal(s.liquidaciones.filter((l) => l.estado === 'Cerrada').length, 12); // 3 meses x 4 edificios
  assert.equal(s.comandos.filter((c) => c.aplicado).length, 5);
  assert.equal(s.comandos.filter((c) => !c.aplicado).length, 1);
  assert.equal(s.propuestas.length, 2);
  assert.equal(s.usuariosPrueba.length, 5);
});
