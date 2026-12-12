-- =====================================================================
-- Paso 0: crear la base de datos "cuentos"
--
-- Se ejecuta conectado a la base de mantenimiento "postgres" (no a "cuentos",
-- que todavía no existe), con un usuario que tenga permiso CREATEDB.
-- NO usar la opción -1 (una sola transacción): CREATE DATABASE no puede
-- ejecutarse dentro de una transacción.
--
--   psql -d postgres -v ON_ERROR_STOP=1 -f 00_crear_base_datos.sql
--
-- Es idempotente: si la base ya existe, no hace nada ni falla.
-- Orden completo de ejecución:
--   1) 00_crear_base_datos.sql     (conectado a "postgres")
--   2) V1__esquema_inicial.sql     (conectado a "cuentos")
--   3) datos_prueba_local.sql      (opcional, solo entorno local)
-- =====================================================================

-- UTF8 es obligatorio: los nombres de países y los textos llevan tildes y ñ.
SELECT 'CREATE DATABASE deu64_bd ENCODING ''UTF8'' TEMPLATE template0'
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'deu64_bd')
\gexec

-- Verificación: debe mostrar la base "cuentos" con codificación UTF8
SELECT datname, pg_encoding_to_char(encoding) AS codificacion
FROM pg_database
WHERE datname = 'deu64_bd';

-- En AWS RDS/Aurora la base inicial suele crearse al aprovisionar la instancia
-- (campo "nombre de base de datos inicial"). Si no, este mismo script funciona
-- conectándose con el usuario administrador de la instancia.
