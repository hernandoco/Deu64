package main

// Pruebas del SQL real contra PostgreSQL. Solo corren si TEST_DATABASE_URL
// apunta a una base de PRUEBA con V1, V2 y V3 aplicadas (las pruebas
// crean y borran usuarios). Nunca usar la base de desarrollo deu64_bd.
//
//   TEST_DATABASE_URL=postgres://...  go test ./...

import (
	"context"
	"errors"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

func testStore(t *testing.T) *pgStore {
	t.Helper()
	url := os.Getenv("TEST_DATABASE_URL")
	if url == "" {
		t.Skip("TEST_DATABASE_URL no está definida")
	}
	pool, err := pgxpool.New(context.Background(), url)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	clean := func() {
		_, err := pool.Exec(context.Background(), `DELETE FROM usuario WHERE email LIKE '%@prueba.test'`)
		if err != nil {
			t.Fatal(err)
		}
	}
	clean()
	t.Cleanup(clean)
	return &pgStore{pool: pool}
}

func input() profileInput {
	return profileInput{FirstName: "Ana", LastName: "", CountryCode: "CO", UsageTime: "20:00",
		TimeZone: "America/Bogota", Language: "es", TermsVersion: currentTermsVersion}
}

const (
	subA = "aaaaaaaa-1111-4111-8111-111111111111"
	subB = "bbbbbbbb-2222-4222-8222-222222222222"
)

func TestPgProfileLifecycle(t *testing.T) {
	st, ctx := testStore(t), context.Background()

	if p, err := st.getProfile(ctx, subA); err != nil || p != nil {
		t.Fatalf("antes de registrarse: %+v %v", p, err)
	}

	first, err := st.saveProfile(ctx, subA, "ana@prueba.test", input())
	if err != nil {
		t.Fatal(err)
	}
	if first.FirstName != "Ana" || first.LastName != "" || first.UsageTime != "20:00" || first.TermsVersion != currentTermsVersion {
		t.Fatalf("guardado: %+v", first)
	}
	got, err := st.getProfile(ctx, subA)
	if err != nil || got == nil || got.Email != "ana@prueba.test" {
		t.Fatalf("leído: %+v %v", got, err)
	}

	// Editar sin cambiar la versión conserva las fechas de aceptación
	in := input()
	in.FirstName, in.LastName, in.UsageTime = "Ana María", "Pérez", "07:30"
	second, err := st.saveProfile(ctx, subA, "ana@prueba.test", in)
	if err != nil {
		t.Fatal(err)
	}
	if second.FirstName != "Ana María" || second.LastName != "Pérez" || second.UsageTime != "07:30" {
		t.Errorf("editado: %+v", second)
	}
	if !second.TermsAcceptedAt.Equal(first.TermsAcceptedAt) || !second.AdultConfirmedAt.Equal(first.AdultConfirmedAt) {
		t.Errorf("las fechas de aceptación cambiaron sin cambiar la versión")
	}

	// Nueva versión de los términos: se renueva la fecha de aceptación
	in.TermsVersion = "2027-01-v2"
	third, err := st.saveProfile(ctx, subA, "ana@prueba.test", in)
	if err != nil {
		t.Fatal(err)
	}
	if !third.TermsAcceptedAt.After(first.TermsAcceptedAt) || !third.AdultConfirmedAt.Equal(first.AdultConfirmedAt) {
		t.Errorf("nueva versión: %+v", third)
	}
}

func TestPgProfileErrors(t *testing.T) {
	st, ctx := testStore(t), context.Background()
	if _, err := st.saveProfile(ctx, subA, "ana@prueba.test", input()); err != nil {
		t.Fatal(err)
	}

	// El mismo correo (sin importar mayúsculas) con otro usuario de Cognito
	if _, err := st.saveProfile(ctx, subB, "ANA@prueba.test", input()); !errors.Is(err, errEmailInUse) {
		t.Errorf("correo repetido: %v", err)
	}

	bad := input()
	bad.CountryCode = "ZZ"
	if _, err := st.saveProfile(ctx, subB, "beto@prueba.test", bad); !errors.Is(err, errInvalidCountry) {
		t.Errorf("país inexistente: %v", err)
	}

	// Cuenta desactivada: no se actualiza ni se devuelve
	if _, err := st.pool.Exec(ctx, `UPDATE usuario SET activo = false WHERE cognito_sub = $1::uuid`, subA); err != nil {
		t.Fatal(err)
	}
	if _, err := st.saveProfile(ctx, subA, "ana@prueba.test", input()); !errors.Is(err, errAccountInactive) {
		t.Errorf("cuenta desactivada: %v", err)
	}
	if p, err := st.getProfile(ctx, subA); err != nil || p != nil {
		t.Errorf("perfil de cuenta desactivada: %+v %v", p, err)
	}
}

func TestPgCountries(t *testing.T) {
	st, ctx := testStore(t), context.Background()
	if ok, err := st.countryExists(ctx, "CO"); err != nil || !ok {
		t.Errorf("CO: %v %v", ok, err)
	}
	if ok, _ := st.countryExists(ctx, "ZZ"); ok {
		t.Error("ZZ no debería existir")
	}

	de, err := st.listCountries(ctx, "de")
	if err != nil {
		t.Fatal(err)
	}
	if len(de) != 249 {
		t.Fatalf("países en alemán: %d", len(de))
	}
	// Orden alemán: "Ägypten" va con la A, antes de "Albanien"
	pos := map[string]int{}
	for i, c := range de {
		pos[c.Name] = i
	}
	if !(pos["Afghanistan"] < pos["Ägypten"] && pos["Ägypten"] < pos["Albanien"]) {
		t.Errorf("orden alemán: Afghanistan=%d Ägypten=%d Albanien=%d", pos["Afghanistan"], pos["Ägypten"], pos["Albanien"])
	}
	if _, err := st.listCountries(ctx, "it"); err == nil {
		t.Error("idioma no soportado: se aceptó")
	}
}
