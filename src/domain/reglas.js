// Motor de reglas de Inmobiliaria Ríos (fuera de componentes visuales).
// Importes en centavos enteros salvo que se indique $U.

export const CONFIG = {
  topeCompra: 25000, // $U: por encima, dos presupuestos + aprobación administración
  fondoReservaPct: 10,
  fondoPiso: 40000, // $U por edificio
  recargoMensualPct: 2,
  diaVencimiento: 10,
  facturaMaxPctSobrePresupuesto: 10,
};

export const URGENCIAS = { Baja: 10, Media: 3, Urgente: 1 }; // días para resolver

export function plazoPedido(urgencia, fechaISO) {
  const d = new Date(fechaISO);
  d.setDate(d.getDate() + (URGENCIAS[urgencia] ?? 3));
  return d.toISOString();
}

// Orden urgente sin asignar hace más de 2 horas -> rojo en tablero.
export function ordenUrgenteEnRojo(orden, ahora = new Date()) {
  if (orden.urgencia !== 'Urgente' || orden.responsable) return false;
  if (['Terminada', 'Con conformidad', 'Anulada'].includes(orden.estado)) return false;
  return (ahora - new Date(orden.creadaEn)) > 2 * 60 * 60 * 1000;
}

/**
 * Reparto de un gasto por coeficiente, suma EXACTA.
 * Regla de redondeo (documentada): cada unidad recibe floor(gasto*coef/100);
 * los centavos residuales se asignan de a uno por mayor resto fraccionario,
 * desempatando por mayor coeficiente y luego por id ascendente.
 * Así, el criterio «redondeo a la unidad de mayor coeficiente» y el fixture
 * «tres coeficientes iguales -> 33,34/33,33/33,33 desempate por id» conviven:
 * con coeficientes iguales manda el id menor; con coeficientes distintos,
 * el centavo residual va primero a la de mayor coeficiente/resto.
 */
export function repartirGasto(totalCentavos, unidades) {
  const sumaCoef = unidades.reduce((a, u) => a + u.coeficiente, 0);
  if (Math.abs(sumaCoef - 100) > 0.0001) {
    throw new Error(`Los coeficientes suman ${sumaCoef.toFixed(2)}, no 100: no se puede cerrar la liquidación.`);
  }
  const filas = unidades.map((u) => {
    const exacto = (totalCentavos * u.coeficiente) / 100;
    return { unidadId: u.id, coeficiente: u.coeficiente, centavos: Math.floor(exacto), resto: exacto - Math.floor(exacto) };
  });
  let residual = totalCentavos - filas.reduce((a, f) => a + f.centavos, 0);
  const orden = [...filas].sort((a, b) =>
    b.resto - a.resto || b.coeficiente - a.coeficiente || String(a.unidadId).localeCompare(String(b.unidadId)));
  let i = 0;
  while (residual > 0) { orden[i % orden.length].centavos += 1; residual -= 1; i += 1; }
  return filas;
}

// Cierre con coeficientes congelados: guarda copia; cambiar coeficientes después no lo altera.
export function cerrarLiquidacion({ edificioId, mes, gastoCentavos, unidades, reglaRedondeo = 'mayor-resto-mayor-coeficiente-id' }) {
  const coeficientesCongelados = unidades.map((u) => ({ id: u.id, coeficiente: u.coeficiente }));
  const reparto = repartirGasto(gastoCentavos, coeficientesCongelados);
  return {
    edificioId, mes, gastoCentavos, coeficientesCongelados, reglaRedondeo, reparto,
    sumaEmitidaCentavos: reparto.reduce((a, f) => a + f.centavos, 0),
    estado: 'Cerrada',
  };
}

// Depósito: stock nunca negativo; salida usa costo promedio vigente.
export function costoPromedioTrasRecepcion({ stock, costoPromedioCentavos }, cantidadRecibida, costoUnitarioCentavos) {
  const nuevoStock = stock + cantidadRecibida;
  if (nuevoStock === 0) return 0;
  return Math.round((stock * costoPromedioCentavos + cantidadRecibida * costoUnitarioCentavos) / nuevoStock);
}

export function salidaDeposito(insumo, cantidad, ordenId) {
  if (!ordenId) return { ok: false, error: 'Toda salida del depósito queda atada a una orden de trabajo.' };
  if (cantidad > insumo.stock) {
    return {
      ok: false,
      faltante: cantidad - insumo.stock,
      error: `No hay ${insumo.nombre} suficientes en el depósito: hay ${insumo.stock} y se pidieron ${cantidad}. Se creó una solicitud de compra por el faltante y la orden pasa a «Esperando material».`,
      generaSolicitudCompra: true,
      nuevoEstadoOrden: 'Esperando material',
    };
  }
  return {
    ok: true,
    nuevoStock: insumo.stock - cantidad,
    costoSalidaCentavos: cantidad * insumo.costoPromedioCentavos, // costo vigente al momento de la salida
  };
}

// Compras
export function requisitosCompra(montoUYU) {
  return montoUYU > CONFIG.topeCompra
    ? { presupuestosMinimos: 2, requiereAprobacionAdministracion: true }
    : { presupuestosMinimos: 1, requiereAprobacionAdministracion: false };
}

export function puedeRecibirCompra(compra) {
  const req = requisitosCompra(compra.monto);
  if ((compra.presupuestos?.length ?? 0) < req.presupuestosMinimos) {
    return { ok: false, error: `Toda compra necesita al menos ${req.presupuestosMinimos} presupuesto(s) cargado(s).` };
  }
  if (req.requiereAprobacionAdministracion && !compra.aprobadaPorAdministracion) {
    return { ok: false, error: `La compra supera el tope de $U ${CONFIG.topeCompra.toLocaleString('es-UY')}: no se puede recibir sin aprobación de administración.` };
  }
  return { ok: true };
}

// Proveedor: factura máx +10% sobre presupuesto aprobado sin nueva aprobación.
export function facturaProveedorValida(presupuestoAprobado, factura, nuevaAprobacion = false) {
  const limite = presupuestoAprobado * (1 + CONFIG.facturaMaxPctSobrePresupuesto / 100);
  if (factura <= limite || nuevaAprobacion) return { ok: true, limite };
  return { ok: false, limite, error: `La factura supera en más de un 10 % el presupuesto aprobado (límite $U ${limite.toLocaleString('es-UY')}). Hace falta una nueva aprobación.` };
}

export function puedeCerrarOrdenProveedor(orden) {
  if (orden.proveedorId && !orden.conformidadEncargado) {
    return { ok: false, error: 'La orden de un proveedor solo se cierra con la conformidad del encargado.' };
  }
  return { ok: true };
}

// Origen del gasto
export function destinoGastoOrden(orden) {
  return orden.ambito === 'unidad'
    ? { tipo: 'particular', unidadId: orden.unidadId }
    : { tipo: 'comun', edificioId: orden.edificioId };
}

// Mes cerrado bloqueado: gasto tardío pasa al mes siguiente con nota.
export function mesDestinoGasto(fechaGastoISO, mesesCerrados) {
  let [anio, mes] = fechaGastoISO.slice(0, 7).split('-').map(Number);
  let nota = null;
  const clave = () => `${anio}-${String(mes).padStart(2, '0')}`;
  while (mesesCerrados.includes(clave())) {
    nota = `Gasto de ${clave()} imputado al mes siguiente porque ese mes ya estaba cerrado.`;
    mes += 1; if (mes > 12) { mes = 1; anio += 1; }
  }
  return { mes: clave(), nota };
}

// Fondo de reserva
export function alertaFondo(saldoUYU) { return saldoUYU < CONFIG.fondoPiso; }
export function puedeUsarFondo({ saldoUYU, montoUYU, marcadoPorAdministracion }) {
  if (!marcadoPorAdministracion) return { ok: false, error: 'Un gasto extraordinario se paga con el fondo solo si administración lo marca.' };
  if (saldoUYU - montoUYU < CONFIG.fondoPiso) return { ok: false, error: `El fondo no puede bajar del piso de $U ${CONFIG.fondoPiso.toLocaleString('es-UY')} por edificio.` };
  return { ok: true };
}

// Cobranza: recargo 2% mensual tras vencer el día 10; pago imputa a deuda más vieja.
export function recargo(deudaCentavos, mesesAtraso) {
  return Math.round(deudaCentavos * (CONFIG.recargoMensualPct / 100) * Math.max(0, mesesAtraso));
}

export function imputarPago(deudas, pagoCentavos) {
  // deudas: [{id, mes, saldoCentavos}] -> ordenadas por mes ascendente (más vieja primero)
  const ordenadas = [...deudas].sort((a, b) => a.mes.localeCompare(b.mes));
  let restante = pagoCentavos;
  const imputaciones = [];
  for (const d of ordenadas) {
    if (restante <= 0) break;
    const aplicado = Math.min(d.saldoCentavos, restante);
    if (aplicado > 0) imputaciones.push({ deudaId: d.id, mes: d.mes, aplicadoCentavos: aplicado });
    restante -= aplicado;
  }
  return { imputaciones, saldoAFavorCentavos: restante };
}

export function estadoCobranza(mesesDeuda) {
  if (mesesDeuda > 2) return 'Morosa';
  if (mesesDeuda >= 1) return 'Atrasada';
  return 'Al día';
}

// Indicadores: sin denominador -> «Sin datos», nunca 0%.
export function indicador(numerador, denominador) {
  if (!denominador) return 'Sin datos';
  return `${((numerador / denominador) * 100).toFixed(1).replace('.', ',')} %`;
}

export const fmtUYU = (centavos) =>
  `$U ${(centavos / 100).toLocaleString('es-UY', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
