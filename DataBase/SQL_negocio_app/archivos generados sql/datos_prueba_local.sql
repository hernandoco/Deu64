-- =====================================================================
-- Datos de prueba SOLO para el entorno local (no ejecutar en producción)
-- Ejecutar después de 00_crear_base_datos.sql, V1__esquema_inicial.sql y V2__indice_compra_pendiente.sql,
-- conectado a la base "cuentos":
--   psql -d cuentos -v ON_ERROR_STOP=1 -1 -f datos_prueba_local.sql
-- =====================================================================

-- Usuarios
INSERT INTO usuario (cognito_sub, email, pais_codigo, zona_horaria, hora_uso_estimada, acepta_terminos_en) VALUES
    ('aaaaaaaa-0000-4000-8000-000000000001', 'papa.prueba@example.com',  'CO', 'America/Bogota',       '20:00', now()),
    ('aaaaaaaa-0000-4000-8000-000000000002', 'usuario.mx@example.com',   'MX', 'America/Mexico_City',  '19:30', now());

-- Usuario 1: periodo vigente (compró hace 5 meses, dura 6) y renovación anticipada pendiente
INSERT INTO suscripcion (usuario_id, estado, fecha_inicio, fecha_fin)
SELECT id, 'ACTIVA', now() - interval '5 months', now() + interval '1 month'
FROM usuario WHERE email = 'papa.prueba@example.com';

INSERT INTO suscripcion (usuario_id, estado)
SELECT id, 'PENDIENTE' FROM usuario WHERE email = 'papa.prueba@example.com';

-- Usuario 2: aún sin pagar
INSERT INTO suscripcion (usuario_id, estado)
SELECT id, 'PENDIENTE' FROM usuario WHERE email = 'usuario.mx@example.com';

-- Pagos
INSERT INTO pago (suscripcion_id, pasarela, pasarela_ref, numero_aprobacion, monto, moneda,
                  estado, metodo, pagado_en, respuesta_pasarela)
SELECT s.id, 'PASARELA_PRUEBA', 'TX-0001', 'AP-123456', 29.99, 'USD',
       'APROBADO', 'TARJETA', s.fecha_inicio, '{"status": "APPROVED"}'::jsonb
FROM suscripcion s JOIN usuario u ON u.id = s.usuario_id
WHERE u.email = 'papa.prueba@example.com' AND s.estado = 'ACTIVA';

INSERT INTO pago (suscripcion_id, pasarela, pasarela_ref, monto, moneda, estado, metodo, respuesta_pasarela)
SELECT s.id, 'PASARELA_PRUEBA', 'TX-0002', 29.99, 'USD',
       'RECHAZADO', 'TARJETA', '{"status": "DECLINED"}'::jsonb
FROM suscripcion s JOIN usuario u ON u.id = s.usuario_id
WHERE u.email = 'papa.prueba@example.com' AND s.estado = 'PENDIENTE';

-- Dispositivos del usuario 1: un teléfono anterior (reemplazado) y el actual (activo)
INSERT INTO dispositivo (usuario_id, instalacion_id, plataforma, modelo, push_token, acepta_push,
                         activo, registrado_en, revocado_en, motivo_revocacion)
SELECT id, 'bbbbbbbb-0000-4000-8000-000000000001'::uuid, 'ANDROID', 'Teléfono anterior', NULL, FALSE,
       FALSE, now() - interval '3 months', now() - interval '10 days', 'REEMPLAZADO'
FROM usuario WHERE email = 'papa.prueba@example.com';

INSERT INTO dispositivo (usuario_id, instalacion_id, plataforma, modelo, push_token,
                         push_token_actualizado_en, acepta_push, activo, ultimo_acceso_en)
SELECT id, 'bbbbbbbb-0000-4000-8000-000000000002'::uuid, 'IOS', 'iPhone', 'token-push-de-prueba',
       now(), TRUE, TRUE, now()
FROM usuario WHERE email = 'papa.prueba@example.com';

-- =====================================================================
-- Consultas de verificación (ejecutar manualmente)
-- =====================================================================

-- 1) Lo que hará la API en cada llamada: ¿este teléfono tiene acceso?
--    Debe devolver 1 fila para el teléfono activo y 0 para el reemplazado.
-- SELECT d.usuario_id, s.fecha_fin
-- FROM dispositivo d
-- JOIN suscripcion s ON s.usuario_id = d.usuario_id
-- WHERE d.instalacion_id = 'bbbbbbbb-0000-4000-8000-000000000002'
--   AND d.activo
--   AND s.estado = 'ACTIVA'
--   AND now() >= s.fecha_inicio AND now() < s.fecha_fin;

-- 2) Activar la renovación anticipada: empieza donde termina el periodo vigente
--    (6 meses de duración; si la pasarela confirma el pago).
-- UPDATE suscripcion s
-- SET estado = 'ACTIVA',
--     fecha_inicio = v.fecha_fin,
--     fecha_fin    = v.fecha_fin + interval '6 months'
-- FROM suscripcion v
-- WHERE s.estado = 'PENDIENTE' AND v.estado = 'ACTIVA'
--   AND v.usuario_id = s.usuario_id
--   AND s.usuario_id = (SELECT id FROM usuario WHERE email = 'papa.prueba@example.com');

-- 3) Cambio de teléfono ("el último gana"): sentencia A2 de consultas_backend.sql,
--    en UNA transacción. Si el teléfono ya existía (mismo instalacion_id) se
--    reactiva en lugar de fallar por el índice único. Aquí se reactiva el teléfono
--    reemplazado ('...0001') y se desactiva el actual ('...0002').
-- BEGIN;
--   UPDATE dispositivo
--      SET activo = FALSE, revocado_en = now(), motivo_revocacion = 'REEMPLAZADO'
--    WHERE activo
--      AND instalacion_id <> 'bbbbbbbb-0000-4000-8000-000000000001'::uuid
--      AND usuario_id = (SELECT id FROM usuario WHERE email = 'papa.prueba@example.com');
--   INSERT INTO dispositivo (usuario_id, instalacion_id, plataforma, ultimo_acceso_en)
--   SELECT id, 'bbbbbbbb-0000-4000-8000-000000000001'::uuid, 'ANDROID', now()
--     FROM usuario WHERE email = 'papa.prueba@example.com'
--   ON CONFLICT (instalacion_id) DO UPDATE
--      SET activo = TRUE, revocado_en = NULL, motivo_revocacion = NULL, ultimo_acceso_en = now();
-- COMMIT;

-- 4) Prueba de reglas (deben FALLAR):
--    a) Dos dispositivos activos del mismo usuario  -> viola ux_dispositivo_activo_por_usuario
--    b) Dos periodos ACTIVA solapados del usuario   -> viola ex_suscripcion_sin_solape
--    c) Pago repetido con la misma pasarela_ref     -> viola ux_pago_pasarela_ref
--    d) Dos suscripciones PENDIENTE del mismo usuario -> viola ux_suscripcion_pendiente_por_usuario (requiere V2)
