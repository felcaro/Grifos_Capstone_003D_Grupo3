import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import '../models/movimiento_tesoreria.dart';
import '../services/supabase_service.dart';
import '../models/campana_economica.dart';

class TesoreriaScreen extends StatefulWidget {
  const TesoreriaScreen({super.key});

  @override
  State<TesoreriaScreen> createState() => _TesoreriaScreenState();
}

class _TesoreriaScreenState extends State<TesoreriaScreen> {
  // ──────────────────────────────────────────────
  // 1. UNA SOLA INSTANCIA DE SERVICIO (fix #1)
  // ──────────────────────────────────────────────
  final SupabaseService _db = SupabaseService();
  final ScrollController _scrollController = ScrollController();

  // ──────────────────────────────────────────────
  // 2. ESTADO UNIFICADO (fix #3: _cargando → _isLoading)
  // ──────────────────────────────────────────────
  List<MovimientoTesoreria> _movimientos = [];
  List<CampanaEconomica> _campanas = [];
  bool _isLoading = true;
  bool _cargandoMas = false;
  bool _hayMasDatos = true;

  static const int _limitePorPagina = 15;
  int _offsetActual = 0;

  // Filtros
  String _busquedaQuery = '';
  String _filtroTipo = 'todos';
  String? _filtroCampanaId;

    // ──────────────────────────────────────────────
    // CONSTANTES DE NEGOCIO
    // ──────────────────────────────────────────────
    static const double _montoMaximo = 999_999_999; // 999.999.999
    static const double _montoMinimo = 1;

    // Totales (calculados SIEMPRE sobre _movimientos COMPLETO, no filtrado)
    double _totalIngresos = 0;
    double _totalEgresos = 0;
    double get _saldoTotal => _totalIngresos - _totalEgresos;

    /// Valida que el monto esté en rango permitido
    String? _validarMonto(double monto, {bool esEgreso = false}) {
      if (monto < _montoMinimo) return 'El monto debe ser al menos $_montoMinimo';
      if (monto > _montoMaximo) return 'El monto no puede superar $_montoMaximo';
      if (esEgreso && monto > _saldoTotal) {
        return 'Saldo insuficiente. Disponible: \$${_saldoTotal.toStringAsFixed(0)}';
      }
      // Validar que el nuevo saldo total no supere el tope
      final nuevoSaldo = esEgreso ? _saldoTotal - monto : _saldoTotal + monto;
      if (nuevoSaldo > _montoMaximo) {
        return 'La operación superaría el saldo máximo permitido (\$_montoMaximo)';
      }
      return null;
    }

  // ──────────────────────────────────────────────
  // 3. CICLO DE VIDA
  // ──────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _cargarPrimeraPagina(); // ← ÚNICO punto de entrada
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // ──────────────────────────────────────────────
  // 4. PAGINACIÓN INFINITA (ScrollListener)
  // ──────────────────────────────────────────────
  void _onScroll() {
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 200 &&
        !_cargandoMas &&
        _hayMasDatos) {
      _cargarMasMovimientos();
    }
  }

    // ──────────────────────────────────────────────
  // 5. CARGA INICIAL (PÁGINA 1) — fix #2 y #4
  // ──────────────────────────────────────────────
  Future<void> _cargarPrimeraPagina() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _offsetActual = 0;
      _hayMasDatos = true;
    });

    try {
      final nuevos = await _db.obtenerMovimientosTesoreriaPaginados(
        offset: 0,
        limite: _limitePorPagina,
      );
      final campanas = await _db.obtenerCampanasEconomicas();
      // Obtener totales REALES de toda la BD (no solo página 1)
      final totales = await _db.obtenerTotalesTesoreria();

      if (!mounted) return;
      _actualizarEstadoCon(nuevos, campanas, totales, esPaginaInicial: true);
    } catch (e) {
      _mostrarError('Error al cargar movimientos: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

    // ──────────────────────────────────────────────
  // 5b. REFRESCAR LISTA (página 1) + TOTALES REALES DE BD
  //     Se usa tras CREAR / EDITAR / ELIMINAR para que la UI
  //     muestre el movimiento inmediatamente y los totales correctos.
  // ──────────────────────────────────────────────
  Future<void> _refrescarListaYTotales() async {
    try {
      // Cargar página 1 (lista visible) + totales reales de BD en paralelo
      final resultados = await Future.wait([
        _db.obtenerMovimientosTesoreriaPaginados(offset: 0, limite: _limitePorPagina),
        _db.obtenerTotalesTesoreria(),
      ]);

      if (!mounted) return;
      final nuevos = resultados[0] as List<MovimientoTesoreria>;
      final totales = resultados[1] as Map<String, double>;

      _actualizarEstadoCon(nuevos, _campanas, totales, esPaginaInicial: true);
    } catch (e) {
      print('Error al refrescar lista y totales: $e');
      // Fallback: al menos totales
      await _cargarTotalesLegacy();
    }
  }

  // ──────────────────────────────────────────────
  // 5c. CARGA SOLO TOTALES (fallback legacy)
  // ──────────────────────────────────────────────
  Future<void> _cargarTotalesLegacy() async {
    try {
      final totales = await _db.obtenerTotalesTesoreria();
      if (!mounted) return;
      setState(() {
        _totalIngresos = totales['ingresos'] ?? 0;
        _totalEgresos = totales['egresos'] ?? 0;
      });
    } catch (e) {
      print('Error al cargar totales: $e');
    }
  }

  // ──────────────────────────────────────────────
  // 6. CARGA PÁGINAS SIGUIENTES
  // ──────────────────────────────────────────────
  Future<void> _cargarMasMovimientos() async {
    setState(() => _cargandoMas = true);

    try {
      final nuevos = await _db.obtenerMovimientosTesoreriaPaginados(
        offset: _offsetActual,
        limite: _limitePorPagina,
      );

      if (!mounted) return;
      _actualizarEstadoCon(nuevos, [], null, esPaginaInicial: false);
    } catch (e) {
      print('Error al cargar más filas: $e');
    } finally {
      if (mounted) setState(() => _cargandoMas = false);
    }
  }

  // ──────────────────────────────────────────────
  // 7. LÓGICA CENTRAL DE ACTUALIZACIÓN DE ESTADO
  //    (elimina duplicación _cargarDatos / _cargarPrimeraPagina)
  // ──────────────────────────────────────────────
  void _actualizarEstadoCon(
    List<MovimientoTesoreria> nuevos,
    List<CampanaEconomica> campanas,
    Map<String, double>? totales, {
    required bool esPaginaInicial,
  }) {
    setState(() {
      if (esPaginaInicial) {
        _movimientos = nuevos;
        _campanas = campanas;
        // Totales vienen de la BD (SUM real), no de la página
        if (totales != null) {
          _totalIngresos = totales['ingresos'] ?? 0;
          _totalEgresos = totales['egresos'] ?? 0;
        }
      } else {
        _movimientos.addAll(nuevos);
        // En páginas siguientes NO recalculamos totales (ya vienen de BD)
      }
      _offsetActual = _movimientos.length;
      _hayMasDatos = nuevos.length < _limitePorPagina;
    });
  }

  // ──────────────────────────────────────────────
  // 8. FILTROS EN MEMORIA (sobre _movimientos YA CARGADOS)
  // ──────────────────────────────────────────────
  List<MovimientoTesoreria> get _movimientosFiltrados {
    return _movimientos.where((m) {
      if (_filtroTipo != 'todos' && m.tipo.toLowerCase() != _filtroTipo) {
        return false;
      }
      if (_filtroCampanaId != null && m.campanaId != _filtroCampanaId) {
        return false;
      }
      if (_busquedaQuery.isNotEmpty) {
        final q = _busquedaQuery.toLowerCase();
        if (!m.descripcion.toLowerCase().contains(q)) return false;
      }
      return true;
    }).toList();
  }

  // ──────────────────────────────────────────────
  // 9. HELPERS UI
  // ──────────────────────────────────────────────
  void _mostrarError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red),
    );
  }

  void _mostrarExito(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.green),
    );
  }

  // ──────────────────────────────────────────────
  // 10. UI — BARRA BÚSQUEDA / FILTROS
  // ──────────────────────────────────────────────
  Widget _buildBarraBusquedaYFiltros() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Column(
        children: [
          TextField(
            decoration: InputDecoration(
              hintText: 'Buscar por descripción...',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _busquedaQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(() => _busquedaQuery = ''),
                    )
                  : null,
              filled: true,
              fillColor: Colors.grey.shade100,
              contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
            onChanged: (val) => setState(() => _busquedaQuery = val),
          ),
          const SizedBox(height: 10),

          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildFilterChip('Todos', 'todos', Colors.red),
                const SizedBox(width: 8),
                _buildFilterChip('Solo Ingresos', 'ingreso', Colors.green,
                    avatar: const Icon(Icons.arrow_downward, color: Colors.green, size: 16)),
                const SizedBox(width: 8),
                _buildFilterChip('Solo Egresos', 'egreso', Colors.red,
                    avatar: const Icon(Icons.arrow_upward, color: Colors.red, size: 16)),
              ],
            ),
          ),

          if (_campanas.isNotEmpty) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String?>(
              value: _filtroCampanaId,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Filtrar por Campaña Económica',
                prefixIcon: const Icon(Icons.campaign),
                filled: true,
                fillColor: Colors.grey.shade100,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Todas las campañas / General'),
                ),
                ..._campanas.map((c) => DropdownMenuItem<String?>(
                      value: c.id,
                      child: Text(c.nombre, overflow: TextOverflow.ellipsis),
                    )),
              ],
              onChanged: (val) => setState(() => _filtroCampanaId = val),
            ),
          ],
        ],
      ),
    );
  }

    Widget _buildFilterChip(String label, String value, MaterialColor color,
      {Widget? avatar}) {
    return FilterChip(
      label: Text(label),
      avatar: avatar,
      selected: _filtroTipo == value,
      onSelected: (_) => setState(() => _filtroTipo = value),
      selectedColor: color.shade100,
      checkmarkColor: color.shade800,
    );
  }

  // ──────────────────────────────────────────────
  // 11. UI — BALANCE CARD
  // ──────────────────────────────────────────────
  Widget _buildBalanceCard() {
    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            const Text('Saldo Disponible', style: TextStyle(color: Colors.grey, fontSize: 14)),
            const SizedBox(height: 5),
            Text(
              '\$${_saldoTotal.toStringAsFixed(0)}',
              style: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.bold,
                color: _saldoTotal >= 0 ? Colors.green.shade800 : Colors.red.shade800,
              ),
            ),
            const Divider(height: 30),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _buildTotalRow(Icons.arrow_circle_down, 'Ingresos', _totalIngresos, Colors.green),
                _buildTotalRow(Icons.arrow_circle_up, 'Egresos', _totalEgresos, Colors.red),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTotalRow(IconData icon, String label, double monto, Color color) {
    return Row(
      children: [
        Icon(icon, color: color),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
            Text('\$${monto.toStringAsFixed(0)}',
                style: TextStyle(fontWeight: FontWeight.bold, color: color)),
          ],
        ),
      ],
    );
  }

  // ──────────────────────────────────────────────
  // 12. MODAL REGISTRO (FAB)
  // ──────────────────────────────────────────────
  void _abrirModalRegistro() {
    final montoCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    String tipoSel = 'ingreso';
    Uint8List? imgBytes;
    String extImg = 'jpg';
    String? campanaSelId;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          Future<void> pick(ImageSource src) async {
            final picked = await ImagePicker().pickImage(source: src, imageQuality: 70);
            if (picked != null) {
              final bytes = await picked.readAsBytes();
              final ext = picked.name.split('.').last;
              setModalState(() {
                imgBytes = bytes;
                extImg = ext.isNotEmpty ? ext : 'jpg';
              });
            }
          }

          return Padding(
            padding: EdgeInsets.only(
              top: 20,
              left: 20,
              right: 20,
              bottom: MediaQuery.of(context).viewInsets.bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Registrar Movimiento',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 15),
                  Row(
                    children: [
                      Expanded(
                        child: ChoiceChip(
                          label: const Center(child: Text('Ingreso')),
                          selected: tipoSel == 'ingreso',
                          selectedColor: Colors.green.shade100,
                          onSelected: (v) => setModalState(() => tipoSel = 'ingreso'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ChoiceChip(
                          label: const Center(child: Text('Egreso / Gasto')),
                          selected: tipoSel == 'egreso',
                          selectedColor: Colors.red.shade100,
                          onSelected: (v) => setModalState(() => tipoSel = 'egreso'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 15),
                                    TextField(
                    controller: montoCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*')),
                      LengthLimitingTextInputFormatter(12), // máx 999.999.999
                    ],
                    decoration: InputDecoration(
                      labelText: 'Monto (\$)',
                      prefixIcon: const Icon(Icons.attach_money),
                      border: const OutlineInputBorder(),
                      hintText: 'Máx. 999.999.999',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: descCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Descripción / Motivo *',
                      hintText: 'Ej: Compra repuesto Carro B-1',
                      prefixIcon: Icon(Icons.description),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    initialValue: campanaSelId,
                    decoration: const InputDecoration(
                      labelText: 'Campaña Económica (Opcional)',
                      prefixIcon: Icon(Icons.campaign),
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Ninguna / Movimiento General'),
                      ),
                      ..._campanas.map((c) => DropdownMenuItem<String?>(
                            value: c.id,
                            child: Text(c.nombre),
                          )),
                    ],
                    onChanged: (v) => setModalState(() => campanaSelId = v),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => pick(ImageSource.camera),
                        icon: const Icon(Icons.camera_alt),
                        label: const Text('Cámara'),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: () => pick(ImageSource.gallery),
                        icon: const Icon(Icons.photo_library),
                        label: const Text('Galería'),
                      ),
                    ],
                  ),
                  if (imgBytes != null) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.memory(imgBytes!, width: 60, height: 60, fit: BoxFit.cover),
                        ),
                        const SizedBox(width: 10),
                        const Text('Comprobante adjuntado',
                            style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.delete, color: Colors.red),
                          onPressed: () => setModalState(() => imgBytes = null),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red.shade800,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                                            onPressed: () async {
                        final montoTxt = montoCtrl.text.trim();
                        final desc = descCtrl.text.trim();
                        if (montoTxt.isEmpty || desc.isEmpty) {
                          _mostrarError('Ingresa el monto y la descripción');
                          return;
                        }
                        final monto = double.tryParse(montoTxt);
                        if (monto == null) {
                          _mostrarError('Monto inválido');
                          return;
                        }

                        // Validaciones de negocio
                        final errorMonto = _validarMonto(monto, esEgreso: tipoSel == 'egreso');
                        if (errorMonto != null) {
                          _mostrarError(errorMonto);
                          return;
                        }

                        Navigator.pop(ctx);
                        setState(() => _isLoading = true);

                        try {
                          String? boletaUrl;
                          if (imgBytes != null) {
                            boletaUrl = await _db.subirComprobanteBoleta(imgBytes!, extImg);
                          }
                          await _db.registrarMovimientoTesoreria(
                            tipo: tipoSel,
                            monto: monto,
                            descripcion: desc,
                            campanaId: campanaSelId,
                            boletaUrl: boletaUrl,
                          );
                          _mostrarExito('Movimiento registrado');
                          await _refrescarListaYTotales(); // Lista + totales reales
                        } catch (e) {
                          _mostrarError('Error al guardar: $e');
                        } finally {
                          if (mounted) setState(() => _isLoading = false);
                        }
                      },
                      child: const Text('Guardar Registro',
                          style: TextStyle(color: Colors.white, fontSize: 16)),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ──────────────────────────────────────────────
  // 13. MODAL EDICIÓN
  // ──────────────────────────────────────────────
  void _abrirModalEdicion(MovimientoTesoreria m) {
    final montoCtrl = TextEditingController(text: m.monto.toStringAsFixed(0));
    final descCtrl = TextEditingController(text: m.descripcion);
    String tipoSel = m.tipo;
    String? campanaSelId = m.campanaId;
    final String? boletaUrlActual = m.boletaUrl;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) => Padding(
          padding: EdgeInsets.only(
            top: 20,
            left: 20,
            right: 20,
            bottom: MediaQuery.of(context).viewInsets.bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Editar Movimiento',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 15),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'ingreso', label: Text('Ingreso')),
                    ButtonSegment(value: 'egreso', label: Text('Egreso')),
                  ],
                  selected: {tipoSel},
                  onSelectionChanged: (s) => setModalState(() => tipoSel = s.first),
                ),
                const SizedBox(height: 15),
                                TextField(
                  controller: montoCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*')),
                    LengthLimitingTextInputFormatter(12),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Monto (\$)',
                    border: OutlineInputBorder(),
                    hintText: 'Máx. 999.999.999',
                  ),
                ),
                const SizedBox(height: 15),
                TextField(
                  controller: descCtrl,
                  decoration: const InputDecoration(labelText: 'Descripción / Motivo', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 15),
                DropdownButtonFormField<String?>(
                  initialValue: campanaSelId,
                  decoration: const InputDecoration(labelText: 'Campaña Económica (Opcional)', border: OutlineInputBorder()),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('Ninguna / Movimiento General')),
                    ..._campanas.map((c) => DropdownMenuItem<String?>(value: c.id, child: Text(c.nombre))),
                  ],
                  onChanged: (v) => setModalState(() => campanaSelId = v),
                ),
                const SizedBox(height: 20),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red.shade800,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                                    onPressed: () async {
                    final montoTxt = montoCtrl.text.trim();
                    final desc = descCtrl.text.trim();
                    if (montoTxt.isEmpty || desc.isEmpty) {
                      _mostrarError('Completa todos los campos');
                      return;
                    }
                    final monto = double.tryParse(montoTxt);
                    if (monto == null) {
                      _mostrarError('Monto inválido');
                      return;
                    }

                    // Validaciones de negocio (considerar el cambio de tipo)
                    final esEgresoNuevo = tipoSel == 'egreso';
                    final errorMonto = _validarMonto(monto, esEgreso: esEgresoNuevo);
                    if (errorMonto != null) {
                      _mostrarError(errorMonto);
                      return;
                    }

                    Navigator.pop(ctx);
                    try {
                      await _db.actualizarMovimientoTesoreria(
                        id: m.id,
                        tipo: tipoSel,
                        monto: monto,
                        descripcion: desc,
                        campanaId: campanaSelId,
                        boletaUrl: boletaUrlActual,
                      );
                      _mostrarExito('Movimiento actualizado');
                      await _refrescarListaYTotales(); // Lista + totales reales
                    } catch (e) {
                      _mostrarError('Error al actualizar: $e');
                    }
                  },
                  child: const Text('Guardar Cambios', style: TextStyle(color: Colors.white)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ──────────────────────────────────────────────
  // 14. ELIMINAR
  // ──────────────────────────────────────────────
  void _confirmarEliminacion(MovimientoTesoreria m) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Eliminar movimiento?'),
        content: Text(
          'Se eliminará "${m.descripcion}" por \$${m.monto.toStringAsFixed(0)} y su comprobante si existe.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        try {
                          await _db.eliminarMovimientoTesoreria(id: m.id, boletaUrl: m.boletaUrl);
                          _mostrarExito('Registro eliminado');
                          await _refrescarListaYTotales(); // Lista + totales reales
                        } catch (e) {
                          _mostrarError('Error al eliminar: $e');
                        }
                      },
                      child: const Text('Eliminar', style: TextStyle(color: Colors.white)),
                    ),
        ],
      ),
    );
  }

  // ──────────────────────────────────────────────
  // 15. VER COMPROBANTE
  // ──────────────────────────────────────────────
  void _mostrarComprobanteDialog(String url) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppBar(
              title: const Text('Comprobante / Boleta', style: TextStyle(fontSize: 16)),
              backgroundColor: Colors.red.shade800,
              foregroundColor: Colors.white,
              automaticallyImplyLeading: false,
              actions: [IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx))],
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Image.network(
                url,
                fit: BoxFit.contain,
                loadingBuilder: (c, child, prog) => prog == null
                    ? child
                    : const SizedBox(height: 200, child: Center(child: CircularProgressIndicator())),
                errorBuilder: (c, e, s) => const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('No se pudo cargar la imagen'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ──────────────────────────────────────────────
  // 16. BUILD PRINCIPAL
  // ──────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final filtrados = _movimientosFiltrados;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Gestión de Tesorería'),
        backgroundColor: Colors.red.shade800,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _cargarPrimeraPagina,
            tooltip: 'Actualizar',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _abrirModalRegistro,
        backgroundColor: Colors.red.shade800,
        icon: const Icon(Icons.add, color: Colors.white),
        label: const Text('Nuevo Movimiento', style: TextStyle(color: Colors.white)),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _cargarPrimeraPagina,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                    child: _buildBalanceCard(),
                  ),
                  _buildBarraBusquedaYFiltros(),
                  Expanded(
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      controller: _scrollController,
                      itemCount: filtrados.length + (_cargandoMas ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == filtrados.length) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Center(child: CircularProgressIndicator()),
                          );
                        }
                        final m = filtrados[index];
                        final esIngreso = m.tipo.toLowerCase() == 'ingreso';

                        // fix #6: búsqueda segura de campaña
                        String? nombreCampana;
                        if (m.campanaId != null && m.campanaId!.isNotEmpty) {
                          final campana = _campanas.firstWhereOrNull((c) => c.id == m.campanaId);
                          if (campana != null) nombreCampana = campana.nombre;
                        }

                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            onTap: m.boletaUrl != null && m.boletaUrl!.isNotEmpty
                                ? () => _mostrarComprobanteDialog(m.boletaUrl!)
                                : null,
                            leading: CircleAvatar(
                              backgroundColor: esIngreso ? Colors.green.shade100 : Colors.red.shade100,
                              child: Icon(
                                esIngreso ? Icons.arrow_downward : Icons.arrow_upward,
                                color: esIngreso ? Colors.green : Colors.red,
                              ),
                            ),
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    m.descripcion,
                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (m.boletaUrl != null && m.boletaUrl!.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Tooltip(
                                    message: 'Tiene comprobante adjunto',
                                    child: Container(
                                      padding: const EdgeInsets.all(4),
                                      decoration: BoxDecoration(
                                        color: Colors.blue.shade50,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Icon(Icons.receipt_long, size: 16, color: Colors.blue.shade700),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            subtitle: Text(
                              '${m.fecha.day}/${m.fecha.month}/${m.fecha.year}'
                              '${nombreCampana != null ? " • $nombreCampana" : ""}',
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '${esIngreso ? '+' : '-'}\$${m.monto.toStringAsFixed(0)}',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: esIngreso ? Colors.green.shade700 : Colors.red.shade700,
                                    fontSize: 15,
                                  ),
                                ),
                                PopupMenuButton<String>(
                                  icon: const Icon(Icons.more_vert),
                                  onSelected: (op) {
                                    if (op == 'editar') _abrirModalEdicion(m);
                                    if (op == 'eliminar') _confirmarEliminacion(m);
                                  },
                                  itemBuilder: (ctx) => [
                                    const PopupMenuItem(
                                      value: 'editar',
                                      child: Row(children: [Icon(Icons.edit, color: Colors.blue, size: 20), SizedBox(width: 8), Text('Editar')]),
                                    ),
                                    const PopupMenuItem(
                                      value: 'eliminar',
                                      child: Row(children: [Icon(Icons.delete, color: Colors.red, size: 20), SizedBox(width: 8), Text('Eliminar')]),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

// ──────────────────────────────────────────────
// EXTENSION HELPER (evita orElse con dummy)
// ──────────────────────────────────────────────
extension IterableExtension<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T) test) {
    for (final e in this) {
      if (test(e)) return e;
    }
    return null;
  }
}