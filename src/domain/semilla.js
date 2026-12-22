// Semilla sintética determinista (mismos conteos que supabase/seed.sql).
// Todos los nombres, correos y celulares son inventados.

function coeficientes(n, semilla) {
  const pesos = Array.from({ length: n }, (_, i) => 1 + ((i * 7 + semilla) % 5) * 0.35);
  const total = pesos.reduce((a, b) => a + b, 0);
  const coefs = pesos.map((p) => Math.round((p / total) * 10000) / 100);
  const dif = Math.round((100 - coefs.reduce((a, b) => a + b, 0)) * 100) / 100;
  coefs[0] = Math.round((coefs[0] + dif) * 100) / 100;
  return coefs;
}

const EDIFICIOS = [
  { id: 'ed-rambla', nombre: 'Edificio Rambla Norte', unidades: 24, nota: 'Ascensor y garaje', encargado: 'Encargado Rambla (sintético)' },
  { id: 'ed-plaza', nombre: 'Edificio Plaza Chica', unidades: 16, nota: 'Ascensor', encargado: 'Encargada Plaza (sintética)' },
  { id: 'ed-platanos', nombre: 'Edificio Los Plátanos', unidades: 12, nota: 'Sin ascensor', encargado: 'Encargado Plátanos (sintético)' },
  { id: 'ed-patio', nombre: 'Edificio Patio Azul', unidades: 10, nota: 'Con portería', encargado: 'Portera Patio Azul (sintética)' },
];

export function generarSemilla() {
  const edificios = EDIFICIOS.map((e, idx) => {
    const coefs = coeficientes(e.unidades, idx + 3);
    return {
      ...e,
      fondoReservaCentavos: [3875000, 5120000, 4480000, 3960000][idx],
      unidadesDetalle: coefs.map((c, i) => ({
        id: `${e.id}-u${String(i + 1).padStart(2, '0')}`,
        numero: `${Math.floor(i / 4) + 1}0${(i % 4) + 1}`,
        coeficiente: c,
        propietario: `Propietario sintético ${idx + 1}-${i + 1}`,
        ocupante: i % 3 === 0 ? `Inquilino sintético ${idx + 1}-${i + 1}` : 'Propietario ocupante',
        mesesDeuda: i % 11 === 0 ? 3 : i % 5 === 0 ? 1 : 0,
      })),
    };
  });

  const insumosBase = [
    ['Lámpara LED de 9 W', 95, 20], ['Tubo LED de 18 W', 210, 10], ['Cinta aisladora', 60, 10],
    ['Fusible', 45, 15], ['Limpiador desinfectante de 5 litros', 420, 6], ['Hipoclorito de 5 litros', 180, 8],
    ['Bolsas de residuos por 30', 140, 12], ['Canilla de servicio', 650, 3], ['Flexible de 40 cm', 190, 6],
    ['Pila AA por 4', 160, 5], ['Cerradura de embutir', 1450, 2], ['Picaporte', 380, 4],
    ['Silicona neutra', 290, 6], ['Disyuntor 25 A', 890, 3], ['Llave térmica 16 A', 540, 4],
    ['Pintura látex 4 litros', 1650, 2], ['Rodillo de lana', 240, 5], ['Guantes de trabajo (par)', 180, 10],
  ];
  const insumos = insumosBase.map(([nombre, precio, minimo], i) => ({
    id: `ins-${String(i + 1).padStart(2, '0')}`, nombre, minimo,
    stock: minimo + ((i * 3) % 14) - (i === 1 ? 6 : 0),
    costoPromedioCentavos: precio * 100,
  }));

  const proveedores = [
    'Ascensores del Puerto (sintético)', 'Electricista M. Sintético', 'Sanitaria La Canilla (sintética)',
    'Herrería Portones Sur (sintética)', 'Limpieza Brillo Total (sintética)', 'Pintor J. Sintético',
  ].map((nombre, i) => ({ id: `prov-${i + 1}`, nombre, rubro: ['Ascensores', 'Electricidad', 'Sanitaria', 'Herrería', 'Limpieza', 'Pintura'][i] }));

  const tipos = ['Iluminación', 'Sanitaria', 'Eléctrica', 'Ascensor', 'Portón y accesos', 'Limpieza', 'Humedades', 'Otros'];
  const titulos = ['Luces del palier quemadas', 'Pérdida de agua en el baño', 'Portón del garaje no cierra', 'Ascensor detenido en planta baja',
    'Humedad en techo', 'Canilla que gotea', 'Limpieza de tanques', 'Timbre sin funcionar', 'Puerta de acceso dura', 'Foco de emergencia apagado'];
  const estadosPedido = ['Nuevo', 'En revisión', 'Convertido en orden', 'Rechazado', 'Cerrado'];
  const pedidos = Array.from({ length: 35 }, (_, i) => ({
    id: `P-${String(i + 1).padStart(4, '0')}`,
    titulo: titulos[i % titulos.length], tipo: tipos[i % tipos.length],
    edificioId: edificios[i % 4].id,
    unidad: edificios[i % 4].unidadesDetalle[i % edificios[i % 4].unidades].numero,
    urgencia: i % 7 === 0 ? 'Urgente' : i % 3 === 0 ? 'Media' : 'Baja',
    estado: estadosPedido[i % estadosPedido.length],
    creadoEn: new Date(Date.now() - (i + 1) * 5 * 3600 * 1000).toISOString(),
  }));

  const estadosOrden = ['Abierta', 'Asignada', 'Esperando material', 'Esperando presupuesto', 'En curso', 'Terminada', 'Con conformidad', 'Anulada'];
  const ordenes = Array.from({ length: 28 }, (_, i) => ({
    id: `O-${String(i + 1).padStart(4, '0')}`,
    titulo: titulos[(i + 2) % titulos.length],
    edificioId: edificios[i % 4].id,
    ambito: i % 6 === 5 ? 'unidad' : 'comun',
    unidadId: edificios[i % 4].unidadesDetalle[i % edificios[i % 4].unidades].id,
    urgencia: i % 8 === 0 ? 'Urgente' : i % 3 === 0 ? 'Media' : 'Baja',
    estado: estadosOrden[i % estadosOrden.length],
    responsable: i % 8 === 0 ? null : (i % 2 ? proveedores[i % 6].nombre : edificios[i % 4].encargado),
    proveedorId: i % 2 ? proveedores[i % 6].id : null,
    conformidadEncargado: estadosOrden[i % estadosOrden.length] === 'Con conformidad',
    costoCentavos: (1800 + (i * 733) % 22000) * 100,
    creadaEn: new Date(Date.now() - (i % 8 === 0 ? 4 : i + 2) * 3600 * 1000).toISOString(),
  }));
  // Caso de aceptación visible: portón Los Plátanos
  ordenes[0] = { ...ordenes[0], titulo: 'Reparación de portón (caso de aceptación)', edificioId: 'ed-platanos', ambito: 'comun', estado: 'Con conformidad', proveedorId: 'prov-4', responsable: proveedores[3].nombre, conformidadEncargado: true, costoCentavos: 3350000 };

  const estadosCompra = ['Solicitada', 'Con presupuestos', 'Aprobada', 'Recibida parcial', 'Recibida', 'Facturada'];
  const compras = Array.from({ length: 9 }, (_, i) => {
    const monto = i === 0 ? 31000 : 2400 + ((i * 4177) % 28000);
    return {
      id: `C-${String(i + 1).padStart(4, '0')}`,
      titulo: i === 0 ? 'Compra para orden de portón Los Plátanos' : `Compra de insumos ${i + 1}`,
      monto, estado: estadosCompra[i % estadosCompra.length],
      presupuestos: monto > 25000 ? [31000, 32800] : [monto],
      aprobadaPorAdministracion: monto > 25000,
      factura: i === 0 ? 33500 : null,
      proveedorId: proveedores[i % 6].id,
    };
  });

  const meses = ['2026-09', '2026-10', '2026-11', '2026-12'];
  const liquidaciones = edificios.flatMap((e) => meses.map((mes, mi) => ({
    id: `liq-${e.id}-${mes}`, edificioId: e.id, mes,
    estado: mi < 3 ? 'Cerrada' : 'Abierta',
    gastosOrdenesCentavos: (42000 + mi * 3100 + e.unidades * 900) * 100,
    sueldosServiciosCentavos: (61000 + e.unidades * 1400) * 100,
  })));

  const pagos = Array.from({ length: 140 }, (_, i) => {
    const e = edificios[i % 4];
    const u = e.unidadesDetalle[i % e.unidades];
    return {
      id: `pago-${i + 1}`, recibo: String(i + 1).padStart(4, '0'),
      edificioId: e.id, unidadId: u.id, unidad: u.numero,
      mes: meses[i % 4], montoCentavos: (6800 + (i * 389) % 9000) * 100,
      estado: i === 137 ? 'Anulado' : 'Registrado',
      medio: i % 2 ? 'Transferencia' : 'Red de cobranza',
    };
  });

  return {
    edificios, insumos, proveedores, pedidos, ordenes, compras, liquidaciones, pagos,
    preventivas: [
      { tarea: 'Revisión de luces de emergencia', cadaDias: 90 },
      { tarea: 'Control de extintores', cadaDias: 180 },
      { tarea: 'Limpieza de tanque de agua', cadaDias: 180 },
      { tarea: 'Revisión de portón', cadaDias: 60 },
    ],
    comandos: Array.from({ length: 6 }, (_, i) => ({
      id: `cmd-semilla-${i + 1}`, tipo: ['crear_pedido', 'convertir_orden', 'salida_deposito', 'aprobar_compra', 'registrar_pago', 'cerrar_mes'][i],
      entidad: ['pedidos', 'ordenes', 'deposito', 'compras', 'pagos', 'liquidaciones'][i],
      actor: i % 2 ? 'administracion@rios.example.com' : 'compras@rios.example.com',
      revisionEsperada: i + 1, aplicado: i < 5,
    })),
    propuestas: [
      { id: 'prop-1', registro: 'ins-02', cambios: 'Subir mínimo de tubo LED a 14', motivo: 'Consumo de palieres', creador: 'compras@rios.example.com', decision: 'Pendiente', decisor: null },
      { id: 'prop-2', registro: 'ed-rambla', cambios: 'Cambiar coeficiente unidad 101', motivo: 'Relevamiento', creador: 'administracion@rios.example.com', decision: 'Rechazada', decisor: 'administracion@rios.example.com' },
    ],
    usuariosPrueba: [
      { rol: 'administracion', correo: 'administracion@rios.example.com' },
      { rol: 'compras', correo: 'compras@rios.example.com' },
      { rol: 'encargado', correo: 'encargado@rios.example.com' },
      { rol: 'proveedor', correo: 'proveedor@rios.example.com' },
      { rol: 'copropietario', correo: 'copropietario@rios.example.com' },
    ],
  };
}
