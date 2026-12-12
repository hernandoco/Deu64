-- =====================================================================
-- Migración V2: un usuario tiene como máximo una compra PENDIENTE
-- Requiere V1__esquema_inicial.sql.
--
--   psql -d cuentos -v ON_ERROR_STOP=1 -1 -f V2__indice_compra_pendiente.sql
--
-- Hace idempotente la sentencia C1 (iniciar compra): si el usuario pulsa
-- "comprar" varias veces, se reutiliza la misma suscripción PENDIENTE y su
-- referencia, en lugar de crear una fila por cada pulsación.
-- Si ya existieran datos con varias PENDIENTE por usuario, cancelar las
-- sobrantes antes de aplicar esta migración.
-- =====================================================================

CREATE UNIQUE INDEX ux_suscripcion_pendiente_por_usuario
    ON suscripcion (usuario_id)
    WHERE estado = 'PENDIENTE';
