import { supabase } from './supabase.js';

// Capa de datos real: lee de Supabase con la sesión del usuario (RLS por rol
// decide qué filas llegan) y mapea a la misma forma que usa la semilla demo,
// para que las pantallas sean las mismas en ambos modos. Las escrituras van
// por las RPC transaccionales (id de comando = idempotencia).

const centavos = (v) => Math.round(Number(v || 0) * 100);
const num = (v) => Number(v || 0);

async function tabla(nombre, consulta) {
  const { data, error } = await consulta;
  if (error) return { filas: [], error: `${nombre}: ${error.message}` };
  return { filas: data || [], error: null };
}

export async function cargarPerfil(usuarioId) {
  const { data, error } = await supabase
    .from('perfiles')
    .select('id,email,nombre,rol,activo,edificio_principal_id,proveedor_id')
    .eq('id', usuarioId)
    .maybeSingle();
  if (error) throw new Error(`No se pudo leer tu perfil: ${error.message}`);
  return data;
}

export async function cargarDatosReales() {
  const consultas = await Promise.all([
    tabla('edificios', supabase.from('edificios').select('*').order('nombre')),
    tabla('unidades', supabase.from('unidades').select('*').order('codigo')),
    tabla('unidad_ocupantes', supabase.from('unidad_ocupantes').select('*').eq('activo', true)),
    tabla('pedidos', supabase.from('pedidos').select('*').order('numero', { ascending: false })),
    tabla('ordenes_trabajo', supabase.from('ordenes_trabajo').select('*').order('numero', { ascending: false })),
    tabla('insumos', supabase.from('insumos').select('*').order('nombre')),
    tabla('proveedores', supabase.from('proveedores').select('*').order('nombre_fantasia')),
    tabla('compras', supabase.from('compras').select('*').order('numero', { ascending: false })),
    tabla('presupuestos', supabase.from('presupuestos').select('*')),
    tabla('facturas_proveedor', supabase.from('facturas_proveedor').select('*')),
    tabla('liquidaciones', supabase.from('liquidaciones').select('*').order('periodo', { ascending: false })),
    tabla('liquidacion_coeficientes', supabase.from('liquidacion_coeficientes').select('*')),
    tabla('pagos', supabase.from('pagos_con_recibo').select('*').order('numero_recibo', { ascending: false })),
    tabla('preventivas', supabase.from('preventivas').select('*').eq('activa', true)),
    tabla('cargos_unidad', supabase.from('cargos_unidad').select('*')),
  ]);
  const errores = consultas.map((c) => c.error).filter(Boolean);
  const [edificios, unidades, ocupantes, pedidos, ordenes, insumos, proveedores,
    compras, presupuestos, facturas, liquidaciones, coeficientes, pagos,
    preventivas, cargos] = consultas.map((c) => c.filas);

  const hoy = new Date();
  const mesesDeudaDe = (unidadId) => {
    const vencidos = cargos.filter(
      (c) => c.unidad_id === unidadId && num(c.saldo) + num(c.recargo_pendiente) > 0
        && new Date(c.fecha_vencimiento) < hoy,
    );
    if (vencidos.some((c) => c.estado === 'Morosa')) return 3;
    return vencidos.length > 0 ? 1 : 0;
  };

  const datos = {
    edificios: edificios.map((e) => ({
      id: e.id,
      nombre: e.nombre,
      unidades: unidades.filter((u) => u.edificio_id === e.id).length,
      fondoReservaCentavos: centavos(e.fondo_reserva_saldo),
      unidadesDetalle: unidades
        .filter((u) => u.edificio_id === e.id)
        .map((u) => {
          const ocupante = ocupantes.find((o) => o.unidad_id === u.id && o.es_responsable_pago)
            || ocupantes.find((o) => o.unidad_id === u.id);
          return {
            id: u.id,
            numero: u.codigo,
            coeficiente: num(u.coeficiente),
            ocupante: ocupante ? ocupante.nombre : 'Sin ocupante cargado',
            mesesDeuda: mesesDeudaDe(u.id),
          };
        }),
    })),
    insumos: insumos.map((i) => ({
      id: i.id, nombre: i.nombre, minimo: num(i.stock_minimo),
      stock: num(i.stock_actual), costoPromedioCentavos: centavos(i.costo_promedio || i.costo_referencia),
    })),
    proveedores: proveedores.map((p) => ({
      id: p.id, nombre: p.nombre_fantasia || p.razon_social, rubro: p.rubro || '',
    })),
    pedidos: pedidos.map((p) => ({
      id: `P-${String(p.numero).padStart(4, '0')}`, uuid: p.id, titulo: p.titulo,
      tipo: p.categoria, edificioId: p.edificio_id,
      unidad: unidades.find((u) => u.id === p.unidad_id)?.codigo || '—',
      urgencia: p.prioridad === 'Alta' ? 'Media' : p.prioridad,
      estado: p.estado, creadoEn: p.creado_en,
    })),
    ordenes: ordenes.map((o) => ({
      id: `O-${String(o.numero).padStart(4, '0')}`, uuid: o.id, titulo: o.titulo,
      edificioId: o.edificio_id, ambito: o.unidad_id ? 'unidad' : 'comun',
      unidadId: o.unidad_id,
      urgencia: o.prioridad === 'Alta' ? 'Media' : o.prioridad,
      estado: o.estado === 'Pendiente' ? 'Abierta'
        : o.estado === 'Esperando conformidad' ? 'Terminada'
        : o.estado === 'Cerrada' ? 'Con conformidad'
        : o.estado === 'Cancelada' ? 'Anulada' : o.estado,
      responsable: proveedores.find((p) => p.id === o.proveedor_id)?.nombre_fantasia
        || (o.encargado_perfil_id ? 'Encargado del edificio' : null),
      proveedorId: o.proveedor_id, conformidadEncargado: Boolean(o.conformidad_encargado),
      costoCentavos: centavos(o.costo_total), creadaEn: o.creado_en,
    })),
    compras: compras.map((c) => ({
      id: `C-${String(c.numero).padStart(4, '0')}`, uuid: c.id, titulo: c.descripcion,
      monto: num(c.monto_aprobado ?? c.monto_estimado), estado: c.estado,
      presupuestos: presupuestos.filter((p) => p.compra_id === c.id).map((p) => num(p.monto_total)),
      aprobadaPorAdministracion: Boolean(c.aprobada_en),
      factura: facturas.find((f) => f.compra_id === c.id) ? num(facturas.find((f) => f.compra_id === c.id).monto) : null,
      proveedorId: c.proveedor_id,
    })),
    liquidaciones: liquidaciones.map((l) => ({
      id: l.id, edificioId: l.edificio_id, mes: String(l.periodo).slice(0, 7),
      estado: l.estado,
      gastosOrdenesCentavos: centavos(l.total_ordenes),
      sueldosServiciosCentavos: centavos(num(l.total_sueldos) + num(l.total_servicios) + num(l.total_ajustes)),
      fondoCentavos: centavos(l.monto_fondo_reserva),
      totalCentavos: centavos(l.total),
      repartoReal: coeficientes
        .filter((c) => c.liquidacion_id === l.id)
        .map((c) => ({ unidadId: c.unidad_id, centavos: centavos(c.monto_asignado) })),
    })),
    pagos: pagos.map((p) => ({
      id: p.id, recibo: p.recibo, edificioId: p.edificio_id, unidadId: p.unidad_id,
      unidad: p.unidad, mes: String(p.fecha).slice(0, 7),
      montoCentavos: centavos(p.monto), estado: 'Registrado', medio: p.medio || '',
    })),
    preventivas: preventivas.map((t) => ({ tarea: t.nombre, cadaDias: t.frecuencia_dias })),
  };
  return { datos, errores };
}

async function rpc(nombre, args) {
  const { data, error } = await supabase.rpc(nombre, args);
  if (error) throw new Error(error.message);
  if (data && data.ok === false) {
    throw new Error(data.detalle || data.error || 'La base rechazó la operación.');
  }
  return data;
}

export const crearPedidoReal = ({ edificioId, unidadId, titulo, tipo, urgencia }) =>
  rpc('crear_pedido', {
    p_comando_id: crypto.randomUUID(), p_edificio_id: edificioId, p_unidad_id: unidadId,
    p_titulo: titulo, p_descripcion: '', p_categoria: tipo, p_prioridad: urgencia,
  });

export const salidaStockReal = ({ ordenId, insumoId, cantidad }) =>
  rpc('registrar_salida_stock', {
    p_comando_id: crypto.randomUUID(), p_orden_id: ordenId,
    p_insumo_id: insumoId, p_cantidad: cantidad,
  });

export const registrarPagoReal = ({ unidadId, monto }) =>
  rpc('registrar_pago', {
    p_comando_id: crypto.randomUUID(), p_unidad_id: unidadId, p_monto: monto,
    p_medio: 'transferencia',
  });

// Al abrir el tablero: preventivas vencidas y morosidad al día (briefing).
// Si el rol no puede, la base lo rechaza y se ignora sin romper la pantalla.
export async function alAbrirTablero() {
  for (const nombre of ['generar_pedidos_preventivos', 'actualizar_morosidad']) {
    try {
      await supabase.rpc(nombre, { p_comando_id: crypto.randomUUID() });
    } catch { /* rol sin permiso: no es un error de pantalla */ }
  }
}
