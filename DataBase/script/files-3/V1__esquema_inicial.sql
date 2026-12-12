-- =====================================================================
-- Modelo de datos: suscripciones a un servicio diario de cuentos infantiles
-- Motor: PostgreSQL 16/17 (local en macOS -> AWS RDS / Aurora PostgreSQL)
-- Migración V1 (inicial). Compatible con Flyway/Liquibase.
--
-- Requisito previo: la base "deu64_bd" debe existir (ver 00_crear_base_datos.sql).
-- Ejecución local, conectado a "deu64_bd" (una sola transacción, se detiene
-- ante el primer error):
--   psql -d deu64_bd -v ON_ERROR_STOP=1 -1 -f V1__esquema_inicial.sql
--
-- Relaciones:
--   pais (1)-(N) usuario (1)-(N) suscripcion (1)-(N) pago
--                   usuario (1)-(N) dispositivo   (solo uno ACTIVO por usuario)
-- =====================================================================

-- Necesaria para impedir periodos de suscripción solapados por usuario.
-- (Extensión "trusted": también se puede crear en RDS/Aurora.)
CREATE EXTENSION IF NOT EXISTS btree_gist;

-- ---------------------------------------------------------------------
-- PAIS: catálogo ISO 3166-1 alfa-2
-- ---------------------------------------------------------------------
CREATE TABLE pais (
    codigo_iso  CHAR(2)      PRIMARY KEY CHECK (codigo_iso ~ '^[A-Z]{2}$'),
    nombre      VARCHAR(80)  NOT NULL
);

-- ---------------------------------------------------------------------
-- USUARIO: datos mínimos. La identidad (login, contraseña) vive en Cognito;
-- aquí solo se guarda el vínculo (cognito_sub) y el email de login/recuperación.
-- ---------------------------------------------------------------------
CREATE TABLE usuario (
    id                  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    cognito_sub         UUID          NOT NULL UNIQUE,      -- claim "sub" del JWT
    email               VARCHAR(254)  NOT NULL,
    pais_codigo         CHAR(2)       NOT NULL REFERENCES pais (codigo_iso),
    idioma              VARCHAR(5)    NOT NULL DEFAULT 'es',
    zona_horaria        VARCHAR(50)   NOT NULL DEFAULT 'America/Bogota',  -- nombre IANA
    hora_uso_estimada   TIME,                                -- hora local para el recordatorio
    acepta_terminos_en  TIMESTAMPTZ,                         -- consentimiento
    activo              BOOLEAN       NOT NULL DEFAULT TRUE,
    creado_en           TIMESTAMPTZ   NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX ux_usuario_email ON usuario (lower(email));

-- ---------------------------------------------------------------------
-- SUSCRIPCION: una fila por cada periodo (plan único, duración configurada
-- en la aplicación, p. ej. 6 meses). Renovar = crear una fila nueva cuyo
-- fecha_inicio es la fecha_fin vigente (renovación anticipada) o la fecha
-- actual si ya venció. "Vencida" se deduce de fecha_fin.
-- ---------------------------------------------------------------------
CREATE TABLE suscripcion (
    id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    usuario_id    BIGINT       NOT NULL REFERENCES usuario (id),
    referencia    UUID         NOT NULL DEFAULT gen_random_uuid() UNIQUE,  -- se envía a la pasarela
    estado        VARCHAR(10)  NOT NULL DEFAULT 'PENDIENTE'
                  CHECK (estado IN ('PENDIENTE', 'ACTIVA', 'CANCELADA')),
    fecha_inicio  TIMESTAMPTZ,
    fecha_fin     TIMESTAMPTZ,
    cancelada_en  TIMESTAMPTZ,                                  -- reembolso o gestión administrativa
    creado_en     TIMESTAMPTZ  NOT NULL DEFAULT now(),

    CONSTRAINT ck_suscripcion_rango
        CHECK (fecha_fin IS NULL OR (fecha_inicio IS NOT NULL AND fecha_fin > fecha_inicio)),
    CONSTRAINT ck_suscripcion_activa_con_fechas
        CHECK (estado <> 'ACTIVA' OR (fecha_inicio IS NOT NULL AND fecha_fin IS NOT NULL)),
    -- Un usuario no puede tener dos periodos ACTIVA que se solapen
    -- (periodos contiguos sí: el rango es [inicio, fin) ).
    CONSTRAINT ex_suscripcion_sin_solape
        EXCLUDE USING gist (usuario_id WITH =, tstzrange(fecha_inicio, fecha_fin) WITH &&)
        WHERE (estado = 'ACTIVA')
);

-- Consulta principal de la API: suscripción vigente de un usuario
CREATE INDEX ix_suscripcion_usuario_estado_fin ON suscripcion (usuario_id, estado, fecha_fin);

-- ---------------------------------------------------------------------
-- PAGO: referencias de la pasarela. Nunca datos de tarjeta.
-- Una suscripción puede tener varios pagos (intentos rechazados, reembolsos).
-- ---------------------------------------------------------------------
CREATE TABLE pago (
    id                  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    suscripcion_id      BIGINT         NOT NULL REFERENCES suscripcion (id),
    pasarela            VARCHAR(30)    NOT NULL,              -- nombre de la pasarela
    pasarela_ref        VARCHAR(100)   NOT NULL,              -- id de transacción en la pasarela
    numero_aprobacion   VARCHAR(50),                          -- nulo mientras no esté aprobado
    monto               NUMERIC(10,2)  NOT NULL CHECK (monto >= 0),
    moneda              CHAR(3)        NOT NULL DEFAULT 'USD',
    estado              VARCHAR(12)    NOT NULL
                        CHECK (estado IN ('PENDIENTE', 'APROBADO', 'RECHAZADO', 'REEMBOLSADO')),
    metodo              VARCHAR(30),                          -- solo el tipo: TARJETA, etc.
    pagado_en           TIMESTAMPTZ,
    respuesta_pasarela  JSONB,                                -- respuesta completa, para aclaraciones
                                                              -- (puede incluir datos del pagador)
    creado_en           TIMESTAMPTZ    NOT NULL DEFAULT now(),

    CONSTRAINT ux_pago_pasarela_ref UNIQUE (pasarela, pasarela_ref),  -- idempotencia ante webhooks
    CONSTRAINT ck_pago_aprobado_con_fecha CHECK (estado <> 'APROBADO' OR pagado_en IS NOT NULL)
);

CREATE INDEX ix_pago_suscripcion ON pago (suscripcion_id);

-- ---------------------------------------------------------------------
-- DISPOSITIVO: teléfono que consume el servicio. Regla: "el último que inicia
-- sesión gana" -> al registrar uno nuevo se desactiva el anterior (misma
-- transacción). El historial de teléfonos queda con activo = FALSE.
-- ---------------------------------------------------------------------
CREATE TABLE dispositivo (
    id                         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    usuario_id                 BIGINT       NOT NULL REFERENCES usuario (id),
    instalacion_id             UUID         NOT NULL UNIQUE,  -- generado por la app, se envía en cada llamada
    plataforma                 VARCHAR(10)  NOT NULL CHECK (plataforma IN ('IOS', 'ANDROID')),
    modelo                     VARCHAR(60),
    version_so                 VARCHAR(20),
    version_app                VARCHAR(20),
    push_token                 VARCHAR(512),                  -- APNs/FCM; rota, solo sirve para notificar
    push_token_actualizado_en  TIMESTAMPTZ,
    acepta_push                BOOLEAN      NOT NULL DEFAULT FALSE,
    activo                     BOOLEAN      NOT NULL DEFAULT TRUE,
    ultimo_acceso_en           TIMESTAMPTZ,
    registrado_en              TIMESTAMPTZ  NOT NULL DEFAULT now(),
    revocado_en                TIMESTAMPTZ,
    motivo_revocacion          VARCHAR(30),                   -- p. ej. REEMPLAZADO

    CONSTRAINT ck_dispositivo_revocacion
        CHECK ((activo AND revocado_en IS NULL) OR (NOT activo AND revocado_en IS NOT NULL))
);

-- La base de datos garantiza un solo dispositivo activo por usuario
CREATE UNIQUE INDEX ux_dispositivo_activo_por_usuario
    ON dispositivo (usuario_id) WHERE activo;

CREATE INDEX ix_dispositivo_usuario ON dispositivo (usuario_id);

-- ---------------------------------------------------------------------
-- Datos base: países (ampliar con la lista ISO completa cuando se necesite)
-- ---------------------------------------------------------------------
INSERT INTO pais (codigo_iso, nombre) VALUES
('AD', 'Andorra'),
('AE', 'Emiratos Árabes Unidos'),
('AF', 'Afganistán'),
('AG', 'Antigua y Barbuda'),
('AI', 'Anguila'),
('AL', 'Albania'),
('AM', 'Armenia'),
('AO', 'Angola'),
('AQ', 'Antártida'),
('AR', 'Argentina'),
('AS', 'Samoa Americana'),
('AT', 'Austria'),
('AU', 'Australia'),
('AW', 'Aruba'),
('AX', 'Islas Åland'),
('AZ', 'Azerbaiyán'),
('BA', 'Bosnia y Herzegovina'),
('BB', 'Barbados'),
('BD', 'Bangladés'),
('BE', 'Bélgica'),
('BF', 'Burkina Faso'),
('BG', 'Bulgaria'),
('BH', 'Baréin'),
('BI', 'Burundi'),
('BJ', 'Benín'),
('BL', 'San Bartolomé'),
('BM', 'Bermudas'),
('BN', 'Brunéi'),
('BO', 'Bolivia'),
('BQ', 'Caribe neerlandés'),
('BR', 'Brasil'),
('BS', 'Bahamas'),
('BT', 'Bután'),
('BV', 'Isla Bouvet'),
('BW', 'Botsuana'),
('BY', 'Bielorrusia'),
('BZ', 'Belice'),
('CA', 'Canadá'),
('CC', 'Islas Cocos'),
('CD', 'República Democrática del Congo'),
('CF', 'República Centroafricana'),
('CG', 'Congo'),
('CH', 'Suiza'),
('CI', 'Costa de Marfil'),
('CK', 'Islas Cook'),
('CL', 'Chile'),
('CM', 'Camerún'),
('CN', 'China'),
('CO', 'Colombia'),
('CR', 'Costa Rica'),
('CU', 'Cuba'),
('CV', 'Cabo Verde'),
('CW', 'Curazao'),
('CX', 'Isla de Navidad'),
('CY', 'Chipre'),
('CZ', 'Chequia'),
('DE', 'Alemania'),
('DJ', 'Yibuti'),
('DK', 'Dinamarca'),
('DM', 'Dominica'),
('DO', 'República Dominicana'),
('DZ', 'Argelia'),
('EC', 'Ecuador'),
('EE', 'Estonia'),
('EG', 'Egipto'),
('EH', 'Sáhara Occidental'),
('ER', 'Eritrea'),
('ES', 'España'),
('ET', 'Etiopía'),
('FI', 'Finlandia'),
('FJ', 'Fiyi'),
('FK', 'Islas Malvinas'),
('FM', 'Micronesia'),
('FO', 'Islas Feroe'),
('FR', 'Francia'),
('GA', 'Gabón'),
('GB', 'Reino Unido'),
('GD', 'Granada'),
('GE', 'Georgia'),
('GF', 'Guayana Francesa'),
('GG', 'Guernesey'),
('GH', 'Ghana'),
('GI', 'Gibraltar'),
('GL', 'Groenlandia'),
('GM', 'Gambia'),
('GN', 'Guinea'),
('GP', 'Guadalupe'),
('GQ', 'Guinea Ecuatorial'),
('GR', 'Grecia'),
('GS', 'Islas Georgia del Sur y Sandwich del Sur'),
('GT', 'Guatemala'),
('GU', 'Guam'),
('GW', 'Guinea-Bisáu'),
('GY', 'Guyana'),
('HK', 'Hong Kong'),
('HM', 'Islas Heard y McDonald'),
('HN', 'Honduras'),
('HR', 'Croacia'),
('HT', 'Haití'),
('HU', 'Hungría'),
('ID', 'Indonesia'),
('IE', 'Irlanda'),
('IL', 'Israel'),
('IM', 'Isla de Man'),
('IN', 'India'),
('IO', 'Territorio Británico del Océano Índico'),
('IQ', 'Irak'),
('IR', 'Irán'),
('IS', 'Islandia'),
('IT', 'Italia'),
('JE', 'Jersey'),
('JM', 'Jamaica'),
('JO', 'Jordania'),
('JP', 'Japón'),
('KE', 'Kenia'),
('KG', 'Kirguistán'),
('KH', 'Camboya'),
('KI', 'Kiribati'),
('KM', 'Comoras'),
('KN', 'San Cristóbal y Nieves'),
('KP', 'Corea del Norte'),
('KR', 'Corea del Sur'),
('KW', 'Kuwait'),
('KY', 'Islas Caimán'),
('KZ', 'Kazajistán'),
('LA', 'Laos'),
('LB', 'Líbano'),
('LC', 'Santa Lucía'),
('LI', 'Liechtenstein'),
('LK', 'Sri Lanka'),
('LR', 'Liberia'),
('LS', 'Lesoto'),
('LT', 'Lituania'),
('LU', 'Luxemburgo'),
('LV', 'Letonia'),
('LY', 'Libia'),
('MA', 'Marruecos'),
('MC', 'Mónaco'),
('MD', 'Moldavia'),
('ME', 'Montenegro'),
('MF', 'San Martín'),
('MG', 'Madagascar'),
('MH', 'Islas Marshall'),
('MK', 'Macedonia del Norte'),
('ML', 'Malí'),
('MM', 'Myanmar'),
('MN', 'Mongolia'),
('MO', 'Macao'),
('MP', 'Islas Marianas del Norte'),
('MQ', 'Martinica'),
('MR', 'Mauritania'),
('MS', 'Montserrat'),
('MT', 'Malta'),
('MU', 'Mauricio'),
('MV', 'Maldivas'),
('MW', 'Malaui'),
('MX', 'México'),
('MY', 'Malasia'),
('MZ', 'Mozambique'),
('NA', 'Namibia'),
('NC', 'Nueva Caledonia'),
('NE', 'Níger'),
('NF', 'Isla Norfolk'),
('NG', 'Nigeria'),
('NI', 'Nicaragua'),
('NL', 'Países Bajos'),
('NO', 'Noruega'),
('NP', 'Nepal'),
('NR', 'Nauru'),
('NU', 'Niue'),
('NZ', 'Nueva Zelanda'),
('OM', 'Omán'),
('PA', 'Panamá'),
('PE', 'Perú'),
('PF', 'Polinesia Francesa'),
('PG', 'Papúa Nueva Guinea'),
('PH', 'Filipinas'),
('PK', 'Pakistán'),
('PL', 'Polonia'),
('PM', 'San Pedro y Miquelón'),
('PN', 'Islas Pitcairn'),
('PR', 'Puerto Rico'),
('PS', 'Palestina'),
('PT', 'Portugal'),
('PW', 'Palaos'),
('PY', 'Paraguay'),
('QA', 'Catar'),
('RE', 'Reunión'),
('RO', 'Rumania'),
('RS', 'Serbia'),
('RU', 'Rusia'),
('RW', 'Ruanda'),
('SA', 'Arabia Saudita'),
('SB', 'Islas Salomón'),
('SC', 'Seychelles'),
('SD', 'Sudán'),
('SE', 'Suecia'),
('SG', 'Singapur'),
('SH', 'Santa Elena'),
('SI', 'Eslovenia'),
('SJ', 'Svalbard y Jan Mayen'),
('SK', 'Eslovaquia'),
('SL', 'Sierra Leona'),
('SM', 'San Marino'),
('SN', 'Senegal'),
('SO', 'Somalia'),
('SR', 'Surinam'),
('SS', 'Sudán del Sur'),
('ST', 'Santo Tomé y Príncipe'),
('SV', 'El Salvador'),
('SX', 'Sint Maarten'),
('SY', 'Siria'),
('SZ', 'Esuatini'),
('TC', 'Islas Turcas y Caicos'),
('TD', 'Chad'),
('TF', 'Territorios Australes Franceses'),
('TG', 'Togo'),
('TH', 'Tailandia'),
('TJ', 'Tayikistán'),
('TK', 'Tokelau'),
('TL', 'Timor Oriental'),
('TM', 'Turkmenistán'),
('TN', 'Túnez'),
('TO', 'Tonga'),
('TR', 'Turquía'),
('TT', 'Trinidad y Tobago'),
('TV', 'Tuvalu'),
('TW', 'Taiwán'),
('TZ', 'Tanzania'),
('UA', 'Ucrania'),
('UG', 'Uganda'),
('UM', 'Islas Ultramarinas Menores de Estados Unidos'),
('US', 'Estados Unidos'),
('UY', 'Uruguay'),
('UZ', 'Uzbekistán'),
('VA', 'Ciudad del Vaticano'),
('VC', 'San Vicente y las Granadinas'),
('VE', 'Venezuela'),
('VG', 'Islas Vírgenes Británicas'),
('VI', 'Islas Vírgenes de Estados Unidos'),
('VN', 'Vietnam'),
('VU', 'Vanuatu'),
('WF', 'Wallis y Futuna'),
('WS', 'Samoa'),
('YE', 'Yemen'),
('YT', 'Mayotte'),
('ZA', 'Sudáfrica'),
('ZM', 'Zambia'),
('ZW', 'Zimbabue');