package main

/*
	 ----------------------------------------------------------------------
			Base de datos PostgreSQL (12-dic-2026)
	   ----------------------------------------------------------------------
	Conexión: variable DATABASE_URL. Si no está, se usa la base local
	deu64_bd con el usuario postgres. La contraseña NO va en el código: pgx
	la toma de ~/.pgpass (igual que psql).
	Esquema: DataBase/script/files-3/V1__esquema_inicial.sql y las
	migraciones V2/V3 de DataBase/SQL_negocio_app/archivos generados sql/.
*/

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

const defaultDatabaseURL = "postgres://postgres@localhost:5432/deu64_bd?sslmode=disable"

// profile: perfil completo del usuario (formulario de registro).
type profile struct {
	Email            string    `json:"email"`
	FirstName        string    `json:"firstName"`
	LastName         string    `json:"lastName"`
	CountryCode      string    `json:"countryCode"`
	UsageTime        string    `json:"usageTime"` // "HH:MM", hora local
	TimeZone         string    `json:"timeZone"`  // nombre IANA, p. ej. America/Bogota
	Language         string    `json:"language"`
	TermsVersion     string    `json:"termsVersion"`
	TermsAcceptedAt  time.Time `json:"termsAcceptedAt"`
	AdultConfirmedAt time.Time `json:"adultConfirmedAt"`
}

// profileInput: datos ya validados que se guardan.
type profileInput struct {
	FirstName    string
	LastName     string // "" = sin apellidos
	CountryCode  string
	UsageTime    string
	TimeZone     string
	Language     string
	TermsVersion string
}

type country struct {
	Code string `json:"code"`
	Name string `json:"name"`
}

var (
	errEmailInUse      = errors.New("el correo ya pertenece a otro usuario")
	errAccountInactive = errors.New("la cuenta está desactivada")
	errInvalidCountry  = errors.New("país inexistente")
)

// store: acceso a datos que usan los endpoints. Los tests usan uno falso.
type store interface {
	// getProfile devuelve nil (sin error) si el usuario no existe o aún no
	// completó el formulario.
	getProfile(ctx context.Context, sub string) (*profile, error)
	saveProfile(ctx context.Context, sub, email string, in profileInput) (*profile, error)
	countryExists(ctx context.Context, code string) (bool, error)
	listCountries(ctx context.Context, lang string) ([]country, error)
}

type pgStore struct{ pool *pgxpool.Pool }

func openStore(ctx context.Context) (*pgStore, error) {
	pool, err := pgxpool.New(ctx, envOr("DATABASE_URL", defaultDatabaseURL))
	if err != nil {
		return nil, err
	}
	pingCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := pool.Ping(pingCtx); err != nil {
		pool.Close()
		return nil, err
	}
	return &pgStore{pool: pool}, nil
}

// Columnas del perfil, en el orden de scanProfile.
const profileColumns = `email, nombre, COALESCE(apellidos, ''), pais_codigo,
	to_char(hora_uso_estimada, 'HH24:MI'), zona_horaria, idioma,
	terminos_version, acepta_terminos_en, confirma_adulto_en`

func scanProfile(row pgx.Row) (*profile, error) {
	var p profile
	err := row.Scan(&p.Email, &p.FirstName, &p.LastName, &p.CountryCode,
		&p.UsageTime, &p.TimeZone, &p.Language,
		&p.TermsVersion, &p.TermsAcceptedAt, &p.AdultConfirmedAt)
	if err != nil {
		return nil, err
	}
	return &p, nil
}

func (s *pgStore) getProfile(ctx context.Context, sub string) (*profile, error) {
	p, err := scanProfile(s.pool.QueryRow(ctx, `
		SELECT `+profileColumns+`
		FROM usuario
		WHERE cognito_sub = $1::uuid
		  AND activo
		  AND nombre IS NOT NULL
		  AND hora_uso_estimada IS NOT NULL
		  AND acepta_terminos_en IS NOT NULL
		  AND terminos_version IS NOT NULL
		  AND confirma_adulto_en IS NOT NULL`, sub))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	return p, err
}

// saveProfile crea o actualiza el usuario por su cognito_sub.
// - acepta_terminos_en se renueva solo si cambia la versión de los términos.
// - confirma_adulto_en guarda la primera confirmación.
func (s *pgStore) saveProfile(ctx context.Context, sub, email string, in profileInput) (*profile, error) {
	p, err := scanProfile(s.pool.QueryRow(ctx, `
		INSERT INTO usuario (cognito_sub, email, pais_codigo, idioma, zona_horaria,
		                     hora_uso_estimada, nombre, apellidos, terminos_version,
		                     acepta_terminos_en, confirma_adulto_en)
		VALUES ($1::uuid, $2, $3, $4, $5, $6::time, $7, NULLIF($8, ''), $9, now(), now())
		ON CONFLICT (cognito_sub) DO UPDATE SET
		    email             = EXCLUDED.email,
		    pais_codigo       = EXCLUDED.pais_codigo,
		    idioma            = EXCLUDED.idioma,
		    zona_horaria      = EXCLUDED.zona_horaria,
		    hora_uso_estimada = EXCLUDED.hora_uso_estimada,
		    nombre            = EXCLUDED.nombre,
		    apellidos         = EXCLUDED.apellidos,
		    acepta_terminos_en = CASE
		        WHEN usuario.acepta_terminos_en IS NULL
		          OR usuario.terminos_version IS DISTINCT FROM EXCLUDED.terminos_version
		        THEN now() ELSE usuario.acepta_terminos_en END,
		    terminos_version  = EXCLUDED.terminos_version,
		    confirma_adulto_en = COALESCE(usuario.confirma_adulto_en, now())
		WHERE usuario.activo
		RETURNING `+profileColumns,
		sub, email, in.CountryCode, in.Language, in.TimeZone,
		in.UsageTime, in.FirstName, in.LastName, in.TermsVersion))

	var pgErr *pgconn.PgError
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		// Existe, pero activo = false: el UPDATE no se aplicó.
		return nil, errAccountInactive
	case errors.As(err, &pgErr) && pgErr.Code == "23505" && pgErr.ConstraintName == "ux_usuario_email":
		return nil, errEmailInUse
	case errors.As(err, &pgErr) && pgErr.Code == "23503":
		return nil, errInvalidCountry
	}
	return p, err
}

func (s *pgStore) countryExists(ctx context.Context, code string) (bool, error) {
	var ok bool
	err := s.pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM pais WHERE codigo_iso = $1)`, code).Scan(&ok)
	return ok, err
}

// Orden alfabético de cada idioma (colaciones ICU de PostgreSQL): así
// "Ägypten" queda junto a "Afghanistan" en alemán, no al final.
var countryCollation = map[string]string{
	"es": "es-x-icu", "en": "en-x-icu", "pt": "pt-x-icu", "fr": "fr-x-icu", "de": "de-x-icu",
}

func (s *pgStore) listCountries(ctx context.Context, lang string) ([]country, error) {
	coll, ok := countryCollation[lang]
	if !ok {
		return nil, fmt.Errorf("idioma no soportado: %q", lang)
	}
	// La colación es un identificador (no admite parámetro); sale de un
	// mapa fijo, nunca de la petición.
	rows, err := s.pool.Query(ctx, `
		SELECT codigo_iso, nombre FROM pais_nombre
		WHERE idioma = $1
		ORDER BY nombre COLLATE "`+coll+`"`, lang)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (country, error) {
		var c country
		err := r.Scan(&c.Code, &c.Name)
		return c, err
	})
}
