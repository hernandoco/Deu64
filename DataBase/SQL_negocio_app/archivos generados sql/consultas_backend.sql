-- =====================================================================
-- consultas_backend.sql
-- Sentencias SQL que implementa el backend (PostgreSQL 16/17)
-- Modelo: pais, usuario, suscripcion, pago, dispositivo
-- Requiere V1__esquema_inicial.sql y V2__indice_compra_pendiente.sql.
--
-- CONVENCIONES
--  * Parámetros con nombre (:nombre), compatibles con Spring
--    NamedParameterJdbcTemplate, JDBI, etc. Los UUID y el JSONB se envuelven
--    en CAST(... AS ...) para que funcionen aunque el driver los envíe como texto.
--  * Conexión en UTC (SET TIME ZONE 'UTC'). La zona horaria del usuario solo se
--    usa para calcular su hora local (D1).
--  * Las sentencias "TRANSACCIÓN" se ejecutan juntas, en una sola transacción.
--  * Duración y precio del plan NO están en la base de datos: llegan como
--    parámetros desde la configuración (:duracion_meses, etc.).
--  * Se indica qué significa "0 filas afectadas" en cada sentencia.
--
-- ÍNDICE (código de la matriz de funcionalidades -> sentencias)
--   A0  Resolver usuario por JWT (auxiliar) ............ 1   NUEVA
--   A1  Crear usuario ................................... 1   NUEVA
--   A2  Registrar/cambiar dispositivo (TRANSACCIÓN) ..... 2   REVISADA
--   A3  Token push y permiso de notificaciones .......... 1   NUEVA
--   A4  Hora de uso, zona horaria e idioma .............. 1   NUEVA
--   A5  Consentimiento .................................. 1   NUEVA
--   B1  Validar dispositivo y suscripción ............... 1   REVISADA
--   B2  Registrar último acceso ......................... 1   (entregada)
--   B3  Estado de la suscripción en la app .............. 1   NUEVA
--   C1  Iniciar compra .................................. 1   NUEVA
--   C2  Registrar pago (también cubre C4) ............... 1   REVISADA
--   C3  Activar suscripción ............................. 1   REVISADA
--   C5  Reembolso (TRANSACCIÓN) ......................... 2   NUEVA
--   C6  Conciliar pagos pendientes ...................... 1   NUEVA
--   C7  Cancelar compras abandonadas .................... 1   NUEVA
--   D1  Destinatarios del recordatorio diario ........... 1   REVISADA
--   D2  Limpiar token push inválido ..................... 1   NUEVA
--   D3  Aviso de vencimiento próximo (opcional) ......... 1   NUEVA
--   E1  Historial de un usuario ......................... 1   NUEVA
--   E2  Revocar dispositivo ............................. 1   NUEVA
--   E3  Anonimizar usuario (TRANSACCIÓN) ................ 3   NUEVA
--   E4  Cambio de email ................................. 1   NUEVA
--   E5  Reportes ........................................ 4   NUEVA
-- =====================================================================


-- =====================================================================
-- A. ALTA Y CONFIGURACIÓN
-- =====================================================================

-- A0 (auxiliar) Resolver el usuario a partir del claim "sub" del JWT.
-- 0 filas: el usuario aún no existe -> ejecutar A1.
SELECT id, activo, pais_codigo, idioma, zona_horaria, hora_uso_estimada
FROM usuario
WHERE cognito_sub = CAST(:cognito_sub AS uuid);


-- A1 Crear usuario tras el registro en Cognito (idempotente por cognito_sub).
-- Si el email ya pertenece a otro cognito_sub falla con violación de unicidad
-- (SQLSTATE 23505, índice ux_usuario_email): el backend debe tratarlo como conflicto.
INSERT INTO usuario (cognito_sub, email, pais_codigo, idioma, zona_horaria,
                     hora_uso_estimada, acepta_terminos_en)
VALUES (CAST(:cognito_sub AS uuid), :email, :pais_codigo, :idioma, :zona_horaria,
        :hora_uso_estimada, :acepta_terminos_en)
ON CONFLICT (cognito_sub) DO UPDATE SET cognito_sub = usuario.cognito_sub  -- no-op: permite RETURNING
RETURNING id;


-- A2 Registrar o cambiar de dispositivo ("el último que inicia sesión gana").
-- TRANSACCIÓN (A2.1 + A2.2). Si un teléfono ya conocido (mismo instalacion_id)
-- vuelve a iniciar sesión, se reactiva en lugar de fallar por el índice único.
-- Si dos inicios de sesión chocan a la vez, el índice parcial
-- ux_dispositivo_activo_por_usuario rechaza uno (23505): reintentar la transacción.

-- A2.1 Desactivar los demás dispositivos activos del usuario
UPDATE dispositivo
   SET activo = FALSE, revocado_en = now(), motivo_revocacion = 'REEMPLAZADO'
 WHERE usuario_id = :usuario_id
   AND activo
   AND instalacion_id <> CAST(:instalacion_id AS uuid);

-- A2.2 Registrar (o reactivar) el dispositivo actual
INSERT INTO dispositivo (usuario_id, instalacion_id, plataforma, modelo,
                         version_so, version_app, ultimo_acceso_en)
VALUES (:usuario_id, CAST(:instalacion_id AS uuid), :plataforma, :modelo,
        :version_so, :version_app, now())
ON CONFLICT (instalacion_id) DO UPDATE
   SET usuario_id       = EXCLUDED.usuario_id,
       activo           = TRUE,
       revocado_en      = NULL,
       motivo_revocacion = NULL,
       version_so       = EXCLUDED.version_so,
       version_app      = EXCLUDED.version_app,
       ultimo_acceso_en = now()
RETURNING id;


-- A3 Actualizar token push y/o permiso de notificaciones del dispositivo.
-- Si :push_token es NULL se conserva el token actual (solo cambia el permiso).
-- 0 filas: el dispositivo no existe o ya no está activo -> la app debe iniciar sesión (A2).
UPDATE dispositivo
   SET push_token = COALESCE(CAST(:push_token AS VARCHAR), push_token),
       push_token_actualizado_en = CASE WHEN CAST(:push_token AS VARCHAR) IS NOT NULL
                                        THEN now() ELSE push_token_actualizado_en END,
       acepta_push = :acepta_push
 WHERE id = :dispositivo_id
   AND activo
RETURNING id;


-- A4 Actualizar hora de uso, zona horaria e idioma (se envían los tres valores).
-- :hora_uso_estimada NULL = quitar el recordatorio.
-- 0 filas: usuario inactivo o zona horaria inválida (se valida contra pg_timezone_names).
UPDATE usuario
   SET idioma            = :idioma,
       zona_horaria      = :zona_horaria,
       hora_uso_estimada = :hora_uso_estimada
 WHERE id = :usuario_id
   AND activo
   AND EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = :zona_horaria)
RETURNING id;


-- A5 Registrar el consentimiento (también sirve para volver a aceptar términos).
-- Nota: no se guarda la versión de los términos aceptados.
UPDATE usuario
   SET acepta_terminos_en = now()
 WHERE id = :usuario_id
   AND activo
RETURNING acepta_terminos_en;


-- =====================================================================
-- B. VALIDACIÓN DE ACCESO (en cada llamada a la API)
-- El JWT ya fue validado por el authorizer (Cognito); de él sale :cognito_sub.
-- =====================================================================

-- B1 Validar dispositivo y suscripción.
--   0 filas                -> 403 dispositivo no autorizado o usuario inactivo
--                             (la app ofrece iniciar sesión de nuevo)
--   fila, vigente_hasta NULL -> suscripción no vigente (la app ofrece renovar)
--   fila, vigente_hasta      -> AUTORIZADO
SELECT u.id        AS usuario_id,
       d.id        AS dispositivo_id,
       s.fecha_fin AS vigente_hasta
FROM usuario u
JOIN dispositivo d
  ON d.usuario_id = u.id
 AND d.instalacion_id = CAST(:instalacion_id AS uuid)
 AND d.activo
LEFT JOIN suscripcion s
  ON s.usuario_id = u.id
 AND s.estado = 'ACTIVA'
 AND now() >= s.fecha_inicio AND now() < s.fecha_fin
WHERE u.cognito_sub = CAST(:cognito_sub AS uuid)
  AND u.activo;


-- B2 Registrar el último acceso (como máximo una escritura por hora y dispositivo).
UPDATE dispositivo
   SET ultimo_acceso_en = now()
 WHERE id = :dispositivo_id
   AND (ultimo_acceso_en IS NULL OR ultimo_acceso_en < now() - interval '1 hour');


-- B3 Estado de la suscripción para la pantalla de cuenta.
-- Devuelve el periodo vigente y los periodos programados (renovación anticipada),
-- en orden. Si fecha_inicio <= now() es el vigente; si es mayor, está programado.
-- La fecha de "vigente hasta" total es la fecha_fin de la última fila.
-- Sin filas: no tiene suscripción vigente ni programada.
SELECT id, referencia, fecha_inicio, fecha_fin,
       (now() >= fecha_inicio AND now() < fecha_fin) AS vigente
FROM suscripcion
WHERE usuario_id = :usuario_id
  AND estado = 'ACTIVA'
  AND fecha_fin > now()
ORDER BY fecha_inicio;


-- =====================================================================
-- C. COMPRA Y PAGOS
-- Flujo: C1 -> (checkout en la pasarela con :referencia) -> C2 -> C3.
-- C2 y C3 son idempotentes: se pueden repetir ante reintentos o avisos duplicados.
-- Antes de C2/C3 el backend valida con la pasarela que monto y moneda coincidan
-- con el precio configurado y que la referencia corresponda a la compra.
-- =====================================================================

-- C1 Iniciar compra: crea la suscripción PENDIENTE y devuelve su referencia (UUID).
-- Idempotente: si el usuario ya tiene una compra PENDIENTE, devuelve la misma
-- (índice parcial ux_suscripcion_pendiente_por_usuario, migración V2).
-- ATENCIÓN: si la pasarela elegida exige una referencia única POR INTENTO de pago,
-- este patrón debe cambiar (la referencia pasaría a generarse por intento).
INSERT INTO suscripcion (usuario_id)
VALUES (:usuario_id)
ON CONFLICT (usuario_id) WHERE estado = 'PENDIENTE'
DO UPDATE SET creado_en = suscripcion.creado_en      -- no-op: permite RETURNING
RETURNING id, referencia;


-- C2 Registrar el pago consultado a la pasarela (también cubre C4: rechazado/pendiente).
-- Idempotente por (pasarela, pasarela_ref). Solo actualiza pagos que siguen
-- PENDIENTE: un aviso atrasado no revierte un pago ya resuelto ni un reembolso.
-- 0 filas: referencia inexistente o pago ya resuelto (resultado idempotente).
-- Si el estado es APROBADO, ejecutar C3 en la MISMA transacción.
INSERT INTO pago (suscripcion_id, pasarela, pasarela_ref, numero_aprobacion, monto,
                  moneda, estado, metodo, pagado_en, respuesta_pasarela)
SELECT s.id, :pasarela, :pasarela_ref, :numero_aprobacion, :monto,
       :moneda, :estado, :metodo, :pagado_en, CAST(:respuesta_pasarela AS jsonb)
FROM suscripcion s
WHERE s.referencia = CAST(:referencia AS uuid)
ON CONFLICT (pasarela, pasarela_ref) DO UPDATE
   SET estado             = EXCLUDED.estado,
       numero_aprobacion  = EXCLUDED.numero_aprobacion,
       metodo             = EXCLUDED.metodo,
       pagado_en          = EXCLUDED.pagado_en,
       respuesta_pasarela = EXCLUDED.respuesta_pasarela
 WHERE pago.estado = 'PENDIENTE'
RETURNING id, suscripcion_id, estado;


-- C3 Activar la suscripción cuando existe un pago APROBADO (renovación anticipada:
-- el nuevo periodo empieza donde termina el último periodo ACTIVO del usuario, o
-- ahora si no hay ninguno vigente). Idempotente: solo actúa sobre una PENDIENTE.
-- No activa si no hay un pago APROBADO asociado (protege contra errores del backend).
-- 0 filas: ya estaba activa, no existe o no tiene pago aprobado.
-- Si dos activaciones concurrentes chocan, la restricción de exclusión
-- ex_suscripcion_sin_solape rechaza una (23P01): reintentar.
WITH objetivo AS (
    SELECT s.id, s.usuario_id
      FROM suscripcion s
     WHERE s.referencia = CAST(:referencia AS uuid)
       AND s.estado = 'PENDIENTE'
       AND EXISTS (SELECT 1 FROM pago p
                    WHERE p.suscripcion_id = s.id AND p.estado = 'APROBADO')
       FOR UPDATE OF s
), inicio AS (
    SELECT GREATEST(now(), COALESCE(max(a.fecha_fin), now())) AS fecha
      FROM objetivo o
      LEFT JOIN suscripcion a
        ON a.usuario_id = o.usuario_id AND a.estado = 'ACTIVA'
)
UPDATE suscripcion s
   SET estado       = 'ACTIVA',
       fecha_inicio = i.fecha,
       fecha_fin    = i.fecha + make_interval(months => :duracion_meses)
  FROM objetivo o, inicio i
 WHERE s.id = o.id
RETURNING s.id, s.fecha_inicio, s.fecha_fin;


-- C5 Procesar un reembolso. TRANSACCIÓN (C5.1 + C5.2).
-- Cancelar la suscripción retira el acceso de inmediato. Los periodos posteriores
-- ya programados no se desplazan: si se requiere, decidirlo en la lógica del backend.

-- C5.1 Marcar el pago como reembolsado (devuelve la suscripción afectada).
-- 0 filas: el pago no existe o no estaba APROBADO -> no continuar.
UPDATE pago
   SET estado = 'REEMBOLSADO'
 WHERE pasarela = :pasarela
   AND pasarela_ref = :pasarela_ref
   AND estado = 'APROBADO'
RETURNING suscripcion_id;

-- C5.2 Cancelar la suscripción correspondiente.
UPDATE suscripcion
   SET estado = 'CANCELADA', cancelada_en = now()
 WHERE id = :suscripcion_id
   AND estado <> 'CANCELADA';


-- C6 Conciliar pagos pendientes (proceso programado, p. ej. cada 5 minutos).
-- Devuelve las compras recientes sin pago aprobado; por cada una el backend
-- consulta la API de la pasarela con :referencia y ejecuta C2 (y C3 si aprobó).
-- Es seguro que dos instancias procesen la misma fila: C2 y C3 son idempotentes.
SELECT s.id AS suscripcion_id, s.referencia, s.usuario_id, s.creado_en
FROM suscripcion s
WHERE s.estado = 'PENDIENTE'
  AND s.creado_en < now() - interval '2 minutes'
  AND s.creado_en > now() - interval '24 hours'
  AND NOT EXISTS (SELECT 1 FROM pago p
                   WHERE p.suscripcion_id = s.id AND p.estado = 'APROBADO')
ORDER BY s.creado_en
LIMIT :limite;


-- C7 Cancelar compras abandonadas (proceso diario).
-- No toca las que tengan algún pago aprobado o aún pendiente de resolver.
UPDATE suscripcion s
   SET estado = 'CANCELADA', cancelada_en = now()
 WHERE s.estado = 'PENDIENTE'
   AND s.creado_en < now() - make_interval(days => :dias_abandono)
   AND NOT EXISTS (SELECT 1 FROM pago p
                    WHERE p.suscripcion_id = s.id
                      AND p.estado IN ('APROBADO', 'PENDIENTE'))
RETURNING s.id;


-- =====================================================================
-- D. NOTIFICACIONES
-- =====================================================================

-- D1 Destinatarios del recordatorio diario (proceso programado cada 15 minutos).
-- :ventana_segundos = 900. Compara la hora local del usuario con su hora de uso
-- como diferencia circular de 24 h, por lo que funciona también al cruzar la
-- medianoche. La base no registra recordatorios enviados: evitar duplicados
-- depende de que el proceso corra una vez por ventana (si se requiere garantía,
-- agregar un campo dispositivo.ultimo_recordatorio_en en una migración).
SELECT d.id AS dispositivo_id, d.push_token, d.plataforma, u.idioma
FROM dispositivo d
JOIN usuario u ON u.id = d.usuario_id AND u.activo
WHERE d.activo
  AND d.acepta_push
  AND d.push_token IS NOT NULL
  AND u.hora_uso_estimada IS NOT NULL
  AND mod(CAST(extract(epoch FROM (CAST(now() AT TIME ZONE u.zona_horaria AS time)
                                   - u.hora_uso_estimada)) AS integer) + 86400,
          86400) < :ventana_segundos
  AND EXISTS (SELECT 1 FROM suscripcion s
               WHERE s.usuario_id = u.id
                 AND s.estado = 'ACTIVA'
                 AND now() >= s.fecha_inicio AND now() < s.fecha_fin);


-- D2 Limpiar un token push que APNs/FCM reportó como inválido.
-- La condición por token evita borrar uno que la app ya renovó.
-- Se conserva acepta_push (consentimiento): la app reenvía el token al iniciar (A3).
UPDATE dispositivo
   SET push_token = NULL, push_token_actualizado_en = now()
 WHERE id = :dispositivo_id
   AND push_token = :push_token;


-- D3 (opcional) Aviso de vencimiento próximo (proceso diario, con la conexión en UTC).
-- :dias_aviso = días antes del vencimiento (p. ej. 7). Excluye a quienes ya
-- renovaron (tienen otro periodo ACTIVO que empieza cuando este termina).
SELECT u.id AS usuario_id, d.id AS dispositivo_id, d.push_token, d.plataforma,
       u.idioma, s.fecha_fin
FROM suscripcion s
JOIN usuario u ON u.id = s.usuario_id AND u.activo
JOIN dispositivo d ON d.usuario_id = u.id AND d.activo
                  AND d.acepta_push AND d.push_token IS NOT NULL
WHERE s.estado = 'ACTIVA'
  AND s.fecha_fin >= date_trunc('day', now() + make_interval(days => :dias_aviso))
  AND s.fecha_fin <  date_trunc('day', now() + make_interval(days => :dias_aviso))
                     + interval '1 day'
  AND NOT EXISTS (SELECT 1 FROM suscripcion n
                   WHERE n.usuario_id = u.id AND n.estado = 'ACTIVA'
                     AND n.fecha_inicio >= s.fecha_fin);


-- =====================================================================
-- E. SOPORTE Y ADMINISTRACIÓN
-- =====================================================================

-- E1 Historial de suscripciones y pagos de un usuario (para aclaraciones).
-- No incluye respuesta_pasarela (puede contener datos del pagador): agregar
-- p.respuesta_pasarela solo cuando soporte la necesite y con acceso restringido.
SELECT s.id AS suscripcion_id, s.referencia, s.estado AS estado_suscripcion,
       s.fecha_inicio, s.fecha_fin, s.cancelada_en,
       p.id AS pago_id, p.pasarela, p.pasarela_ref, p.numero_aprobacion,
       p.monto, p.moneda, p.estado AS estado_pago, p.metodo, p.pagado_en
FROM suscripcion s
LEFT JOIN pago p ON p.suscripcion_id = s.id
WHERE s.usuario_id = :usuario_id
ORDER BY s.creado_en DESC, p.creado_en DESC;


-- E2 Revocar un dispositivo manualmente (soporte o sospecha de fraude).
-- :motivo, p. ej. 'SOPORTE' o 'SOSPECHA_FRAUDE' (máx. 30 caracteres).
-- Para cortar también la sesión en Cognito: AdminUserGlobalSignOut (fuera de la BD).
-- 0 filas: el dispositivo no existe o ya estaba inactivo.
UPDATE dispositivo
   SET activo = FALSE, revocado_en = now(), motivo_revocacion = :motivo
 WHERE id = :dispositivo_id
   AND activo
RETURNING id;


-- E3 Anonimizar a un usuario (solicitud de supresión). TRANSACCIÓN (E3.1 a E3.3).
-- Orden recomendado: 1) eliminar al usuario en Cognito (AdminDeleteUser),
-- 2) ejecutar esta transacción. Los pagos y suscripciones se conservan por
-- obligaciones contables; solo se rompe su vínculo con la persona.
-- Si el usuario tiene una suscripción ACTIVA pagada, definir antes la política
-- de reembolso (C5): anonimizar no la cancela.

-- E3.1 Anonimizar el usuario (rompe el vínculo con Cognito y con el email)
UPDATE usuario
   SET activo             = FALSE,
       email              = 'anonimo-' || id || '@anonimo.invalid',
       cognito_sub        = gen_random_uuid(),
       hora_uso_estimada  = NULL,
       acepta_terminos_en = NULL
 WHERE id = :usuario_id;

-- E3.2 Desactivar y limpiar los dispositivos
UPDATE dispositivo
   SET activo            = FALSE,
       revocado_en       = COALESCE(revocado_en, now()),
       motivo_revocacion = COALESCE(motivo_revocacion, 'USUARIO_ELIMINADO'),
       push_token        = NULL,
       acepta_push       = FALSE,
       modelo            = NULL
 WHERE usuario_id = :usuario_id;

-- E3.3 Borrar la respuesta cruda de la pasarela (puede contener datos del pagador).
-- Ejecutar solo si la política de retención lo exige (decisión pendiente).
UPDATE pago
   SET respuesta_pasarela = NULL
 WHERE suscripcion_id IN (SELECT id FROM suscripcion WHERE usuario_id = :usuario_id);


-- E4 Cambio de email. Orden: cambiar y verificar el email en Cognito primero;
-- después sincronizar esta copia. Falla con 23505 si el email ya está en uso.
UPDATE usuario
   SET email = :email_nuevo
 WHERE id = :usuario_id
   AND activo
RETURNING id;


-- E5 Reportes (las fechas límite son [:desde, :hasta); todo en UTC).

-- E5.1 Usuarios activos por país
SELECT p.codigo_iso, p.nombre, count(u.id) AS usuarios
FROM pais p
JOIN usuario u ON u.pais_codigo = p.codigo_iso AND u.activo
GROUP BY p.codigo_iso, p.nombre
ORDER BY usuarios DESC, p.nombre;

-- E5.2 Suscripciones vigentes, por vencer en :dias días y programadas
SELECT count(*) FILTER (WHERE now() >= fecha_inicio AND now() < fecha_fin)  AS vigentes,
       count(*) FILTER (WHERE now() >= fecha_inicio AND now() < fecha_fin
                          AND fecha_fin < now() + make_interval(days => :dias)) AS por_vencer,
       count(*) FILTER (WHERE fecha_inicio > now())                         AS programadas
FROM suscripcion
WHERE estado = 'ACTIVA'
  AND fecha_fin > now();

-- E5.3 Ingresos y reembolsos por mes (por la fecha del pago original)
SELECT date_trunc('month', pagado_en AT TIME ZONE 'UTC')                  AS mes,
       moneda,
       count(*) FILTER (WHERE estado = 'APROBADO')                          AS pagos_aprobados,
       coalesce(sum(monto) FILTER (WHERE estado = 'APROBADO'), 0)           AS ingresos,
       coalesce(sum(monto) FILTER (WHERE estado = 'REEMBOLSADO'), 0)        AS reembolsos
FROM pago
WHERE estado IN ('APROBADO', 'REEMBOLSADO')
  AND pagado_en >= :desde AND pagado_en < :hasta
GROUP BY 1, 2
ORDER BY 1, 2;

-- E5.4 Pagos por estado en un periodo
SELECT estado, count(*) AS pagos, coalesce(sum(monto), 0) AS monto_total
FROM pago
WHERE creado_en >= :desde AND creado_en < :hasta
GROUP BY estado
ORDER BY estado;
