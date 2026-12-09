import 'dart:typed_data';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/movimiento_tesoreria.dart';
import 'dart:io';
import '../models/campana_economica.dart';

class SupabaseService {
  final _client = Supabase.instance.client;
// ============================================================================
// EDICIÓN Y ELIMINACIÓN DE MOVIMIENTOS EN TESORERÍA
// ============================================================================

/// Actualiza un movimiento de tesorería existente por su ID.
Future<void> actualizarMovimientoTesoreria({
  required String id,
  required String tipo,
  required double monto,
  required String descripcion,
  String? campanaId,
  String? boletaUrl,
}) async {
  try {
    await _client.from('movimiento_tesoreria').update({
      'tipo': tipo,
      'monto': monto,
      'descripcion': descripcion,
      'campana_id': (campanaId != null && campanaId.trim().isNotEmpty)
          ? campanaId.trim()
          : null,
      'boleta_url': boletaUrl,
    }).eq('id', id);
  } catch (e) {
    print('Error al actualizar movimiento de tesorería: $e');
    rethrow;
  }
}

/// Elimina un movimiento de tesorería y remueve su comprobante adjunto del Storage
Future<void> eliminarMovimientoTesoreria({
  required String id,
  String? boletaUrl,
}) async {
  try {
    // 1. Si existe comprobante adjunto, lo eliminamos de Supabase Storage para evitar archivos huérfanos
    if (boletaUrl != null && boletaUrl.isNotEmpty) {
      try {
        final uri = Uri.parse(boletaUrl);
        // Extraemos la ruta del archivo a partir de '/tesoreria/'
        final pathSegments = uri.pathSegments;
        final indexBucket = pathSegments.indexOf('tesoreria');
        if (indexBucket != -1 && indexBucket < pathSegments.length - 1) {
          final filePath = pathSegments.sublist(indexBucket + 1).join('/');
          await _client.storage.from('tesoreria').remove([filePath]);
        }
      } catch (eStorage) {
        print('Advertencia al eliminar archivo de storage: $eStorage');
      }
    }

    // 2. Eliminar la fila en la base de datos PostgreSQL
    await _client.from('movimiento_tesoreria').delete().eq('id', id);
  } catch (e) {
    print('Error al eliminar movimiento de tesorería: $e');
    rethrow;
  }
}
/// Obtiene la lista de campañas económicas de la compañía del usuario.
Future<List<CampanaEconomica>> obtenerCampanasEconomicas() async {
  try {
    final user = _client.auth.currentUser;
    if (user == null) return [];

    // 1. Consultar a qué compañía pertenece el usuario logueado
    final usuarioResponse = await _client
        .from('usuario')
        .select('compania_id')
        .eq('id', user.id)
        .single();

    final companiaId = usuarioResponse['compania_id'];

    // 2. Traer las campañas de esa compañía ordenadas por nombre
    final response = await _client
        .from('campana_economica')
        .select()
        .eq('compania_id', companiaId)
        .order('nombre', ascending: true);

    return (response as List)
        .map((json) => CampanaEconomica.fromJson(json))
        .toList();
  } catch (e) {
    print('Error al obtener campañas económicas: $e');
    return [];
  }
}
/// Subir comprobante o boleta a Supabase Storage (compatible con Web y Móvil)
Future<String?> subirComprobanteBoleta(Uint8List bytes, String extension) async {
  try {
    final nombreArchivo = 'boleta_${DateTime.now().millisecondsSinceEpoch}.$extension';
    final rutaStorage = 'comprobantes/$nombreArchivo';

    // Subir bytes directamente al bucket 'tesoreria'
    await _client.storage.from('tesoreria').uploadBinary(
          rutaStorage,
          bytes,
        );

    final urlPublica = _client.storage.from('tesoreria').getPublicUrl(rutaStorage);
    return urlPublica;
  } catch (e) {
    print('Error al subir comprobante a Supabase Storage: $e');
    return null;
  }
}
  // ==========================================================================
  // MÓDULO GRIFOS
  // ==========================================================================

  // ==========================================================================
  // INSERTAR GRIFO
  // ==========================================================================
  Future<void> insertarGrifoPrueba(double lat, double lng, String direccion) async {
    // 1. Rescatamos al usuario que ya inició sesión
    final user = _client.auth.currentUser;
    if (user == null) {
      throw Exception('Debes iniciar sesión para registrar un grifo');
    }

    // 2. Usamos la función que ya tienes para obtener la ID de su compañía
    final companiaId = await obtenerCompaniaIdUsuarioActual();
    if (companiaId == null) {
      throw Exception('El usuario no tiene una compañía asignada');
    }

    // 3. Vamos a la tabla 'compania' para preguntarle a qué sector pertenece
    final companiaData = await _client
        .from('compania_bomberos')
        .select('sector_id')
        .eq('id', companiaId)
        .single();
        
    final sectorIdReal = companiaData['sector_id'];

    if (sectorIdReal == null) {
      throw Exception('La compañía no tiene un sector asignado en la base de datos');
    }

    // 4. ¡Todo listo! Guardamos el grifo con las IDs reales
    await _client.from('grifo').insert({
      'latitud': lat,
      'longitud': lng,
      'direccion_referencial': direccion,
      'estado': 'operativo',
      'creado_por': user.id,        // ID real del bombero
      'sector_id': sectorIdReal,    // ID real del sector (Melipilla o Alhué) calculado automáticamente
    });
  }

  // Alias para mantener compatibilidad si se llama como insertarGrifo
  Future<void> insertarGrifo(double lat, double lng, String direccion) =>
      insertarGrifoPrueba(lat, lng, direccion);

  // Traer todos los grifos (incluyendo creado_por, nodo_osm, estado, etc.)
  Future<List<Map<String, dynamic>>> obtenerGrifos() async {
    final respuesta = await _client
        .from('grifo')
        .select('*');
    return respuesta;
  }

  // Buscador de grifos por coincidencia de texto en la dirección referencial
  // (ilike no discrimina entre mayúsculas y minúsculas)
  Future<List<Map<String, dynamic>>> buscarGrifoPorDireccion(String texto) async {
    final respuesta = await _client
        .from('grifo')
        .select()
        .ilike('direccion_referencial', '%$texto%');
    return respuesta;
  }

  // Actualizar un grifo existente usando su ID
  Future<void> actualizarGrifo(
    String id,
    double lat,
    double lng,
    String direccion,
  ) async {
    await _client
        .from('grifo')
        .update({
          'latitud': lat,
          'longitud': lng,
          'direccion_referencial': direccion,
        })
        .eq('id', id);
  }

  // ==========================================================================
  // MÓDULO TESORERÍA
  // ==========================================================================

  /// Consulta y retorna la lista de movimientos financieros registrados.
  Future<List<MovimientoTesoreria>> obtenerMovimientosTesoreria() async {
    try {
      final response = await _client
          .from('movimiento_tesoreria')
          .select()
          .order('fecha', ascending: false);

      final lista = (response as List)
          .map((json) => MovimientoTesoreria.fromJson(json))
          .toList();

      return lista;
    } catch (e) {
      print('Error al obtener movimientos de tesorería: $e');
      rethrow;
    }
  }

  /// Inserta un nuevo movimiento (ingreso o egreso) en la base de datos Supabase.
  Future<void> registrarMovimientoTesoreria({
    required String tipo, // 'ingreso' o 'egreso'
    required double monto,
    required String descripcion,
    String? campanaId,
    String? boletaUrl,
  }) async {
    // 1. Obtener el usuario autenticado actual
    final user = _client.auth.currentUser;
    if (user == null) throw Exception('Usuario no autenticado');

    // 2. Obtener la compañía vinculada al usuario
    final usuarioResponse = await _client
        .from('usuario')
        .select('compania_id')
        .eq('id', user.id)
        .single();

    final companiaId = usuarioResponse['compania_id'];

    // 3. Insertar el registro en la tabla movimiento_tesoreria
    await _client.from('movimiento_tesoreria').insert({
      'compania_id': companiaId,
      'registrado_por': user.id,
      'tipo': tipo,
      'monto': monto,
      'descripcion': descripcion,
      'campana_id': (campanaId != null && campanaId.trim().isNotEmpty)
          ? campanaId.trim()
          : null,
      'boleta_url': boletaUrl,
      'fecha': DateTime.now().toIso8601String(),
    });
  }

  // ==========================================================================
  // UTILIDAD COMPARTIDA: compañía del usuario autenticado
  // ==========================================================================
  Future<String?> obtenerCompaniaIdUsuarioActual() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return null;
    final fila = await _client
        .from('usuario')
        .select('compania_id')
        .eq('id', uid)
        .maybeSingle();
    return fila == null ? null : fila['compania_id'] as String?;
  }

  // ==========================================================================
  // VERIFICACIÓN DE IDENTIDAD (para firmas)
  // ==========================================================================
  //
  // Comprueba que "correo" + "password" corresponden a una cuenta válida,
  // SIN dejar esa sesión activa: se guarda el refresh token de quien tiene
  // la app abierta y se restaura apenas termina la verificación, para no
  // perder lo que esa persona ya había llenado en el formulario.
  //
  // Devuelve la fila de "usuario" (con su nombre real) si la contraseña es
  // correcta, o null si no lo es. Lanza una excepción solo si algo más
  // falla (ej. sin conexión).
  Future<Map<String, dynamic>?> verificarIdentidadPorPassword(String correo, String password) async {
    final sesionOriginal = _client.auth.currentSession;

    try {
      final respuesta = await _client.auth.signInWithPassword(email: correo, password: password);
      final uid = respuesta.user?.id;
      if (uid == null) return null;

      final fila = await _client.from('usuario').select().eq('id', uid).maybeSingle();
      return fila;
    } on AuthException {
      return null; // contraseña incorrecta (o correo inexistente)
    } finally {
      // Restaurar siempre la sesión de quien estaba llenando el formulario
      if (sesionOriginal != null) {
        await _client.auth.setSession(sesionOriginal.refreshToken!);
      }
    }
  }

  // ==========================================================================
  // MÓDULO ACTAS
  // ==========================================================================

  // Sube el PDF del acta ya generado al bucket "actas" y retorna su URL pública
  Future<String> subirActaPdf(Uint8List bytesPdf, String nombreArchivo) async {
    await _client.storage.from('actas').uploadBinary(
          nombreArchivo,
          bytesPdf,
          fileOptions: const FileOptions(contentType: 'application/pdf', upsert: true),
        );
    return _client.storage.from('actas').getPublicUrl(nombreArchivo);
  }

  // Inserta el registro del acta (solo referencia al PDF, no el contenido)
  Future<void> insertarActa({
    required String titulo,
    required String fechaReunion, // yyyy-MM-dd
    required String archivoUrl,
    String? companiaId,
  }) async {
    await _client.from('acta').insert({
      'titulo': titulo,
      'fecha_reunion': fechaReunion,
      'archivo_url': archivoUrl,
      'compania_id': companiaId,
      'creado_por': _client.auth.currentUser?.id,
    });
  }

  Future<List<Map<String, dynamic>>> obtenerActas() async {
    return await _client
        .from('acta')
        .select()
        .order('fecha_reunion', ascending: false);
  }

  // ==========================================================================
  // MÓDULO INVENTARIO DE CARROS
  // ==========================================================================

  Future<List<Map<String, dynamic>>> obtenerCarros() async {
    return await _client.from('carro').select().order('nombre');
  }

  Future<void> agregarCarro(String nombre, String tipo) async {
    final companiaId = await obtenerCompaniaIdUsuarioActual();
    await _client.from('carro').insert({'nombre': nombre, 'tipo': tipo, 'compania_id': companiaId});
  }

  Future<void> agregarCompartimento(String carroId, String nombre, int orden) async {
    await _client.from('compartimento').insert({'carro_id': carroId, 'nombre': nombre, 'orden': orden});
  }

  // Trae los compartimentos de un carro junto con sus items, en una sola consulta
  Future<List<Map<String, dynamic>>> obtenerCompartimentosConItems(String carroId) async {
    return await _client
        .from('compartimento')
        .select('*, item_inventario(*)')
        .eq('carro_id', carroId)
        .order('orden');
  }

  // Actualiza un ítem. fechaCompra va en formato yyyy-MM-dd; vidaUtilAnios es la
  // vida útil en años (por defecto 10, ej. trajes de bombero).
  Future<void> actualizarItem(
    String itemId, {
    int? cantidad,
    String? estado,
    String? observacion,
    String? fechaCompra,
    int? vidaUtilAnios,
  }) async {
    final datos = <String, dynamic>{'actualizado_en': DateTime.now().toIso8601String()};
    if (cantidad != null) datos['cantidad'] = cantidad;
    if (estado != null) datos['estado'] = estado;
    if (observacion != null) datos['observacion'] = observacion;
    if (fechaCompra != null) datos['fecha_compra'] = fechaCompra;
    if (vidaUtilAnios != null) datos['vida_util_anios'] = vidaUtilAnios;
    await _client.from('item_inventario').update(datos).eq('id', itemId);
  }

  Future<void> agregarItem(
    String compartimentoId,
    String nombre,
    int cantidad,
    String estado, {
    String? fechaCompra,
    int vidaUtilAnios = 10,
  }) async {
    await _client.from('item_inventario').insert({
      'compartimento_id': compartimentoId,
      'nombre': nombre,
      'cantidad': cantidad,
      'estado': estado,
      'fecha_compra': fechaCompra,
      'vida_util_anios': vidaUtilAnios,
    });
  }

  Future<void> eliminarItem(String itemId) async {
    await _client.from('item_inventario').delete().eq('id', itemId);
  }

  // ==========================================================================
  // MÓDULO REGISTRO DE ENTREGA DE EPP
  // ==========================================================================

  Future<String> subirRegistroEpp(Uint8List bytesPdf, String nombreArchivo) async {
    await _client.storage.from('entregas-epp').uploadBinary(
          nombreArchivo,
          bytesPdf,
          fileOptions: const FileOptions(contentType: 'application/pdf', upsert: true),
        );
    return _client.storage.from('entregas-epp').getPublicUrl(nombreArchivo);
  }

  Future<void> insertarEntregaEpp({
    required String voluntarioNombre,
    required String voluntarioRun,
    String? nRegistro,
    required String fecha, // yyyy-MM-dd
    required String archivoUrl,
    String? companiaId,
  }) async {
    await _client.from('entrega_epp').insert({
      'voluntario_nombre': voluntarioNombre,
      'voluntario_run': voluntarioRun,
      'n_registro': nRegistro,
      'fecha': fecha,
      'archivo_url': archivoUrl,
      'compania_id': companiaId,
      'creado_por': _client.auth.currentUser?.id,
    });
  }
  /// Obtiene los movimientos de tesorería paginados según un rango específico.
  Future<List<MovimientoTesoreria>> obtenerMovimientosTesoreriaPaginados({
    required int offset,
    required int limite,
  }) async {
    try {
      final response = await _client
          .from('movimiento_tesoreria')
          .select()
          .order('fecha', ascending: false)
          .range(offset, offset + limite - 1);

            return (response as List)
          .map((json) => MovimientoTesoreria.fromJson(json))
          .toList();
    } catch (e) {
      print('Error al obtener movimientos paginados: $e');
      rethrow;
    }
  }

  /// Obtiene los totales de ingresos y egresos de la compañía actual (SUM en BD).
  Future<Map<String, double>> obtenerTotalesTesoreria() async {
    try {
      final user = _client.auth.currentUser;
      if (user == null) return {'ingresos': 0.0, 'egresos': 0.0};

      final usuarioResponse = await _client
          .from('usuario')
          .select('compania_id')
          .eq('id', user.id)
          .single();

      final companiaId = usuarioResponse['compania_id'];

      // SUM directamente en PostgreSQL
      final response = await _client
          .from('movimiento_tesoreria')
          .select('tipo, monto')
          .eq('compania_id', companiaId);

      double ingresos = 0, egresos = 0;
      for (final row in response) {
        final tipo = (row['tipo'] as String).toLowerCase();
        final monto = (row['monto'] as num).toDouble();
        if (tipo == 'ingreso') {
          ingresos += monto;
        } else {
          egresos += monto;
        }
      }

      return {'ingresos': ingresos, 'egresos': egresos};
    } catch (e) {
      print('Error al obtener totales de tesorería: $e');
      return {'ingresos': 0.0, 'egresos': 0.0};
    }
  }

  // ==========================================================================
  // MÓDULO GESTIÓN DE ESTADO DE GRIFOS Y REPORTES
  // ==========================================================================

  Future<void> actualizarEstadoYReportar({
    required String grifoId,
    required String nuevoEstado,
    required String detalle,
    XFile? fotoXFile,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null) throw Exception('Debes iniciar sesión');

    String? urlDeLaFoto;

    // 1. Si el usuario seleccionó una foto, la subimos en formato de bytes (compatible con Web y Móvil)
    if (fotoXFile != null) {
      final nombreArchivo = '${DateTime.now().millisecondsSinceEpoch}_${user.id}.jpg';
      
      final bytes = await fotoXFile.readAsBytes();
      
      await _client.storage.from('fotos_reportes').uploadBinary(
        nombreArchivo, 
        bytes,
      );
      
      urlDeLaFoto = _client.storage.from('fotos_reportes').getPublicUrl(nombreArchivo);
    }

    final idParsed = int.tryParse(grifoId) ?? grifoId;

    // 2. Actualizamos el estado del grifo
    await _client.from('grifo').update({
      'estado': nuevoEstado,
      'ultima_revision': DateTime.now().toIso8601String(),
    }).eq('id', idParsed);

    // 3. Creamos el reporte de falla
    await _client.from('reporte_falla').insert({
      'grifo_id': idParsed,
      'usuario_id': user.id,
      'tipo_falla': nuevoEstado,
      'detalle': detalle,
      if (urlDeLaFoto != null) 'foto_url': urlDeLaFoto,
    });
  }

  // Función para cambiar el estado y guardar el reporte de lo que se le hizo
  Future<void> actualizarEstadoGrifo(dynamic grifoId, String nuevoEstado, String detalleTrabajo) async {
    final user = _client.auth.currentUser;
    if (user == null) throw Exception('Debes iniciar sesión para actualizar el estado');

    // Normalizar ID (si es número o String/UUID)
    final idParsed = int.tryParse(grifoId.toString()) ?? grifoId;
    final estadoNormalizado = nuevoEstado.trim().toLowerCase();

    // 1. Actualiza el estado en la tabla grifo
    try {
      await _client.from('grifo').update({
        'estado': estadoNormalizado, 
        'ultima_revision': DateTime.now().toIso8601String(),
      }).eq('id', idParsed);
    } catch (_) {
      await _client.from('grifo').update({
        'estado': estadoNormalizado,
      }).eq('id', idParsed);
    }

    // 2. Guarda el reporte en la tabla reporte_falla (si está configurada)
    try {
      await _client.from('reporte_falla').insert({
        'grifo_id': idParsed,
        'usuario_id': user.id,
        'detalle': detalleTrabajo,
        'tipo_falla': estadoNormalizado == 'inhabilitado' ? 'falla_reportada' : 'mantenimiento',
      });
    } catch (e) {
      print('Aviso: no se pudo registrar en reporte_falla: $e');
    }
  }

  // Función para obtener solo los grifos operativos
  Future<List<dynamic>> obtenerGrifosOperativos() async {
    final respuesta = await _client
        .from('grifo')
        .select()
        .eq('estado', 'operativo');
    return respuesta;
  }

  // Función para obtener solo los grifos inhabilitados
  Future<List<dynamic>> obtenerGrifosInhabilitados() async {
    final respuesta = await _client
        .from('grifo')
        .select()
        .eq('estado', 'inhabilitado');
    return respuesta;
  }

  Future<String> obtenerEstadoGrifo(String grifoId) async {
    try {
      final idParsed = int.tryParse(grifoId) ?? grifoId;
      final data = await _client
          .from('grifo')
          .select('estado')
          .eq('id', idParsed)
          .single();
      
      return (data['estado'] as String?) ?? 'Desconocido';
    } catch (e) {
      return 'Desconocido';
    }
  }

  // ==========================================================================
  // REGISTRO Y PERFIL
  // ==========================================================================

  // Compañías disponibles para elegir al registrarse (se lee sin sesión iniciada)
  Future<List<Map<String, dynamic>>> obtenerCompanias() async {
    return await _client.from('compania_bomberos').select('id, nombre, comuna').order('nombre');
  }

  // Perfil del usuario que inició sesión (nombre, rol y compañía)
  Future<Map<String, dynamic>?> obtenerMiPerfil() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return null;
    return await _client.from('usuario').select('id, nombre, rol, compania_id').eq('id', uid).maybeSingle();
  }

  // ==========================================================================
  // MÓDULO EQUIPO DEL PERSONAL (trajes y cosas personales de cada bombero)
  // ==========================================================================

  // Personas de la compañía del usuario actual
  Future<List<Map<String, dynamic>>> obtenerPersonal() async {
    final companiaId = await obtenerCompaniaIdUsuarioActual();
    if (companiaId == null) return [];
    return await _client.from('usuario').select('id, nombre, rol').eq('compania_id', companiaId).order('nombre');
  }

  // Datos mínimos de todo el equipo visible (para el resumen por persona)
  Future<List<Map<String, dynamic>>> obtenerResumenEquipo() async {
    return await _client.from('equipo_personal').select('usuario_id, fecha_compra, vida_util_anios');
  }

  Future<List<Map<String, dynamic>>> obtenerEquipoPersonal(String usuarioId) async {
    return await _client.from('equipo_personal').select().eq('usuario_id', usuarioId).order('categoria').order('nombre');
  }

  Future<void> agregarEquipoPersonal({
    required String usuarioId,
    required String categoria,
    required String nombre,
    String? detalle,
    required String estado,
    String? fechaCompra, // yyyy-MM-dd
    int vidaUtilAnios = 10,
    String? observacion,
  }) async {
    await _client.from('equipo_personal').insert({
      'usuario_id': usuarioId,
      'categoria': categoria,
      'nombre': nombre,
      'detalle': detalle,
      'estado': estado,
      'fecha_compra': fechaCompra,
      'vida_util_anios': vidaUtilAnios,
      'observacion': observacion,
      'asignado_por': _client.auth.currentUser?.id,
    });
  }

  Future<void> actualizarEquipoPersonal(
    String id, {
    required String categoria,
    required String nombre,
    String? detalle,
    required String estado,
    String? fechaCompra,
    int vidaUtilAnios = 10,
    String? observacion,
  }) async {
    await _client.from('equipo_personal').update({
      'categoria': categoria,
      'nombre': nombre,
      'detalle': detalle,
      'estado': estado,
      'fecha_compra': fechaCompra,
      'vida_util_anios': vidaUtilAnios,
      'observacion': observacion,
      'actualizado_en': DateTime.now().toIso8601String(),
    }).eq('id', id);
  }

  Future<void> eliminarEquipoPersonal(String id) async {
    await _client.from('equipo_personal').delete().eq('id', id);
  }

  // ==========================================================================
  // ADMINISTRACIÓN DE USUARIOS (solo rol administrador)
  // ==========================================================================

  // Personas de la compañía con su correo y rol (para la pantalla de administración)
  Future<List<Map<String, dynamic>>> obtenerUsuariosAdmin() async {
    final companiaId = await obtenerCompaniaIdUsuarioActual();
    if (companiaId == null) return [];
    return await _client
        .from('usuario')
        .select('id, nombre, credencial, rol')
        .eq('compania_id', companiaId)
        .order('nombre');
  }

  // Cambia el rol de una persona. La validación real (que quien llama sea
  // administrador, que sea de la misma compañía, etc.) la hace la función
  // cambiar_rol_usuario en la base de datos.
  Future<void> cambiarRolUsuario(String usuarioId, String nuevoRol) async {
    await _client.rpc('cambiar_rol_usuario', params: {
      'objetivo': usuarioId,
      'nuevo_rol': nuevoRol,
    });
  }

  // ==========================================================================
  // MANTENCIÓN Y VENCIMIENTOS DE LOS CARROS
  // ==========================================================================

  Future<Map<String, dynamic>?> obtenerCarro(String id) async {
    return await _client.from('carro').select().eq('id', id).maybeSingle();
  }

  // Actualiza columnas sueltas del carro (fechas de vencimiento, km, intervalos).
  // Un valor null borra el dato.
  Future<void> actualizarCarro(String id, Map<String, dynamic> datos) async {
    await _client.from('carro').update(datos).eq('id', id);
  }

  Future<List<Map<String, dynamic>>> obtenerHistorialMantencion(String carroId) async {
    return await _client
        .from('carro_mantencion')
        .select()
        .eq('carro_id', carroId)
        .order('fecha', ascending: false);
  }

  // Guarda la mantención en el historial y actualiza "última mantención" y el
  // kilometraje actual del carro (sin retroceder si es una mantención antigua).
  Future<void> registrarMantencion({
    required String carroId,
    required String fecha, // yyyy-MM-dd
    required int km,
    required String tipo,
    String? taller,
    String? descripcion,
  }) async {
    await _client.from('carro_mantencion').insert({
      'carro_id': carroId,
      'fecha': fecha,
      'km': km,
      'tipo': tipo,
      'taller': taller,
      'descripcion': descripcion,
      'creado_por': _client.auth.currentUser?.id,
    });

    final carro = await obtenerCarro(carroId);
    final ultimaPrevia = DateTime.tryParse('${carro?['mantencion_ultima_fecha'] ?? ''}');
    final kmActualPrevio = int.tryParse('${carro?['km_actual'] ?? ''}');
    final nueva = DateTime.parse(fecha);

    final datos = <String, dynamic>{};
    if (ultimaPrevia == null || !nueva.isBefore(ultimaPrevia)) {
      datos['mantencion_ultima_fecha'] = fecha;
      datos['mantencion_ultimo_km'] = km;
    }
    if (kmActualPrevio == null || km > kmActualPrevio) {
      datos['km_actual'] = km;
    }
    if (datos.isNotEmpty) {
      await _client.from('carro').update(datos).eq('id', carroId);
    }
  }
  /// Fila completa de "usuario" del usuario logueado (nombre, rut, etc.).
  Future<Map<String, dynamic>?> obtenerPerfilActual() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return null;
    return await _client.from('usuario').select().eq('id', uid).maybeSingle();
  }

  /// Usuarios registrados de la compañía del usuario actual (para la asistencia).
  Future<List<Map<String, dynamic>>> obtenerUsuariosCompania() async {
    final companiaId = await obtenerCompaniaIdUsuarioActual();
    if (companiaId == null) return [];
    final filas = await _client.from('usuario').select().eq('compania_id', companiaId);
    return List<Map<String, dynamic>>.from(filas);
  }
}

// Funciones top-level para conveniencia si se invocan directamente desde otras pantallas
Future<void> actualizarEstadoYReportar({
  required String grifoId,
  required String nuevoEstado,
  required String detalle,
  XFile? fotoXFile,
}) => SupabaseService().actualizarEstadoYReportar(
  grifoId: grifoId,
  nuevoEstado: nuevoEstado,
  detalle: detalle,
  fotoXFile: fotoXFile,
);

Future<String> obtenerEstadoGrifo(String grifoId) => SupabaseService().obtenerEstadoGrifo(grifoId);